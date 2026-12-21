"""Admin panel page for SmilePayz India UPI: business settings, every deposit order, callbacks, inquiry."""

from __future__ import annotations

import logging
from decimal import Decimal, InvalidOperation

from django.contrib import messages
from django.contrib.auth.decorators import login_required
from django.db.models import Q
from django.shortcuts import get_object_or_404, redirect, render
from django.urls import reverse
from django.views.decorators.http import require_http_methods, require_POST

from accounts.models import User
from accounts.permissions import role_required

from . import config, services
from .models import SmilePayzCallbackLog, SmilePayzDeposit, SmilePayzSettings

logger = logging.getLogger(__name__)
ROLES = [User.Roles.ADMIN, User.Roles.BANKER]


def _dec(raw, default: Decimal) -> Decimal | None:
    raw = (raw or "").strip()
    if raw == "":
        return default
    try:
        d = Decimal(raw)
    except InvalidOperation:
        return None
    return d if d.is_finite() and d >= 0 else None


def _audit(request, action: str, entity_id: str, metadata: dict) -> None:
    try:
        from enterprise.audit import get_client_ip, log_audit
        from enterprise.models import AuditLogChannel

        log_audit(
            action=action,
            entity_type="SmilePayz",
            entity_id=entity_id,
            actor=request.user,
            channel=AuditLogChannel.ADMIN,
            request=request,
            ip=get_client_ip(request),
            metadata=metadata,
        )
    except Exception:
        logger.warning("SmilePayz audit log failed", exc_info=True)


@login_required
@role_required(ROLES)
@require_http_methods(["GET", "POST"])
def smilepayz_admin(request):
    s = SmilePayzSettings.get_solo()
    if request.method == "POST":
        rate = _dec(request.POST.get("inr_per_usd"), s.inr_per_usd)
        mn = _dec(request.POST.get("min_amount_inr"), s.min_amount_inr)
        mx = _dec(request.POST.get("max_amount_inr"), s.max_amount_inr)
        try:
            expiry = int(request.POST.get("expiry_minutes") or s.expiry_minutes)
        except ValueError:
            expiry = -1
        if rate is None or mn is None or mx is None or not (5 <= expiry <= 1440) or (mx and mx < mn):
            messages.error(request, "Check the values: rate and amounts must be numbers, expiry 5 to 1440 minutes.")
            return redirect("admin-smilepayz")
        before = {"enabled": s.enabled, "inr_per_usd": str(s.inr_per_usd)}
        s.enabled = request.POST.get("enabled") == "on"
        s.display_name = (request.POST.get("display_name") or "India UPI").strip()[:80]
        s.inr_per_usd = rate
        s.min_amount_inr = mn
        s.max_amount_inr = mx
        s.payment_method = (request.POST.get("payment_method") or "CASHIER_IN").strip()[:40]
        s.expiry_minutes = expiry
        s.save()
        _audit(
            request,
            "SMILEPAYZ_SETTINGS_UPDATE",
            "settings",
            {"before": before, "after": {"enabled": s.enabled, "inr_per_usd": str(s.inr_per_usd)}},
        )
        ok, why = services.is_available()
        if s.enabled and not ok:
            messages.warning(request, f"Saved, but clients cannot use it yet: {why} Check the server environment keys.")
        else:
            messages.success(request, "SmilePayz settings saved.")
        return redirect("admin-smilepayz")

    q = (request.GET.get("q") or "").strip()
    status = (request.GET.get("status") or "").strip().upper()
    deps = SmilePayzDeposit.objects.select_related("user", "transaction").order_by("-created_at")
    if status in SmilePayzDeposit.Status.values:
        deps = deps.filter(status=status)
    if q:
        deps = deps.filter(
            Q(order_no__icontains=q) | Q(trade_no__icontains=q) | Q(utr__icontains=q) | Q(user__email__icontains=q)
        )
    deps = list(deps[:200])
    for d in deps:
        d.attention = services.needs_attention(d)
        d.amount_differs = d.credited_amount_inr is not None and d.credited_amount_inr != d.requested_amount_inr

    creds = config.credentials()
    ok, why = services.is_available()
    return render(
        request,
        "smilepayz/admin.html",
        {
            "s": s,
            "deposits": deps,
            "callbacks": SmilePayzCallbackLog.objects.order_by("-received_at")[:50],
            "env": creds.environment,
            "missing": creds.missing(),
            "callback_url": config.callback_url(),
            "redirect_url": config.redirect_url(),
            "available": ok,
            "why": why,
            "q": q,
            "status": status,
            "statuses": SmilePayzDeposit.Status.choices,
        },
    )


@login_required
@role_required(ROLES)
@require_POST
def smilepayz_admin_inquire(request, pk: int):
    """Ask SmilePayz for the order's state. Records the answer only; money moves only on a signed callback."""
    dep = get_object_or_404(SmilePayzDeposit, pk=pk)
    row = services.inquire(dep)
    _audit(request, "SMILEPAYZ_INQUIRY", dep.order_no, {"status": row.last_inquiry_status})
    if services.needs_attention(row):
        messages.warning(
            request,
            f"{row.order_no}: SmilePayz reports SUCCESS but no valid callback has arrived, so nothing was credited. "
            "Ask SmilePayz to resend the callback.",
        )
    else:
        messages.info(request, f"{row.order_no}: SmilePayz says {row.last_inquiry_status or 'no status'}.")
    return redirect(reverse("admin-smilepayz") + f"?q={row.order_no}")
