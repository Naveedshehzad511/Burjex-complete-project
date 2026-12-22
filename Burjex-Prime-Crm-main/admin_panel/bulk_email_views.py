"""CRM page: Email Notifications > Send Email to Clients."""

from __future__ import annotations

import logging
import uuid

from django.conf import settings
from django.contrib import messages
from django.contrib.auth.decorators import login_required
from django.core.files.storage import default_storage
from django.http import JsonResponse
from django.shortcuts import redirect, render
from django.views.decorators.http import require_http_methods, require_POST

from accounts.models import User
from accounts.permissions import role_required
from admin_panel import bulk_email
from enterprise.audit import get_client_ip, log_audit
from enterprise.models import AuditLogChannel

logger = logging.getLogger(__name__)

SUBJECT_MAX = 200
BODY_MAX = 500_000
IMAGE_MAX_BYTES = 5 * 1024 * 1024
IMAGE_FORMATS = {"PNG": "png", "JPEG": "jpg", "GIF": "gif", "WEBP": "webp"}

STARTER_BODY = (
    '<h2 style="margin:0 0 12px;color:#0B3C5D;">Important update</h2>'
    "<p>Dear {{name}},</p>"
    "<p>Write your message here. You can add images, links, buttons and tables with the editor toolbar.</p>"
    '<p style="text-align:center;margin:24px 0;"><a href="https://portal.burjexprime.net" '
    'style="display:inline-block;padding:12px 28px;background:#0B3C5D;color:#ffffff;border-radius:24px;'
    'text-decoration:none;font-weight:bold;">Open my account</a></p>'
    "<p>Kind regards,<br>{{company_name}} Team</p>"
)


def _form_from_post(request) -> dict:
    return {
        "audience": (request.POST.get("audience") or "").strip(),
        "one_email": (request.POST.get("one_email") or "").strip(),
        "subject": (request.POST.get("subject") or "").strip(),
        "body": request.POST.get("body") or "",
        "mode": (request.POST.get("mode") or "visual").strip(),
    }


def _validate(form: dict) -> str:
    if form["audience"] not in dict(bulk_email.AUDIENCES):
        return "Choose who receives the email."
    if form["audience"] == "one" and not form["one_email"]:
        return "Enter the email address of the person."
    if not form["subject"] or len(form["subject"]) > SUBJECT_MAX:
        return f"Subject is required (at most {SUBJECT_MAX} characters)."
    if not form["body"].strip() or len(form["body"]) > BODY_MAX:
        return "Email body is required."
    return ""


def _context(form: dict) -> dict:
    counts = bulk_email.audience_counts()
    return {
        "title": "Send Email to Clients",
        "form": form,
        "audiences": [(k, label, counts.get(k)) for k, label in bulk_email.AUDIENCES],
        "jobs": bulk_email.recent_jobs(),
        "subject_max": SUBJECT_MAX,
    }


@login_required
@role_required([User.Roles.ADMIN])
@require_http_methods(["GET", "POST"])
def send_bulk_email(request):
    if request.method != "POST":
        return render(
            request,
            "admin_panel/bulk_email.html",
            _context({"audience": "all_clients", "subject": "", "body": STARTER_BODY, "mode": "visual", "one_email": ""}),
        )

    form = _form_from_post(request)
    action = (request.POST.get("action") or "send").strip()
    error = _validate(form) if action != "test" else ("" if form["subject"] and form["body"].strip() else "Subject and body are required.")
    if error:
        messages.error(request, error)
        return render(request, "admin_panel/bulk_email.html", _context(form))

    if action == "test":
        ok, msg = bulk_email.send_one(request.user, f"[TEST] {form['subject']}", form["body"], "bulk:test")
        if ok:
            messages.success(request, f"Test email sent to {request.user.email}. Check the inbox before sending to clients.")
        else:
            messages.error(request, f"Test email failed: {msg}")
        return render(request, "admin_panel/bulk_email.html", _context(form))

    if (request.POST.get("confirm") or "") != "yes":
        messages.error(request, "Tick the confirmation box before sending.")
        return render(request, "admin_panel/bulk_email.html", _context(form))

    ids = list(bulk_email.recipients_qs(form["audience"], form["one_email"]).values_list("pk", flat=True))
    if not ids:
        messages.error(request, "No one to send to (no matching active user with an email address).")
        return render(request, "admin_panel/bulk_email.html", _context(form))

    job = bulk_email.create_job(
        subject=form["subject"], body=form["body"], audience=form["audience"], user_ids=ids, created_by=request.user
    )
    bulk_email.queue_job(job, ids)
    try:
        log_audit(
            action="BULK_EMAIL_SEND",
            entity_type="BulkEmail",
            entity_id=job["id"],
            actor=request.user,
            channel=AuditLogChannel.ADMIN,
            request=request,
            ip=get_client_ip(request),
            metadata={"audience": form["audience"], "recipients": len(ids), "subject": form["subject"][:120]},
        )
    except Exception:
        logger.warning("audit log for bulk email failed", exc_info=True)
    messages.success(request, f"Email queued for {len(ids)} recipient(s). Progress is shown below.")
    return redirect("admin-bulk-email")


@login_required
@role_required([User.Roles.ADMIN])
@require_POST
def bulk_email_preview(request):
    form = _form_from_post(request)
    subject, html_out = bulk_email.render_for(request.user, form["subject"] or "(no subject)", form["body"] or "<p></p>")
    return JsonResponse({"subject": subject, "html": html_out})


@login_required
@role_required([User.Roles.ADMIN])
@require_POST
def bulk_email_upload_image(request):
    """Image for an email body. Stored under media/email_images/ and linked with a full https URL, so it shows
    in every mail app."""
    from PIL import Image, UnidentifiedImageError

    from admin_panel.templated_mail import _site_base_url

    f = request.FILES.get("file")
    if not f:
        return JsonResponse({"error": "No file."}, status=400)
    if f.size > IMAGE_MAX_BYTES:
        return JsonResponse({"error": "Image is larger than 5 MB."}, status=400)
    try:
        img = Image.open(f)
        img.verify()
        fmt = (img.format or "").upper()
    except (UnidentifiedImageError, OSError, ValueError):
        return JsonResponse({"error": "This file is not an image."}, status=400)
    ext = IMAGE_FORMATS.get(fmt)
    if not ext:
        return JsonResponse({"error": "Use a PNG, JPG, GIF or WEBP image."}, status=400)
    f.seek(0)
    name = default_storage.save(f"email_images/{uuid.uuid4().hex}.{ext}", f)
    path = f"{settings.MEDIA_URL.rstrip('/')}/{name}"
    base = _site_base_url() or request.build_absolute_uri("/").rstrip("/")
    return JsonResponse({"location": f"{base}{path}"})
