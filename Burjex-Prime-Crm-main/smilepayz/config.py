"""SmilePayz credentials and endpoints.

Credentials are entered on the admin page (SmilePayz India UPI) and stored in ``SmilePayzSettings``: the merchant
secret and our private key encrypted, never shown again. A value in the server environment wins over the saved
one, so a server can still pin them:

  SMILEPAYZ_ENV=sandbox | production            (else the environment chosen on the admin page)
  SMILEPAYZ_<SANDBOX|PRODUCTION>_MERCHANT_ID
  SMILEPAYZ_<SANDBOX|PRODUCTION>_MERCHANT_SECRET
  SMILEPAYZ_<SANDBOX|PRODUCTION>_PRIVATE_KEY          our RSA private key (PEM, or the bare base64 PKCS#8 body)
  SMILEPAYZ_<SANDBOX|PRODUCTION>_PLATFORM_PUBLIC_KEY  SmilePayz's RSA public key, for callbacks
Optional:
  SMILEPAYZ_CALLBACK_URL   full https URL SmilePayz posts to (default: SITE_BASE_URL + /api/smilepayz/callback/)
  SMILEPAYZ_REDIRECT_URL   where the client lands after paying (default: the portal's deposit page)
"""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass, field

logger = logging.getLogger(__name__)

BASE_URLS = {
    "SANDBOX": "https://sandbox-gateway.smilepayz.com",
    "PRODUCTION": "https://gateway.smilepayz.com",
}
ENVIRONMENTS = ("SANDBOX", "PRODUCTION")
PAY_IN_PATH = "/v2.0/transaction/pay-in"
INQUIRY_PATH = "/v2.0/inquiry-status"
CALLBACK_PATH = "/api/smilepayz/callback/"
FIELDS = ("MERCHANT_ID", "MERCHANT_SECRET", "PRIVATE_KEY", "PLATFORM_PUBLIC_KEY")


def _env(name: str) -> str:
    return (os.environ.get(name) or "").strip()


def _settings():
    from .models import SmilePayzSettings

    return SmilePayzSettings.get_solo()


# ------------------------------------------------------------------------------------------ encryption

def encrypt(plain: str) -> str:
    from accounts.models import _fernet_from_secret_key

    plain = (plain or "").strip()
    return _fernet_from_secret_key().encrypt(plain.encode("utf-8")).decode("utf-8") if plain else ""


def decrypt(token: str) -> str:
    """'' when empty or unreadable (e.g. SECRET_KEY changed): the gateway then counts as not configured."""
    if not token:
        return ""
    from cryptography.fernet import InvalidToken

    from accounts.models import _fernet_from_secret_key

    try:
        return _fernet_from_secret_key().decrypt(token.encode("utf-8")).decode("utf-8")
    except (InvalidToken, ValueError):
        logger.error("SmilePayz: a saved credential cannot be decrypted; enter it again on the admin page")
        return ""


# ------------------------------------------------------------------------------------------ reading

def env_environment() -> str:
    """The environment pinned by the server ('' when the admin page decides)."""
    v = _env("SMILEPAYZ_ENV").lower()
    if v in ("production", "prod", "live"):
        return "PRODUCTION"
    if v in ("sandbox", "test", "testing"):
        return "SANDBOX"
    return ""


def environment(s=None) -> str:
    pinned = env_environment()
    if pinned:
        return pinned
    s = s or _settings()
    return s.environment if s.environment in ENVIRONMENTS else "SANDBOX"


@dataclass(frozen=True)
class Credentials:
    environment: str
    base_url: str
    merchant_id: str
    merchant_secret: str
    private_key: str
    platform_public_key: str
    sources: dict = field(default_factory=dict, compare=False)  # FIELD -> "server" | "admin" | ""

    @property
    def complete(self) -> bool:
        return all((self.merchant_id, self.merchant_secret, self.private_key, self.platform_public_key))

    def missing(self) -> list[str]:
        names = {
            "Merchant ID": self.merchant_id,
            "Merchant Secret": self.merchant_secret,
            "Private Key": self.private_key,
            "Platform Public Key": self.platform_public_key,
        }
        return [k for k, v in names.items() if not v]


def _saved(s, env: str) -> dict:
    p = env.lower()
    return {
        "MERCHANT_ID": (getattr(s, f"{p}_merchant_id") or "").strip(),
        "MERCHANT_SECRET": decrypt(getattr(s, f"{p}_merchant_secret_enc")),
        "PRIVATE_KEY": decrypt(getattr(s, f"{p}_private_key_enc")),
        "PLATFORM_PUBLIC_KEY": (getattr(s, f"{p}_platform_public_key") or "").strip(),
    }


def credentials(env: str | None = None, s=None) -> Credentials:
    s = s or _settings()
    env = (env or environment(s)).upper()
    saved = _saved(s, env)
    values, sources = {}, {}
    for f in FIELDS:
        server = _env(f"SMILEPAYZ_{env}_{f}").replace("\\n", "\n")
        values[f] = server or saved[f]
        sources[f] = "server" if server else ("admin" if saved[f] else "")
    return Credentials(
        environment=env,
        base_url=BASE_URLS[env],
        merchant_id=values["MERCHANT_ID"],
        merchant_secret=values["MERCHANT_SECRET"],
        private_key=values["PRIVATE_KEY"],
        platform_public_key=values["PLATFORM_PUBLIC_KEY"],
        sources=sources,
    )


def callback_url() -> str:
    explicit = _env("SMILEPAYZ_CALLBACK_URL")
    if explicit:
        return explicit
    from django.conf import settings

    base = (getattr(settings, "SITE_BASE_URL", "") or "").rstrip("/")
    return f"{base}{CALLBACK_PATH}" if base else ""


def redirect_url() -> str:
    return _env("SMILEPAYZ_REDIRECT_URL") or "https://portal.burjexprime.net/deposit"
