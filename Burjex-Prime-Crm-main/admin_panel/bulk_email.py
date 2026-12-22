"""Send one email to many clients (CRM > Email Notifications > Send Email to Clients).

Who: all clients, KYC-verified clients, IBs, all users (clients + IBs), or one person. Disabled / inactive users
and users without an email address are never included.

What: a subject and a body (visual editor with images, or raw HTML). The body is wrapped in the CRM's branded
email layout (logo header, footer) unless it is a full HTML document. {{name}}, {{first_name}}, {{email}} and
{{company_name}} are filled in per recipient.

How: the job is queued for the Celery worker in chunks, so the admin page returns at once. Every message is
written to the email log with event_key "bulk:<job id>"; the job's summary and counters live in the cache.
No database tables of its own (no migration).
"""

from __future__ import annotations

import logging
import time
import uuid
from datetime import timedelta

from django.core.cache import cache
from django.db.models import Q
from django.utils import timezone

logger = logging.getLogger(__name__)

CHUNK = 50
PAUSE_SECONDS = 0.2  # be gentle with the SMTP provider
JOB_TTL = int(timedelta(days=90).total_seconds())
JOBS_KEY = "bulk_email:jobs"
MAX_JOBS_LISTED = 30

AUDIENCES = [
    ("all_clients", "All clients"),
    ("verified", "Verified clients only (KYC approved)"),
    ("ib", "IBs only"),
    ("all_users", "All users (clients + IBs)"),
    ("one", "One person (email)"),
]


def _job_key(job_id: str) -> str:
    return f"bulk_email:job:{job_id}"


def _counter_key(job_id: str, name: str) -> str:
    return f"bulk_email:{name}:{job_id}"


def recipients_qs(audience: str, one_email: str = ""):
    from accounts.models import User

    client_roles = [User.Roles.CLIENT, User.Roles.TRADER, User.Roles.COPIER]
    qs = (
        User.objects.filter(is_active=True, is_superuser=False)
        .exclude(email__isnull=True)
        .exclude(email="")
        .exclude(account_status__in=[User.AccountStatus.BLOCKED, User.AccountStatus.SUSPENDED])
        .exclude(restriction__disable_client_area=True)
    )
    if audience == "all_clients":
        return qs.filter(role__in=client_roles)
    if audience == "verified":
        return qs.filter(role__in=client_roles, kyc_status=User.KYCStatus.APPROVED)
    if audience == "ib":
        return qs.filter(role=User.Roles.IB)
    if audience == "all_users":
        return qs.filter(role__in=client_roles + [User.Roles.IB])
    if audience == "one":
        email = (one_email or "").strip()
        if not email:
            return qs.none()
        return qs.filter(role__in=client_roles + [User.Roles.IB]).filter(Q(email__iexact=email) | Q(username__iexact=email))
    return qs.none()


def audience_counts() -> dict[str, int]:
    return {key: recipients_qs(key).count() for key, _ in AUDIENCES if key != "one"}


def is_full_document(body: str) -> bool:
    head = (body or "").lstrip()[:400].lower()
    return head.startswith("<!doctype") or "<html" in head


def render_for(user, subject: str, body: str) -> tuple[str, str]:
    """Subject and finished HTML for one recipient."""
    from admin_panel.models import EmailGlobalLayout
    from admin_panel.templated_mail import enrich_email_variables, render_template_text, wrap_email_html

    name = (user.display_name() if hasattr(user, "display_name") else "") or (user.first_name or "")
    ctx = {
        "name": name,
        "first_name": user.first_name or name,
        "email": user.email,
        "user": {"name": name, "email": user.email},
    }
    ctx = enrich_email_variables(ctx)
    subj = render_template_text(subject, ctx).strip()
    inner = render_template_text(body, ctx)
    html_out = inner if is_full_document(inner) else wrap_email_html(inner, EmailGlobalLayout.get_solo(), ctx)
    return subj, html_out


def send_one(user, subject: str, body: str, event_key: str) -> tuple[bool, str]:
    from admin_panel.email_service import send_dynamic_email

    subj, html_out = render_for(user, subject, body)
    return send_dynamic_email(user.email, subj[:250], html_out, user=user, event_key=event_key[:80], html=True)


def create_job(*, subject: str, body: str, audience: str, user_ids: list[int], created_by) -> dict:
    job_id = uuid.uuid4().hex[:12]
    job = {
        "id": job_id,
        "subject": subject,
        "body": body,
        "audience": audience,
        "audience_label": dict(AUDIENCES).get(audience, audience),
        "total": len(user_ids),
        "created_by": getattr(created_by, "email", "") or "",
        "created_at": timezone.now().isoformat(),
    }
    cache.set(_job_key(job_id), job, JOB_TTL)
    cache.set(_counter_key(job_id, "sent"), 0, JOB_TTL)
    cache.set(_counter_key(job_id, "failed"), 0, JOB_TTL)
    jobs = [job_id] + [j for j in (cache.get(JOBS_KEY) or []) if j != job_id]
    cache.set(JOBS_KEY, jobs[:MAX_JOBS_LISTED], JOB_TTL)
    return job


def queue_job(job: dict, user_ids: list[int]) -> None:
    from admin_panel.tasks import send_bulk_email_chunk

    for i in range(0, len(user_ids), CHUNK):
        send_bulk_email_chunk.delay(job["id"], user_ids[i : i + CHUNK])


def _incr(job_id: str, name: str) -> None:
    key = _counter_key(job_id, name)
    try:
        cache.incr(key)
    except ValueError:
        cache.set(key, 1, JOB_TTL)


def run_chunk(job_id: str, user_ids: list[int]) -> None:
    from accounts.account_disable import is_disabled
    from accounts.models import User

    job = cache.get(_job_key(job_id))
    if not job:
        logger.warning("bulk email job %s not found (expired?)", job_id)
        return
    event_key = f"bulk:{job_id}"
    for user in User.objects.filter(pk__in=user_ids):
        if not user.is_active or not (user.email or "").strip() or is_disabled(user):
            _incr(job_id, "failed")
            continue
        try:
            ok, _ = send_one(user, job["subject"], job["body"], event_key)
        except Exception:
            logger.exception("bulk email send failed job=%s user=%s", job_id, user.pk)
            ok = False
        _incr(job_id, "sent" if ok else "failed")
        if PAUSE_SECONDS:
            time.sleep(PAUSE_SECONDS)


def recent_jobs() -> list[dict]:
    out = []
    for job_id in cache.get(JOBS_KEY) or []:
        job = cache.get(_job_key(job_id))
        if not job:
            continue
        sent = int(cache.get(_counter_key(job_id, "sent")) or 0)
        failed = int(cache.get(_counter_key(job_id, "failed")) or 0)
        out.append({**job, "sent": sent, "failed": failed, "done": sent + failed >= job["total"]})
    return out
