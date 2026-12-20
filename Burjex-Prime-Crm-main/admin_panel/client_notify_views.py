"""Admin: send a notification (announcement / offer / bonus) to one client or to all clients.

Each recipient gets one ClientNotification (shown in the app's and portal's notification list) and, on a phone with
the app, a push. It only writes notifications: no balance, account or transaction is read for money or changed.
"""

from __future__ import annotations

import logging

from django.contrib import messages
from django.contrib.auth.decorators import login_required
from django.db import transaction
from django.db.models import Count, Max, Q
from django.shortcuts import redirect, render
from django.views.decorators.http import require_http_methods

from accounts.models import ClientNotification, PushDevice, User
from accounts.permissions import role_required
from enterprise.audit import get_client_ip, log_audit
from enterprise.models import AuditLogChannel

logger = logging.getLogger(__name__)

N = ClientNotification.NotificationType
KINDS = [(N.ANNOUNCEMENT, "Announcement"), (N.OFFER, "Offer"), (N.BONUS, "Bonus")]
CLIENT_ROLES = [User.Roles.CLIENT, User.Roles.IB]
TITLE_MAX = 120
MESSAGE_MAX = 1000
BATCH = 1000


def _clients():
    return User.objects.filter(is_active=True, role__in=CLIENT_ROLES)


def _app_user_ids():
    return set(PushDevice.objects.filter(is_active=True).values_list("user_id", flat=True).distinct())


def find_client(text: str):
    """One client by email, username or trading-account login."""
    text = (text or "").strip()
    if not text:
        return None
    qs = _clients()
    u = qs.filter(Q(email__iexact=text) | Q(username__iexact=text)).first()
    if u is None and text.isdigit():
        u = qs.filter(mt5_accounts__login_id=text).distinct().first()
    return u


def recipients(audience: str, one: str):
    if audience == "one":
        u = find_client(one)
        return [u.pk] if u else []
    ids = list(_clients().values_list("pk", flat=True))
    if audience == "app":
        devices = _app_user_ids()
        ids = [i for i in ids if i in devices]
    return ids


def send(user_ids, kind: str, title: str, message: str) -> int:
    """Write one notification per user and queue a push for those with the app. Returns how many were written."""
    from accounts.push import send_notification_push

    devices = _app_user_ids()
    to_push: list[int] = []
    written = 0
    with transaction.atomic():
        for start in range(0, len(user_ids), BATCH):
            rows = [
                ClientNotification(user_id=uid, title=title, message=message, notification_type=kind)
                for uid in user_ids[start : start + BATCH]
            ]
            made = ClientNotification.objects.bulk_create(rows)
            written += len(made)
            to_push.extend(n.pk for n in made if n.pk and n.user_id in devices)

        def _enqueue():
            for pk in to_push:
                try:
                    send_notification_push.delay(pk)
                except Exception as exc:  # a broker outage leaves the in-app notification in place
                    logger.warning("could not enqueue push for notification %s: %s", pk, exc)

        transaction.on_commit(_enqueue)
    return written


@login_required
@role_required([User.Roles.ADMIN])
@require_http_methods(["GET", "POST"])
def send_client_notification(request):
    if request.method == "POST":
        kind = (request.POST.get("kind") or "").strip()
        audience = (request.POST.get("audience") or "").strip()
        title = (request.POST.get("title") or "").strip()
        message = (request.POST.get("message") or "").strip()
        one = (request.POST.get("client") or "").strip()
        form = {"kind": kind, "audience": audience, "title": title, "message": message, "client": one}

        error = ""
        if kind not in {k for k, _ in KINDS}:
            error = "Choose a notification type."
        elif audience not in {"all", "app", "one"}:
            error = "Choose who receives it."
        elif not title or len(title) > TITLE_MAX:
            error = f"Title is required (at most {TITLE_MAX} characters)."
        elif not message or len(message) > MESSAGE_MAX:
            error = f"Message is required (at most {MESSAGE_MAX} characters)."
        elif audience == "one" and not one:
            error = "Enter the client's email or account number."
        if error:
            messages.error(request, error)
            return render(request, "admin_panel/send_notification.html", _context(form))

        ids = recipients(audience, one)
        if not ids:
            messages.error(
                request,
                "No client found with that email / account number." if audience == "one" else "No clients to send to.",
            )
            return render(request, "admin_panel/send_notification.html", _context(form))

        count = send(ids, kind, title, message)
        try:
            log_audit(
                action="CLIENT_NOTIFICATION_SEND",
                entity_type="ClientNotification",
                actor=request.user,
                channel=AuditLogChannel.ADMIN,
                request=request,
                ip=get_client_ip(request),
                metadata={"kind": kind, "audience": audience, "recipients": count, "title": title[:120]},
            )
        except Exception:
            logger.warning("audit log for client notification send failed", exc_info=True)
        messages.success(request, f"Notification sent to {count} client(s).")
        return redirect("admin-send-client-notification")
    return render(request, "admin_panel/send_notification.html", _context({"kind": N.ANNOUNCEMENT, "audience": "all"}))


def _context(form):
    recent = (
        ClientNotification.objects.filter(notification_type__in=[k for k, _ in KINDS])
        .values("notification_type", "title")
        .annotate(recipients=Count("id"), read=Count("id", filter=Q(is_read=True)), sent_at=Max("created_at"))
        .order_by("-sent_at")[:20]
    )
    clients = _clients()
    return {
        "title": "Send Notification",
        "form": form,
        "kinds": KINDS,
        "recent": recent,
        "client_count": clients.count(),
        "app_count": len(set(clients.values_list("pk", flat=True)) & _app_user_ids()),
        "title_max": TITLE_MAX,
        "message_max": MESSAGE_MAX,
    }
