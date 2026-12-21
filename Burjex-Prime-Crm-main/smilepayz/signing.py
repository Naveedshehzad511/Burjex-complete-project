"""SmilePayz v2.0 signatures (SHA256withRSA, base64).

Two different rules - never mix them:

* Requests we send:   sign  ``X-TIMESTAMP|merchantSecret|minifiedBody``  with OUR private key.
  (Official SmilePayz demo, v2/india/pay_in_request_demo.py.)
* Callbacks we get:   verify ``tradeNo|X-TIMESTAMP``  with SMILEPAYZ'S platform public key.
  Kept in :func:`callback_string_to_verify` only, so it can be checked against the official callback page in one place.
"""

from __future__ import annotations

import base64
import json
from datetime import datetime
from zoneinfo import ZoneInfo

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

TIMESTAMP_ZONE = ZoneInfo("Asia/Kolkata")


def timestamp_now() -> str:
    """e.g. 2026-12-21T10:15:30+05:30 (ISO-8601, seconds, with offset)."""
    return datetime.now(TIMESTAMP_ZONE).isoformat(timespec="seconds")


def minify(body: dict) -> str:
    """The exact JSON text that is both signed and sent."""
    return json.dumps(body, separators=(",", ":"), ensure_ascii=False)


def _pem(key: str, kind: str) -> bytes:
    key = (key or "").strip()
    if "-----BEGIN" in key:
        return key.encode()
    body = "".join(key.split())
    lines = "\n".join(body[i : i + 64] for i in range(0, len(body), 64))
    return f"-----BEGIN {kind}-----\n{lines}\n-----END {kind}-----\n".encode()


def request_string_to_sign(timestamp: str, merchant_secret: str, minified_body: str) -> str:
    return f"{timestamp}|{merchant_secret}|{minified_body}"


def sign_request(*, timestamp: str, merchant_secret: str, minified_body: str, private_key: str) -> str:
    key = load_private_key(private_key)
    data = request_string_to_sign(timestamp, merchant_secret, minified_body).encode("utf-8")
    return base64.b64encode(key.sign(data, padding.PKCS1v15(), hashes.SHA256())).decode()


def callback_string_to_verify(*, trade_no: str, timestamp: str) -> str:
    return f"{trade_no}|{timestamp}"


def verify_callback(*, trade_no: str, timestamp: str, signature: str, platform_public_key: str) -> bool:
    """True only for a well-formed signature made by SmilePayz over this callback's tradeNo and timestamp."""
    if not (trade_no and timestamp and signature and platform_public_key):
        return False
    try:
        key = serialization.load_pem_public_key(_pem(platform_public_key, "PUBLIC KEY"))
        sig = base64.b64decode(signature.strip(), validate=True)
        key.verify(
            sig,
            callback_string_to_verify(trade_no=trade_no, timestamp=timestamp).encode("utf-8"),
            padding.PKCS1v15(),
            hashes.SHA256(),
        )
        return True
    except (InvalidSignature, ValueError, TypeError):
        return False


# ------------------------------------------------------------------------------------------ key helpers

def _bare(pem: bytes) -> str:
    """The base64 body of a PEM block on one line (the form SmilePayz's panel takes)."""
    return "".join(l for l in pem.decode().splitlines() if l and not l.startswith("-----"))


def generate_private_key() -> str:
    """A new 2048-bit RSA private key, PKCS#8 PEM."""
    from cryptography.hazmat.primitives.asymmetric import rsa

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    return key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
    ).decode()


def load_private_key(text: str):
    """Accepts PKCS#8 or PKCS#1 PEM, or the bare base64 of either. Raises ValueError when unreadable."""
    text = (text or "").strip()
    tries = [text.encode()] if "-----BEGIN" in text else [_pem(text, "PRIVATE KEY"), _pem(text, "RSA PRIVATE KEY")]
    for raw in tries:
        try:
            return serialization.load_pem_private_key(raw, password=None)
        except (ValueError, TypeError):
            continue
    raise ValueError("not a readable RSA private key")


def normalize_private_key(text: str) -> str:
    """The key as PKCS#8 PEM, whatever form it was pasted in (raises ValueError when unreadable)."""
    return load_private_key(text).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
    ).decode()


def public_key_of(private_key: str) -> str:
    """Our public key (one line of base64) to give SmilePayz; '' when the private key is unreadable."""
    try:
        pub = load_private_key(private_key).public_key()
    except ValueError:
        return ""
    return _bare(pub.public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))


def check_public_key(text: str) -> bool:
    try:
        serialization.load_pem_public_key(_pem(text, "PUBLIC KEY"))
        return True
    except (ValueError, TypeError):
        return False
