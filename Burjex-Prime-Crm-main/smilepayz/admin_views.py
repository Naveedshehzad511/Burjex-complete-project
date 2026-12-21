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

from . import config, services, signing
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


def _can_edit_keys(user) -> bool:
    return getattr(user, "role", None) == User.Roles.ADMIN


def _env_name(raw) -> str | None:
    v = (raw or "").strip().upper()
    return v if v in config.ENVIRONMENTS else None


def _save_credentials(request, s: SmilePayzSettings) -> None:
    env = _env_name(request.POST.get("env"))
    if env is None:
        messages.error(request, "Unknown environment.")
        return
    p = env.lower()
    changed = []
    merchant_id = (request.POST.get("merchant_id") or "").strip()
    if merchant_id != getattr(s, f"{p}_merchant_id"):
        if merchant_id and not merchant_id.replace("-", "").replace("_", "").isalnum():
            messages.error(request, "Merchant ID may contain only letters, digits, - and _.")
            return
        setattr(s, f"{p}_merchant_id", merchant_id[:64])
        changed.append("merchant_id")
    secret = (request.POST.get("merchant_secret") or "").strip()
    if secret:
        setattr(s, f"{p}_merchant_secret_enc", config.encrypt(secret))
        changed.append("merchant_secret")
    platform = (request.POST.get("platform_public_key") or "").strip()
    if platform:
        if not signing.check_public_key(platform):
            messages.error(request, "The Platform Public Key is not a valid RSA public key. Nothing was saved.")
            return
        setattr(s, f"{p}_platform_public_key", platform)
        changed.append("platform_public_key")
    private = (request.POST.get("private_key") or "").strip()
    if private:
        try:
            pem = signing.normalize_private_key(private)
        except ValueError:
            messages.error(request, "The Private Key is not a valid RSA private key. Nothing was saved.")
            return
        setattr(s, f"{p}_private_key_enc", config.encrypt(pem))
        changed.append("private_key")
    if not changed:
        messages.info(request, "Nothing changed. Empty fields keep the saved value.")
        return
    s.save()
    _audit(request, "SMILEPAYZ_CREDENTIALS_UPDATE", env, {"fields": changed})  # names only, never values
    messages.success(request, f"{env.title()} credentials saved: {', '.join(changed)}.")


def _generate_key(request, s: SmilePayzSettings) -> None:
    env = _env_name(request.POST.get("env"))
    if env is None:
        return
    field_name = f"{env.lower()}_private_key_enc"
    if getattr(s, field_name) and request.POST.get("confirm_replace") != "on":
        messages.error(request, "A private key is already saved. Tick the box to replace it.")
        return
    setattr(s, field_name, config.encrypt(signing.generate_private_key()))
    s.save()
    _audit(request, "SMILEPAYZ_KEY_GENERATED", env, {})
    messages.success(
        request,
        f"New {env.title()} key pair made. Copy the Merchant Public Key below into SmilePayz (API Setting) "
        "before taking payments: until then SmilePayz will refuse our requests.",
    )


def _switch_environment(request, s: SmilePayzSettings) -> None:
    env = _env_name(request.POST.get("env"))
    if env is None:
        return
    if env == "PRODUCTION" and request.POST.get("confirm_production") != "on":
        messages.error(request, "Tick the box to confirm switching to Production (real money).")
        return
    before = s.environment
    s.environment = env
    s.save(update_fields=["environment", "updated_at"])
    _audit(request, "SMILEPAYZ_ENVIRONMENT_SWITCH", env, {"before": before, "after": env})
    if config.env_environment() and config.env_environment() != env:
        messages.warning(request, f"Saved, but the server pins SMILEPAYZ_ENV={config.env_environment()}, which wins.")
    else:
        messages.success(request, f"SmilePayz now uses {env.title()}.")


def _key_panel(s: SmilePayzSettings, env: str) -> dict:
    creds = config.credentials(env, s)
    secret = creds.merchant_secret
    return {
        "env": env,
        "label": env.title(),
        "merchant_id": getattr(s, f"{env.lower()}_merchant_id"),
        "secret_hint": f"saved, ends {secret[-4:]}" if len(secret) >= 8 else ("saved" if secret else ""),
        "platform_hint": f"saved, ends {creds.platform_public_key.strip()[-8:]}" if creds.platform_public_key else "",
        "has_private": bool(creds.private_key),
        "merchant_public_key": signing.public_key_of(creds.private_key) if creds.private_key else "",
        "sources": creds.sources,
        "server_pinned": any(v == "server" for v in creds.sources.values()),
        "missing": creds.missing(),
        "base_url": creds.base_url,
    }


@login_required
@role_required(ROLES)
@require_http_methods(["GET", "POST"])
def smilepayz_admin(request):
    s = SmilePayzSettings.get_solo()
    action = request.POST.get("action") if request.method == "POST" else None
    if action in ("credentials", "generate_key", "environment"):
        if not _can_edit_keys(request.user):
            messages.error(request, "Only an Admin can change SmilePayz credentials.")
        elif action == "credentials":
            _save_credentials(request, s)
        elif action == "generate_key":
            _generate_key(request, s)
        else:
            _switch_environment(request, s)
        return redirect(reverse("admin-smilepayz") + "#credentials")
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
            messages.warning(request, f"Saved, but clients cannot use it yet: {why} Check the credentials below.")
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

    creds = config.credentials(s=s)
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
            "panels": [_key_panel(s, e) for e in config.ENVIRONMENTS],
            "can_edit_keys": _can_edit_keys(request.user),
            "env_pinned": config.env_environment(),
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
