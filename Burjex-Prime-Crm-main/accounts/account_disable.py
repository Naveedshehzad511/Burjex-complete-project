"""Disabling a client from the CRM (user profile > Disable User).

A disabled client cannot sign in (password, Google, Apple, trading account number), cannot reset the password
or request any email code, and is signed out of the apps: their API tokens are deleted and the BTrader login
is switched off, which ends the trading sessions too. Balances, accounts and open trades are not touched.
"""

from __future__ import annotations

import logging

logger = logging.getLogger(__name__)

DISABLED_MESSAGE = (
    "Your account has been disabled. Please contact our support team or message us on live chat."
)


def is_disabled(user) -> bool:
    """Disabled by staff: account status Blocked / Suspended, or 'Disable client area' in User Settings."""
    if user is None or getattr(user, "is_superuser", False):
        return False
    from accounts.models import User

    if getattr(user, "account_status", None) in (User.AccountStatus.BLOCKED, User.AccountStatus.SUSPENDED):
        return True
    r = getattr(user, "restriction", None) if getattr(user, "pk", None) else None
    try:
        return bool(r and r.disable_client_area)
    except Exception:
        return False


def set_disabled(user, disabled: bool, *, actor=None, request=None) -> str | None:
    """Disable or enable a client. Returns a warning for the admin, or None when everything was applied."""
    from rest_framework.authtoken.models import Token

    from accounts.client_otp import sync_btrader_login
    from accounts.models import User

    blocked = (User.AccountStatus.BLOCKED, User.AccountStatus.SUSPENDED)
    if disabled:
        if user.account_status not in blocked:
            user.account_status = User.AccountStatus.BLOCKED
        user.is_active = False
        user.save(update_fields=["account_status", "is_active"])
        Token.objects.filter(user=user).delete()  # the apps' next request gets 401 and returns to sign-in
    else:
        if user.account_status in blocked:
            user.account_status = User.AccountStatus.APPROVED
        user.save(update_fields=["account_status", "is_active"])  # save() re-activates only a verified client
        r = getattr(user, "restriction", None)
        if r is not None and getattr(r, "disable_client_area", False):
            r.disable_client_area = False
            r.save(update_fields=["disable_client_area"])

    warning = None
    try:
        from btrader_integration.services import is_btrader_configured

        configured = is_btrader_configured() and bool((user.email or "").strip())
    except Exception:
        configured = False
    if configured and not sync_btrader_login(user, is_active=bool(user.is_active and not disabled)):
        warning = (
            "The trading (BTrader) login could not be updated. Try again in a moment."
            if disabled
            else "The trading (BTrader) login could not be switched back on. Try again in a moment."
        )

    try:
        from enterprise.audit import get_client_ip, log_audit
        from enterprise.models import AuditLogChannel

        log_audit(
            action="CLIENT_DISABLED" if disabled else "CLIENT_ENABLED",
            entity_type="user",
            entity_id=str(user.pk),
            actor=actor,
            channel=AuditLogChannel.ADMIN,
            request=request,
            ip=get_client_ip(request) if request is not None else None,
            metadata={"btrader_synced": warning is None},
        )
    except Exception:
        logger.exception("audit log for client disable failed user_id=%s", user.pk)
    return warning
