"""HTTP calls to SmilePayz. Every request is signed; nothing secret is logged or stored."""

from __future__ import annotations

import logging

import requests

from . import config, signing

logger = logging.getLogger(__name__)
TIMEOUT_SECONDS = 25


class SmilePayzError(Exception):
    pass


def _post(creds: config.Credentials, path: str, body: dict) -> dict:
    if not creds.complete:
        raise SmilePayzError("SmilePayz is not configured on the server: " + ", ".join(creds.missing()))
    minified = signing.minify(body)
    timestamp = signing.timestamp_now()
    headers = {
        "Content-Type": "application/json",
        "X-TIMESTAMP": timestamp,
        "X-SIGNATURE": signing.sign_request(
            timestamp=timestamp,
            merchant_secret=creds.merchant_secret,
            minified_body=minified,
            private_key=creds.private_key,
        ),
        "X-PARTNER-ID": creds.merchant_id,
    }
    url = creds.base_url + path
    if not url.startswith("https://"):
        raise SmilePayzError("SmilePayz URL must be HTTPS.")
    try:
        resp = requests.post(url, data=minified.encode("utf-8"), headers=headers, timeout=TIMEOUT_SECONDS)
    except requests.RequestException as exc:
        logger.warning("SmilePayz %s unreachable: %s", path, exc.__class__.__name__)
        raise SmilePayzError("SmilePayz could not be reached. Please try again.") from exc
    try:
        data = resp.json()
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        data = {"response": data}
    data.setdefault("_http_status", resp.status_code)
    return data


def pay_in(creds: config.Credentials, body: dict) -> dict:
    return _post(creds, config.PAY_IN_PATH, body)


def inquiry(creds: config.Credentials, *, order_no: str, trade_no: str = "", trade_type: int = 1) -> dict:
    body: dict = {"tradeType": trade_type, "orderNo": order_no}
    if trade_no:
        body["tradeNo"] = trade_no
    return _post(creds, config.INQUIRY_PATH, body)
