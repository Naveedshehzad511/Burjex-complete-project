"""BTrader "price.alert" webhook event -> in-app notification + push to the client's phone.

The trading platform fires each alert once (ACTIVE -> TRIGGERED), but the outbox delivers at least once,
so the alert id is remembered for a week and a repeated delivery adds nothing.
Nothing here touches balances or trading data.
"""
from __future__ import annotations

import logging
from decimal import Decimal, InvalidOperation

from django.core.cache import cache
from django.db.models import Q

logger = logging.getLogger(__name__)

_SEEN_TTL = 7 * 24 * 3600


def _user_id_for_login(login: str):
    from accounts.models import MT5Account
    from admin_panel.models import TradingAccount

    uid = MT5Account.objects.filter(login_id=login).values_list("user_id", flat=True).first()
    if uid:
        return uid
    return (
        TradingAccount.objects.filter(Q(account_number=login) | Q(mt5_account__login_id=login))
        .values_list("user_id", flat=True)
        .first()
    )


def _fmt(value) -> str:
    """The price as sent, without float noise or trailing zeros (1.09000000 -> 1.09)."""
    try:
        d = Decimal(str(value))
    except (InvalidOperation, ValueError, TypeError):
        return str(value or "")
    s = format(d.normalize(), "f")
    return s


def alert_text(data: dict) -> tuple[str, str]:
    symbol = str(data.get("symbol") or "").strip() or "Symbol"
    side = "Ask" if str(data.get("field") or "").upper() == "ASK" else "Bid"
    op = "above" if str(data.get("op") or "").upper() == "ABOVE" else "below"
    title = f"Price alert: {symbol}"
    message = f"{symbol} {side} is {op} {_fmt(data.get('price'))} (now {_fmt(data.get('hitPrice'))})."
    note = str(data.get("note") or "").strip()
    if note:
        message = f"{message} {note[:120]}"
    return title, message


def handle_price_alert(login: str, data: dict) -> str:
    """Creates the client's notification (its push follows on commit). Returns what happened."""
    from accounts.models import ClientNotification

    if not login:
        return "no login"
    alert_id = str(data.get("alertId") or "").strip()
    if alert_id and not cache.add(f"btrader:price-alert:{alert_id}", 1, _SEEN_TTL):
        return "repeat"
    user_id = _user_id_for_login(str(login))
    if not user_id:
        logger.info("BTrader price alert: no CRM user for login=%s", login)
        return "no user"
    title, message = alert_text(data)
    ClientNotification.objects.create(
        user_id=user_id,
        title=title,
        message=message,
        notification_type=ClientNotification.NotificationType.PRICE_ALERT,
    )
    return "sent"
