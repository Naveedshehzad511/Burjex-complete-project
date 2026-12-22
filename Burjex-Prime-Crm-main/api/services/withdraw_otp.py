"""Email one-time code (OTP) that confirms a client withdrawal request.

The code lives in the shared cache (Redis in production), not in the session: the mobile app and the web
portal call the API with a token and keep no session cookie, so a session-stored code could never match.

Rules:
- 6 digits, valid for ``OTP_TTL`` seconds, single use.
- Bound to the exact request (source, method, amount, currency and payout destination). A code sent for one
  request cannot confirm a different amount or a different bank account / wallet address.
- Only a hash of the code is stored. At most ``MAX_ATTEMPTS`` wrong tries, then a new code must be requested.
- A new code is sent at most once per ``RESEND_AFTER`` seconds.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import secrets
import time

from django.conf import settings
from django.core.cache import cache

logger = logging.getLogger(__name__)

OTP_TTL = 10 * 60
RESEND_AFTER = 60
MAX_ATTEMPTS = 5
EVENT_KEY = "withdrawal_otp"

DEFAULT_SUBJECT = "Your withdrawal verification code"
DEFAULT_BODY = (
    "<p>Dear {{user.name}},</p>"
    "<p>Use this code to confirm your withdrawal request of <strong>{{amount}}</strong>:</p>"
    '<p style="font-size:28px;font-weight:700;letter-spacing:6px;margin:18px 0;">{{otp}}</p>'
    "<p>The code is valid for {{otp_minutes}} minutes and can be used once.</p>"
    "<p>If you did not request this withdrawal, do not share this code. Change your password and contact "
    "support immediately.</p>"
    "<p>Regards,<br/>{{company_name}}</p>"
)


def _key(user_id) -> str:
    return f"withdraw_otp:v1:{user_id}"


def fingerprint(*parts) -> str:
    raw = "\x1f".join("" if p is None else str(p).strip() for p in parts)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _hash(code: str, fp: str) -> str:
    return hmac.new(settings.SECRET_KEY.encode("utf-8"), f"{fp}:{code}".encode("utf-8"), hashlib.sha256).hexdigest()


def mask_email(email: str) -> str:
    email = (email or "").strip()
    if "@" not in email:
        return ""
    name, domain = email.split("@", 1)
    shown = name[:2] if len(name) > 2 else name[:1]
    return f"{shown}{'*' * max(3, len(name) - len(shown))}@{domain}"


def ensure_template() -> None:
    """Create the admin-editable 'Withdrawal OTP' email template if it is missing (never overwrites)."""
    try:
        from admin_panel.models import EmailTemplate

        EmailTemplate.objects.get_or_create(
            event_key=EVENT_KEY,
            defaults={
                "name": "Withdrawal OTP",
                "slug": "withdrawal-otp",
                "subject": DEFAULT_SUBJECT,
                "category": EmailTemplate.Category.USER,
                "html_content": DEFAULT_BODY,
                "is_active": True,
                "template_type": EmailTemplate.TemplateType.OTP_VERIFICATION,
            },
        )
    except Exception:
        logger.exception("Could not create the withdrawal OTP email template")


def _send(user, code: str, amount_text: str) -> bool:
    from admin_panel.email_service import send_dynamic_email
    from admin_panel.templated_mail import send_event_email

    ctx = {
        "otp": code,
        "code": code,
        "password": code,  # the older OTP template uses {{password}}
        "amount": amount_text,
        "otp_minutes": str(OTP_TTL // 60),
    }
    ensure_template()
    try:
        ok, _ = send_event_email(EVENT_KEY, to_email=user.email, user=user, extra_context=ctx)
    except Exception:
        logger.exception("Withdrawal OTP template email failed", extra={"user_id": user.id})
        ok = False
    if ok:
        return True
    # Template switched off or broken: still deliver the code as a plain email.
    try:
        ok, _ = send_dynamic_email(
            user.email,
            DEFAULT_SUBJECT,
            f"Your withdrawal verification code is {code}. It is valid for {OTP_TTL // 60} minutes "
            f"(withdrawal of {amount_text}). If you did not request this, do not share the code.",
            user=user,
            event_key=EVENT_KEY,
        )
    except Exception:
        logger.exception("Withdrawal OTP email failed", extra={"user_id": user.id})
        ok = False
    return bool(ok)


def issue(user, fp: str, amount_text: str) -> dict:
    """Send a code for this request unless one was sent less than RESEND_AFTER seconds ago.

    Returns ``{"sent": bool, "resend_in": seconds, "error": str|None}``. When a code for the same request was
    sent moments ago, nothing new is sent and the earlier code stays valid.
    """
    now = time.time()
    state = cache.get(_key(user.id)) or {}
    since = now - float(state.get("sent_at") or 0)
    if state and since < RESEND_AFTER:
        wait = int(RESEND_AFTER - since) + 1
        if state.get("fp") == fp:
            return {"sent": False, "resend_in": wait, "error": None}
        return {"sent": False, "resend_in": wait, "error": f"Please wait {wait} seconds before requesting a new code."}
    if not (user.email or "").strip():
        return {"sent": False, "resend_in": 0, "error": "Your account has no email address for the verification code."}
    code = f"{secrets.randbelow(10**6):06d}"
    if not _send(user, code, amount_text):
        return {"sent": False, "resend_in": 0, "error": "The verification email could not be sent. Please try again."}
    cache.set(
        _key(user.id),
        {"hash": _hash(code, fp), "fp": fp, "sent_at": now, "expires": now + OTP_TTL, "attempts": 0},
        OTP_TTL,
    )
    return {"sent": True, "resend_in": RESEND_AFTER, "error": None}


def verify(user, fp: str, code: str) -> str | None:
    """Check and consume the code. Returns None when it is right, otherwise the message for the client."""
    code = (code or "").strip()
    key = _key(user.id)
    state = cache.get(key)
    if not state or time.time() > float(state.get("expires") or 0):
        cache.delete(key)
        return "The verification code has expired. Request a new code."
    if state.get("fp") != fp:
        return "The withdrawal details changed after the code was sent. Request a new code."
    if not (code.isdigit() and len(code) == 6) or not hmac.compare_digest(state.get("hash", ""), _hash(code, fp)):
        attempts = int(state.get("attempts") or 0) + 1
        if attempts >= MAX_ATTEMPTS:
            cache.delete(key)
            return "Too many wrong codes. Request a new code."
        state["attempts"] = attempts
        remaining = max(1, int(float(state["expires"]) - time.time()))
        cache.set(key, state, remaining)
        return f"Invalid verification code. {MAX_ATTEMPTS - attempts} attempt(s) left."
    # Single use: only the request that actually removes the code may continue (atomic in Redis).
    if not cache.delete(key):
        return "The verification code has already been used. Request a new code."
    return None
