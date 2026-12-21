"""SmilePayz credentials and endpoints, read only from the server environment (never the database or code).

SMILEPAYZ_ENV=sandbox | production   (default sandbox)
Per environment (SANDBOX / PRODUCTION kept completely separate):
  SMILEPAYZ_<ENV>_MERCHANT_ID
  SMILEPAYZ_<ENV>_MERCHANT_SECRET
  SMILEPAYZ_<ENV>_PRIVATE_KEY          our RSA private key (PEM, or the bare base64 PKCS#8 body)
  SMILEPAYZ_<ENV>_PLATFORM_PUBLIC_KEY  SmilePayz's RSA public key, for callbacks (PEM or bare base64)
Optional:
  SMILEPAYZ_CALLBACK_URL   full https URL SmilePayz posts to (default: SITE_BASE_URL + /api/smilepayz/callback/)
  SMILEPAYZ_REDIRECT_URL   where the client lands after paying (default: the portal's deposit page)
"""

from __future__ import annotations

import os
from dataclasses import dataclass

BASE_URLS = {
    "SANDBOX": "https://sandbox-gateway.smilepayz.com",
    "PRODUCTION": "https://gateway.smilepayz.com",
}
PAY_IN_PATH = "/v2.0/transaction/pay-in"
INQUIRY_PATH = "/v2.0/inquiry-status"
CALLBACK_PATH = "/api/smilepayz/callback/"


def _env(name: str) -> str:
    return (os.environ.get(name) or "").strip()


def environment() -> str:
    return "PRODUCTION" if _env("SMILEPAYZ_ENV").lower() in ("production", "prod", "live") else "SANDBOX"


@dataclass(frozen=True)
class Credentials:
    environment: str
    base_url: str
    merchant_id: str
    merchant_secret: str
    private_key: str
    platform_public_key: str

    @property
    def complete(self) -> bool:
        return all((self.merchant_id, self.merchant_secret, self.private_key, self.platform_public_key))

    def missing(self) -> list[str]:
        names = {
            "MERCHANT_ID": self.merchant_id,
            "MERCHANT_SECRET": self.merchant_secret,
            "PRIVATE_KEY": self.private_key,
            "PLATFORM_PUBLIC_KEY": self.platform_public_key,
        }
        return [f"SMILEPAYZ_{self.environment}_{k}" for k, v in names.items() if not v]


def credentials(env: str | None = None) -> Credentials:
    env = (env or environment()).upper()
    return Credentials(
        environment=env,
        base_url=BASE_URLS[env],
        merchant_id=_env(f"SMILEPAYZ_{env}_MERCHANT_ID"),
        merchant_secret=_env(f"SMILEPAYZ_{env}_MERCHANT_SECRET"),
        private_key=_env(f"SMILEPAYZ_{env}_PRIVATE_KEY").replace("\\n", "\n"),
        platform_public_key=_env(f"SMILEPAYZ_{env}_PLATFORM_PUBLIC_KEY").replace("\\n", "\n"),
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
