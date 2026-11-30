"""Cashback: earning on BTrader closes, the balance, transfers and withdrawals.

Rules confirmed by the client (see btrader/docs/14-cashback-plan.md):
- every qualifying closed trade earns, pro rata to the lots closed (each partial close for its own lots);
- the cost is what the trade really paid: the spread at open (Ask - Bid of the group's quote) and / or the commission;
- real accounts only, held at least the minimum time (counted from the open), cashback switched on;
- the rule in force at close; a rule naming the symbol beats an "all symbols" rule of the same group;
- credited at once; the IB commission is paid independently.
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta, timezone as dt_timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP

from django.db import IntegrityError, transaction
from django.db.models import Q, Sum
from django.utils import timezone
from django.utils.dateparse import parse_datetime

from cashback.models import CashbackLedger, CashbackProcessedDeal, CashbackRule, CashbackSettings

logger = logging.getLogger(__name__)

ZERO = Decimal("0")
_Q4 = Decimal("0.0001")
_CENT = Decimal("0.01")
Kind = CashbackLedger.Kind
Status = CashbackLedger.Status


def _dec(value, default: str | None = "0") -> Decimal | None:
    try:
        if value is None or value == "":
            return None if default is None else Decimal(default)
        return Decimal(str(value))
    except (InvalidOperation, ValueError, TypeError):
        return None if default is None else Decimal(default)


def _when(value) -> datetime | None:
    if not value:
        return None
    dt = parse_datetime(str(value))
    if dt is not None and timezone.is_naive(dt):
        dt = dt.replace(tzinfo=dt_timezone.utc)
    return dt


def base_symbol(name: str) -> str:
    """XAUUSD.p / XAUUSD.e / XAUUSD -> XAUUSD."""
    return (name or "").strip().split(".")[0].upper()


# ── Rules ────────────────────────────────────────────────────────────────────────────────────────


def find_rule(group_name: str, symbol: str) -> CashbackRule | None:
    """The active rule for this group and symbol: one naming the symbol first, else the group's "all symbols" rule.
    A rule's symbol matches the trade's client symbol exactly, or the same instrument under another suffix."""
    group = (group_name or "").strip()
    if not group:
        return None
    rules = list(CashbackRule.objects.filter(is_active=True, group_name__iexact=group).order_by("-updated_at", "-id"))
    sym = (symbol or "").strip().upper()
    base = base_symbol(sym)
    specific = [r for r in rules if not r.all_symbols]
    for r in specific:
        if any(str(s).strip().upper() == sym for s in r.symbols or []):
            return r
    for r in specific:
        if any(base_symbol(str(s)) == base for s in r.symbols or []):
            return r
    return next((r for r in rules if r.all_symbols), None)


# ── Earning ──────────────────────────────────────────────────────────────────────────────────────


def _record(deal_id: str, login: str, symbol: str, outcome: str, entry=None) -> dict:
    try:
        CashbackProcessedDeal.objects.get_or_create(
            deal_id=deal_id[:64], defaults={"login": login[:64], "symbol": symbol[:64], "outcome": outcome, "entry": entry}
        )
    except IntegrityError:
        pass
    return {"credited": entry is not None, "reason": outcome}


def credit_close(data: dict) -> dict:
    """Pay cashback for one BTrader close (`position.closed` event). Idempotent on the deal id."""
    login = str(data.get("login") or "").strip()
    deal_id = str(data.get("dealId") or data.get("deal_id") or "").strip()
    symbol = str(data.get("clientSymbol") or data.get("symbol") or "").strip()
    lots = _dec(data.get("volume"))
    if not login or not deal_id or not symbol or not lots or lots <= 0:
        return {"credited": False, "reason": "missing_fields"}
    reference = f"CB-EARN-{deal_id}"[:120]
    if CashbackProcessedDeal.objects.filter(deal_id=deal_id[:64]).exists() or CashbackLedger.objects.filter(reference=reference).exists():
        return {"credited": False, "reason": "duplicate"}

    cfg = CashbackSettings.get_solo()
    if not cfg.enabled:
        return _record(deal_id, login, symbol, "disabled")

    from accounts.models import MT5Account

    mt5 = MT5Account.objects.select_related("user").filter(login_id=login).first()
    if not mt5 or not mt5.user_id:
        return {"credited": False, "reason": "unknown_login"}  # not recorded: the account may be synced later
    if mt5.account_type == MT5Account.AccountType.DEMO:
        return _record(deal_id, login, symbol, "demo")

    spread_cost = _dec(data.get("spreadCost"), None)
    commission = _dec(data.get("commission"), None)
    if spread_cost is None and commission is None:
        return _record(deal_id, login, symbol, "no_cost_data")  # opened before the engine recorded costs

    opened_at, closed_at = _when(data.get("openedAt")), _when(data.get("closedAt"))
    if not opened_at or not closed_at:
        return _record(deal_id, login, symbol, "no_times")
    if (closed_at - opened_at).total_seconds() < cfg.min_hold_seconds:
        return _record(deal_id, login, symbol, "short_hold")

    group_name = str(data.get("groupName") or "").strip()
    rule = find_rule(group_name, symbol)
    if rule is None or rule.percent <= 0:
        return _record(deal_id, login, symbol, "no_rule")

    spread_cost = max(spread_cost or ZERO, ZERO)
    commission = max(commission or ZERO, ZERO)
    cost = spread_cost + commission
    amount = (cost * rule.percent / Decimal("100")).quantize(_Q4, rounding=ROUND_HALF_UP)
    if amount <= 0:
        return _record(deal_id, login, symbol, "zero")

    try:
        with transaction.atomic():
            entry = CashbackLedger.objects.create(
                user=mt5.user,
                kind=Kind.EARN,
                status=Status.COMPLETED,
                amount=amount,
                currency=str(data.get("currency") or "USD")[:10],
                reference=reference,
                login=login[:64],
                group_name=group_name[:120],
                symbol=symbol[:64],
                deal_id=deal_id[:64],
                position_id=str(data.get("positionId") or "")[:64],
                side=str(data.get("side") or "")[:8],
                lots=lots,
                spread_points=float(data["spreadPoints"]) if data.get("spreadPoints") is not None else None,
                spread_cost=spread_cost.quantize(_Q4),
                commission=commission.quantize(_Q4),
                percent=rule.percent,
                rule=rule,
                opened_at=opened_at,
                closed_at=closed_at,
            )
            CashbackProcessedDeal.objects.create(
                deal_id=deal_id[:64], login=login[:64], symbol=symbol[:64], outcome="credited", entry=entry
            )
    except IntegrityError:
        return {"credited": False, "reason": "duplicate"}
    logger.info("Cashback deal=%s login=%s symbol=%s lots=%s cost=%s pct=%s amount=%s", deal_id, login, symbol, lots, cost, rule.percent, amount)
    return {"credited": True, "reason": "credited", "amount": str(amount), "entry_id": entry.id}


# ── Balance ──────────────────────────────────────────────────────────────────────────────────────


def _counted(qs):
    """Rows that count toward the balance: completed credits, and debits that are pending or completed."""
    return qs.filter(Q(amount__gt=0, status=Status.COMPLETED) | Q(amount__lt=0, status__in=[Status.PENDING, Status.COMPLETED]))


def available(user) -> Decimal:
    total = _counted(CashbackLedger.objects.filter(user=user)).aggregate(s=Sum("amount"))["s"] or ZERO
    return max(Decimal(total), ZERO)


def summary(user) -> dict:
    rows = CashbackLedger.objects.filter(user=user)

    def total(qs) -> Decimal:
        return Decimal(qs.aggregate(s=Sum("amount"))["s"] or ZERO)

    cfg = CashbackSettings.get_solo()
    q2 = lambda d: str(Decimal(d).quantize(_CENT, rounding=ROUND_HALF_UP))  # noqa: E731
    return {
        "enabled": cfg.enabled,
        "available": q2(available(user)),
        "total_earned": q2(total(rows.filter(kind=Kind.EARN, status=Status.COMPLETED))),
        "transferred": q2(-total(rows.filter(kind__in=[Kind.TO_WALLET, Kind.TO_ACCOUNT], status=Status.COMPLETED))),
        "withdrawn": q2(-total(rows.filter(kind=Kind.WITHDRAW, status=Status.COMPLETED))),
        "pending": q2(-total(rows.filter(amount__lt=0, status=Status.PENDING))),
        "min_transfer": q2(cfg.min_transfer),
        "currency": "USD",
    }


def entry_json(e: CashbackLedger) -> dict:
    def s(v):
        return None if v is None else str(v)

    return {
        "id": e.reference,
        "type": e.kind,
        "status": e.status,
        "amount": str(e.amount.quantize(_CENT, rounding=ROUND_HALF_UP)),
        "created_at": e.created_at.isoformat(),
        "login": e.login,
        "account_type": e.group_name,
        "symbol": e.symbol,
        "ticket": e.position_id[:8] if e.position_id else "",
        "lots": s(e.lots),
        "spread": s(e.spread_cost),
        "commission": s(e.commission),
        "percent": s(e.percent),
        "opened_at": e.opened_at.isoformat() if e.opened_at else None,
        "closed_at": e.closed_at.isoformat() if e.closed_at else None,
        "method": e.note if e.kind == Kind.WITHDRAW else "",
        "note": e.note,
    }


def history(user, *, kind: str = "all", login: str = "", days: int = 0, page: int = 1, size: int = 20) -> dict:
    qs = CashbackLedger.objects.filter(user=user)
    if kind == "earn":
        qs = qs.filter(kind=Kind.EARN)
    elif kind == "transfer":
        qs = qs.filter(kind__in=[Kind.TO_WALLET, Kind.TO_ACCOUNT])
    elif kind == "withdraw":
        qs = qs.filter(kind=Kind.WITHDRAW)
    if login:
        qs = qs.filter(login=login)
    if days > 0:
        qs = qs.filter(created_at__gte=timezone.now() - timedelta(days=days))
    page = max(page, 1)
    start = (page - 1) * size
    rows = list(qs.order_by("-created_at", "-id")[start : start + size + 1])
    return {"results": [entry_json(e) for e in rows[:size]], "next": len(rows) > size}


# ── Moving the balance ───────────────────────────────────────────────────────────────────────────


class CashbackError(Exception):
    """A user-facing refusal."""


def _check_amount(user, amount: Decimal, *, locked: bool) -> None:
    cfg = CashbackSettings.get_solo()
    if amount <= 0:
        raise CashbackError("Enter a valid amount.")
    if amount < cfg.min_transfer:
        raise CashbackError(f"The minimum is {cfg.min_transfer} USD.")
    if amount > available(user):
        raise CashbackError("The amount is more than your cashback available.")


def _lock_user(user):
    from accounts.models import User

    return User.objects.select_for_update().get(id=user.id)


def _restricted(user) -> bool:
    from accounts.restrictions import restriction_for_user

    r = restriction_for_user(user)
    return bool(r and (r.disable_internal_transfer or r.disable_client_area))


def transfer_to_wallet(user, amount, request_uid: str) -> CashbackLedger:
    from transactions.models import BalanceLedger

    amount = _dec(amount)
    reference = f"CB-WAL-{request_uid}"[:120]
    if (done := CashbackLedger.objects.filter(reference=reference, user=user).first()) is not None:
        return done  # the same request again: already moved once
    if _restricted(user):
        raise CashbackError("Transfers are disabled for your account. Please contact support.")
    with transaction.atomic():
        locked = _lock_user(user)
        _check_amount(locked, amount, locked=True)
        entry = CashbackLedger.objects.create(
            user=locked, kind=Kind.TO_WALLET, status=Status.COMPLETED, amount=-amount, reference=reference, actor=user
        )
        before = Decimal(str(locked.wallet_balance or 0))
        locked.wallet_balance = before + amount
        locked.save(update_fields=["wallet_balance"])
        BalanceLedger.objects.create(
            user=locked,
            entry_type=BalanceLedger.EntryType.TRANSFER_CREDIT,
            amount=amount,
            wallet_before=before,
            wallet_after=locked.wallet_balance,
            pending_before=Decimal(str(locked.pending_withdraw or 0)),
            pending_after=Decimal(str(locked.pending_withdraw or 0)),
            reference=reference,
            note="Credit to wallet from cashback",
        )
    return entry


def _live_account(user, login: str):
    from accounts.models import MT5Account
    from admin_panel.models import TradingAccount
    from btrader_integration.services import is_btrader_account_row

    acct = (
        TradingAccount.objects.select_related("mt5_account", "mt5_account__group")
        .filter(user=user, status=TradingAccount.Status.ACTIVE, mt5_account__login_id=str(login))
        .first()
    )
    if not acct or not acct.mt5_account or acct.mt5_account.account_type == MT5Account.AccountType.DEMO:
        return None
    if not is_btrader_account_row(trading_account=acct):
        return None
    return acct


def transfer_to_account(user, login: str, amount, request_uid: str) -> CashbackLedger:
    """Hold the amount (PENDING), credit the BTrader account (idempotent on the reference), then mark it done.
    A refused credit frees the amount again; an unclear answer is asked once more with the same reference and, if
    still unclear, stays PENDING (held, never paid twice) for an administrator to settle."""
    from btrader_integration.services import deposit_btrader_balance

    amount = _dec(amount)
    login = str(login or "").strip()
    reference = f"CB-ACC-{request_uid}"[:120]
    if (done := CashbackLedger.objects.filter(reference=reference, user=user).first()) is not None:
        return done
    if _restricted(user):
        raise CashbackError("Transfers are disabled for your account. Please contact support.")
    acct = _live_account(user, login)
    if acct is None:
        raise CashbackError("Select one of your real trading accounts.")
    with transaction.atomic():
        locked = _lock_user(user)
        _check_amount(locked, amount, locked=True)
        entry = CashbackLedger.objects.create(
            user=locked,
            kind=Kind.TO_ACCOUNT,
            status=Status.PENDING,
            amount=-amount,
            reference=reference,
            login=login[:64],
            # The account's B-Trader group, the same name the earnings show (not the long CRM label).
            group_name=str(
                getattr(getattr(acct.mt5_account, "group", None), "platform_group_name", "")
                or str(getattr(acct, "account_type", "") or "").split("—")[-1].strip()
            )[:120],
            actor=user,
        )
    ext = f"crm-cashback-{request_uid}"[:120]
    last_error = None
    for _ in range(2):
        try:
            deposit_btrader_balance(login=login, amount=float(amount), comment=f"Cashback {request_uid[:8]}", external_ref=ext)
            CashbackLedger.objects.filter(pk=entry.pk).update(status=Status.COMPLETED, updated_at=timezone.now())
            entry.refresh_from_db()
            return entry
        except Exception as exc:  # noqa: BLE001 - the engine's answer decides; logged below
            last_error = exc
            status = getattr(exc, "status", None)
            if status is not None and 400 <= int(status) < 500:
                break  # a clear refusal: nothing was credited
    if getattr(last_error, "status", None) is not None and 400 <= int(last_error.status) < 500:
        CashbackLedger.objects.filter(pk=entry.pk).update(status=Status.FAILED, note=str(last_error)[:255], updated_at=timezone.now())
        raise CashbackError("The trading account could not be credited. Nothing was moved.")
    logger.critical("CASHBACK TRANSFER UNCLEAR - check by hand: ref=%s login=%s amount=%s error=%s", ext, login, amount, last_error)
    raise CashbackError("The transfer is being checked. Your cashback stays held until it is confirmed.")


def hold_for_withdrawal(locked_user, amount: Decimal, request_uid: str) -> CashbackLedger:
    """Inside the withdrawal request's own transaction: move the amount from cashback to the wallet, where the normal
    withdrawal then reserves it. The cashback row stays PENDING until the withdrawal is decided (see signals)."""
    from transactions.models import BalanceLedger

    if _restricted(locked_user):
        raise CashbackError("Withdrawals from cashback are disabled for your account. Please contact support.")
    _check_amount(locked_user, amount, locked=True)
    reference = f"CB-WD-{request_uid}"[:120]
    entry = CashbackLedger.objects.create(
        user=locked_user, kind=Kind.WITHDRAW, status=Status.PENDING, amount=-amount, reference=reference, actor=locked_user
    )
    before = Decimal(str(locked_user.wallet_balance or 0))
    locked_user.wallet_balance = before + amount
    locked_user.save(update_fields=["wallet_balance"])
    BalanceLedger.objects.create(
        user=locked_user,
        entry_type=BalanceLedger.EntryType.TRANSFER_CREDIT,
        amount=amount,
        wallet_before=before,
        wallet_after=locked_user.wallet_balance,
        pending_before=Decimal(str(locked_user.pending_withdraw or 0)),
        pending_after=Decimal(str(locked_user.pending_withdraw or 0)),
        reference=reference,
        note="Cashback moved to wallet for a withdrawal request",
    )
    return entry


def settle_withdrawal(tx) -> None:
    """A withdrawal that came from cashback was decided: approved -> done; rejected -> the amount leaves the wallet
    again and is back in cashback. Safe to call more than once."""
    from transactions.models import BalanceLedger, Transaction

    entry = CashbackLedger.objects.filter(transaction_id=tx.id, kind=Kind.WITHDRAW, status=Status.PENDING).first()
    if entry is None:
        return
    if tx.status in (Transaction.Status.APPROVED, Transaction.Status.COMPLETED):
        CashbackLedger.objects.filter(pk=entry.pk, status=Status.PENDING).update(status=Status.COMPLETED, updated_at=timezone.now())
        return
    if tx.status != Transaction.Status.REJECTED:
        return
    with transaction.atomic():
        locked = _lock_user(entry.user)
        row = CashbackLedger.objects.select_for_update().get(pk=entry.pk)
        if row.status != Status.PENDING:
            return
        amount = -row.amount
        before = Decimal(str(locked.wallet_balance or 0))
        spare = before - Decimal(str(locked.pending_withdraw or 0))
        if spare < amount:
            # The wallet no longer holds it (already spent): leave the cashback row as is for an administrator.
            logger.critical("Cashback withdrawal %s rejected but wallet cannot return %s (user %s)", row.reference, amount, locked.id)
            return
        locked.wallet_balance = before - amount
        locked.save(update_fields=["wallet_balance"])
        BalanceLedger.objects.create(
            user=locked,
            entry_type=BalanceLedger.EntryType.TRANSFER_DEBIT,
            amount=amount,
            wallet_before=before,
            wallet_after=locked.wallet_balance,
            pending_before=Decimal(str(locked.pending_withdraw or 0)),
            pending_after=Decimal(str(locked.pending_withdraw or 0)),
            reference=f"{row.reference}-R"[:120],
            note="Rejected cashback withdrawal returned to cashback",
        )
        row.status = Status.REJECTED
        row.save(update_fields=["status", "updated_at"])
