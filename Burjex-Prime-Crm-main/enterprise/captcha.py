"""Google reCAPTCHA v2 ("I'm not a robot" checkbox) on the CRM admin sign-in.

Turned on from the admin panel: System Management -> Integrations -> reCAPTCHA (Enabled, site key, secret key,
version "v2_checkbox"). With it off, or a key missing, the sign-in works as before.
"""

from __future__ import annotations

import json
import logging
import urllib.parse
import urllib.request

from .audit import get_client_ip

logger = logging.getLogger(__name__)

VERIFY_URL = "https://www.google.com/recaptcha/api/siteverify"


def _settings():
    from admin_panel.models import ReCaptchaIntegrationSettings

    return ReCaptchaIntegrationSettings.get_solo()


def site_key() -> str:
    """The site key to show the checkbox with, or "" when the checkbox is off."""
    try:
        s = _settings()
    except Exception:
        return ""
    if not (s.enabled and s.site_key and s.secret_key):
        return ""
    return s.site_key


def passed(request) -> bool:
    """True when the checkbox is off, or Google confirms this sign-in's checkbox."""
    if not site_key():
        return True
    token = (request.POST.get("g-recaptcha-response") or "").strip()
    if not token:
        return False
    s = _settings()
    data = {"secret": s.secret_key, "response": token}
    ip = get_client_ip(request)
    if ip:
        data["remoteip"] = ip
    try:
        req = urllib.request.Request(VERIFY_URL, data=urllib.parse.urlencode(data).encode(), method="POST")
        with urllib.request.urlopen(req, timeout=8) as r:
            answer = json.loads(r.read().decode() or "{}")
    except Exception:
        # Google could not be reached: refuse, never let an unchecked sign-in through.
        logger.warning("reCAPTCHA verify failed to reach Google", exc_info=True)
        return False
    ok = bool(answer.get("success"))
    if not ok and s.enable_logging:
        logger.info("reCAPTCHA refused: %s", answer.get("error-codes"))
    return ok
