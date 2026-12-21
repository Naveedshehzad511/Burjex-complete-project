"""SmilePayz India deposits: create the order, handle the callback, reconcile.

Money rules (see tests_smilepayz.py):
* A deposit is credited ONLY from a callback whose signature verifies and whose status is SUCCESS.
* The amount credited is the callback's money.amount (INR), never the amount the client asked for.
* INR is turned into USD with the rate locked on the order when it was created, rounded down to the cent.
* One order is credited at most once (row lock + unique ProcessedAction + OneToOne transaction).
* A redirect back from the payment page, or an inquiry answer, never credits anything.
"""

from __future__ import annotations

import json
import logging
import secrets
from dataclasses import dataclass
from datetime import timedelta
from decimal import ROUND_DOWN, Decimal, InvalidOperation

from django.db import IntegrityError
from django.db import transaction as db_transaction
from django.utils import timezone

from . import client, config, signing
from .models import SmilePayzCallbackLog, SmilePayzDeposit, SmilePayzSettings

logger = logging.getLogger(__name__)

CENT = Decimal("0.01")
SUCCESS = "SUCCESS"
FAILED_STATUSES = {"FAILED", "FAIL", "CLOSED", "CANCELLED", "CANCELED", "REJECTED"}
EXPIRED_STATUSES = {"EXPIRED", "TIMEOUT"}
MAX_OPEN_ORDERS = 5  # unpaid orders one client may hold in 30 minutes


# --------------------------------------------------------------------------------------------- create

def _new_order_no() -> str:
    return ("BXP" + secrets.token_hex(16))[:32]  # 32 characters, the SmilePayz limit


def _money(value) -> Decimal | None:
    try:
        d = Decimal(str(value).strip())
    except (InvalidOperation, TypeError, ValueError):
        return None
    if not d.is_finite():
        return None
    return d


def is_available() -> tuple[bool, str]:
    s = SmilePayzSettings.get_solo()
    if not s.enabled:
        return False, "India UPI deposits are not available."
    if s.inr_per_usd <= 0:
        return False, "India UPI deposits are not available (rate not set)."
    creds = config.credentials()
    if not creds.complete:
        return False, "India UPI deposits are not available."
    if not config.callback_url().startswith("https://"):
        return False, "India UPI deposits are not available."
    return True, ""


def public_settings() -> dict:
    s = SmilePayzSettings.get_solo()
    ok, _ = is_available()
    return {
        "enabled": ok,
        "name": s.display_name,
        "currency": "INR",
        "inr_per_usd": str(s.inr_per_usd),
        "min_amount": str(s.min_amount_inr),
        "max_amount": str(s.max_amount_inr),
    }


def _return_url(order_no: str) -> str:
    """Where the payment page sends the client back: the portal's Deposit page, told which order to show.
    Only for display; the portal reads the status from the CRM and nothing is credited by this visit."""
    base = config.redirect_url()
    return f"{base}{'&' if '?' in base else '?'}spz={order_no}"


def _validate_target(user, acc_str: str):
    from accounts.models import MT5Account
    from admin_panel.models import TradingAccount

    acc_str = (acc_str or "").strip()
    if not acc_str or acc_str == "wallet":
        return ""
    acc = (
        TradingAccount.objects.select_related("mt5_account")
        .filter(
            account_number=acc_str,
            user=user,
            status=TradingAccount.Status.ACTIVE,
            mt5_account__account_type=MT5Account.AccountType.LIVE,
            mt5_account__deposit_enabled=True,
        )
        .first()
    )
    return acc.account_number if acc else None


@dataclass
class CreateResult:
    ok: bool
    message: str
    deposit: SmilePayzDeposit | None = None


def create_deposit(user, *, amount_inr, trading_account: str = "") -> CreateResult:
    from api.services.treasury_service import check_deposit_allowed

    allowed, msg = check_deposit_allowed(user)
    if not allowed:
        return CreateResult(False, msg)
    ok, msg = is_available()
    if not ok:
        return CreateResult(False, msg)
    s = SmilePayzSettings.get_solo()

    amount = _money(amount_inr)
    if amount is None or amount <= 0:
        return CreateResult(False, "Enter a valid amount in INR.")
    if amount != amount.to_integral_value():
        return CreateResult(False, "Enter a whole number of rupees.")
    if s.min_amount_inr > 0 and amount < s.min_amount_inr:
        return CreateResult(False, f"Minimum deposit is {s.min_amount_inr:.0f} INR.")
    if s.max_amount_inr > 0 and amount > s.max_amount_inr:
        return CreateResult(False, f"Maximum deposit is {s.max_amount_inr:.0f} INR.")

    target = _validate_target(user, trading_account)
    if target is None:
        return CreateResult(False, "Select a valid live account.")

    recent = SmilePayzDeposit.objects.filter(
        user=user,
        status__in=[SmilePayzDeposit.Status.CREATED, SmilePayzDeposit.Status.PENDING],
        created_at__gte=timezone.now() - timedelta(minutes=30),
    ).count()
    if recent >= MAX_OPEN_ORDERS:
        return CreateResult(False, "You have too many unpaid India UPI orders. Please wait and try again.")

    creds = config.credentials()
    dep = SmilePayzDeposit.objects.create(
        user=user,
        environment=creds.environment,
        order_no=_new_order_no(),
        requested_amount_inr=amount.quantize(CENT),
        inr_per_usd=s.inr_per_usd,
        trading_account=target,
        payment_method=s.payment_method,
    )
    body = {
        "orderNo": dep.order_no,
        "purpose": "Deposit to Burjex Prime account",
        "merchant": {"merchantId": creds.merchant_id},
        "money": {"currency": "INR", "amount": int(amount)},
        "paymentMethod": s.payment_method,
        "expiryPeriod": int(s.expiry_minutes) * 60,
        "callbackUrl": config.callback_url(),
        "redirectUrl": _return_url(dep.order_no),
    }
    try:
        resp = client.pay_in(creds, body)
    except client.SmilePayzError as exc:
        dep.status = SmilePayzDeposit.Status.ERROR
        dep.error_message = str(exc)[:500]
        dep.save(update_fields=["status", "error_message", "updated_at"])
        return CreateResult(False, "India UPI is temporarily unavailable. Please try again.", dep)

    channel = resp.get("channel") if isinstance(resp.get("channel"), dict) else {}
    url = str(channel.get("paymentUrl") or "").strip()
    dep.create_response = resp
    dep.trade_no = str(resp.get("tradeNo") or "")[:64]
    if url.startswith("https://"):
        dep.payment_url = url[:1000]
        dep.status = SmilePayzDeposit.Status.PENDING
        dep.save(update_fields=["create_response", "trade_no", "payment_url", "status", "updated_at"])
        return CreateResult(True, "Payment page ready.", dep)

    dep.status = SmilePayzDeposit.Status.ERROR
    dep.error_message = str(resp.get("message") or resp.get("msg") or f"HTTP {resp.get('_http_status')}")[:500]
    dep.save(update_fields=["create_response", "trade_no", "status", "error_message", "updated_at"])
    logger.warning("SmilePayz pay-in refused order=%s code=%s", dep.order_no, resp.get("code"))
    return CreateResult(False, "India UPI could not start the payment. Please try again.", dep)


# --------------------------------------------------------------------------------------------- callback

@dataclass
class CallbackResult:
    http_status: int
    body: str
    result: str


def _credit_trading_account(*, user, login: str, amount: Decimal, order_no: str) -> str:
    from admin_panel.models import TradingAccount
    from btrader_integration.services import deposit_btrader_balance, is_btrader_account_row
    from btrader_integration.services import sync_account as sync_btrader

    t_acc = (
        TradingAccount.objects.select_related("mt5_account", "mt5_account__group")
        .filter(account_number=login, user=user)
        .first()
    )
    if not t_acc:
        raise RuntimeError("trading_account_not_found")
    platform_login = str(getattr(getattr(t_acc, "mt5_account", None), "login_id", None) or login)
    if is_btrader_account_row(trading_account=t_acc):
        deposit_btrader_balance(
            login=platform_login,
            amount=float(amount),
            comment=f"SmilePayz {order_no}",
            external_ref=f"spz-{order_no}"[:80],
        )
        t_acc.refresh_from_db()
        if t_acc.mt5_account_id:
            t_acc.mt5_account.refresh_from_db()
            t_acc.balance = Decimal(str(t_acc.mt5_account.balance or 0))
            t_acc.save(update_fields=["balance", "updated_at"])
        try:
            sync_btrader(platform_login)
        except Exception:
            logger.warning("BTrader sync after SmilePayz failed login=%s", platform_login, exc_info=True)
        return "btrader"
    from mt5_integration.services import mt5_balance_deposit, sync_account

    mt5_balance_deposit(int(platform_login), float(amount), f"SmilePayz {order_no}")
    try:
        sync_account(int(platform_login))
    except Exception:
        logger.warning("MT5 sync after SmilePayz failed login=%s", platform_login, exc_info=True)
    return "mt5"


def _usd(inr: Decimal, rate: Decimal) -> Decimal:
    return (inr / rate).quantize(CENT, rounding=ROUND_DOWN)


def handle_callback(*, raw_body: bytes, timestamp: str, signature: str, remote_ip: str = "") -> CallbackResult:
    log = SmilePayzCallbackLog(
        remote_ip=(remote_ip or "")[:64],
        timestamp_header=(timestamp or "")[:64],
        raw_body=(raw_body or b"").decode("utf-8", "replace")[:20000],
    )

    def done(http_status: int, body: str, result: str) -> CallbackResult:
        log.http_status = http_status
        log.result = result[:60]
        log.save()
        return CallbackResult(http_status, body, result)

    try:
        data = json.loads(raw_body or b"{}")
    except (ValueError, UnicodeDecodeError):
        return done(400, "INVALID_BODY", "invalid_json")
    if not isinstance(data, dict):
        return done(400, "INVALID_BODY", "invalid_json")

    order_no = str(data.get("orderNo") or "").strip()
    trade_no = str(data.get("tradeNo") or "").strip()
    status = str(data.get("status") or "").strip().upper()
    money = data.get("money") if isinstance(data.get("money"), dict) else {}
    log.order_no, log.trade_no, log.status = order_no[:64], trade_no[:64], status[:40]
    log.amount = str(money.get("amount") or "")[:40]

    dep = SmilePayzDeposit.objects.filter(order_no=order_no).first() if order_no else None
    log.deposit = dep
    if dep is None:
        return done(404, "UNKNOWN_ORDER", "unknown_order")

    creds = config.credentials(dep.environment)
    if not signing.verify_callback(
        trade_no=trade_no, timestamp=timestamp, signature=signature, platform_public_key=creds.platform_public_key
    ):
        logger.warning("SmilePayz callback with an invalid signature order=%s", order_no)
        return done(401, "INVALID_SIGNATURE", "invalid_signature")
    log.signature_valid = True

    if str(data.get("merchantId") or "").strip() not in ("", creds.merchant_id):
        return done(400, "MERCHANT_MISMATCH", "merchant_mismatch")
    if dep.trade_no and trade_no and dep.trade_no != trade_no:
        return done(400, "TRADE_MISMATCH", "trade_no_mismatch")

    if status != SUCCESS:
        with db_transaction.atomic():
            row = SmilePayzDeposit.objects.select_for_update().get(pk=dep.pk)
            if row.is_open:
                if status in FAILED_STATUSES:
                    row.status = SmilePayzDeposit.Status.FAILED
                elif status in EXPIRED_STATUSES:
                    row.status = SmilePayzDeposit.Status.EXPIRED
                row.trade_no = row.trade_no or trade_no[:64]
                row.save(update_fields=["status", "trade_no", "updated_at"])
        return done(200, "SUCCESS", f"status_{status.lower() or 'empty'}"[:60])

    currency = str(money.get("currency") or "").strip().upper()
    amount = _money(money.get("amount"))
    if currency != "INR":
        return done(400, "CURRENCY_MISMATCH", "currency_mismatch")
    if amount is None or amount <= 0:
        return done(400, "INVALID_AMOUNT", "invalid_amount")
    amount = amount.quantize(CENT, rounding=ROUND_DOWN)

    try:
        result, hook = _credit(dep_pk=dep.pk, trade_no=trade_no, utr=str(data.get("utr") or ""), amount_inr=amount)
    except Exception:
        logger.exception("SmilePayz credit failed order=%s", order_no)
        return done(500, "RETRY", "credit_error")  # not SUCCESS: SmilePayz will send it again
    if hook:
        _after_credit(hook)
    return done(200, "SUCCESS", result)


def _credit(*, dep_pk: int, trade_no: str, utr: str, amount_inr: Decimal) -> tuple[str, dict | None]:
    from accounts.models import User
    from transactions.models import BalanceLedger, ProcessedAction, Transaction

    with db_transaction.atomic():
        dep = SmilePayzDeposit.objects.select_for_update().get(pk=dep_pk)
        if dep.status == SmilePayzDeposit.Status.SUCCESS or dep.transaction_id:
            return "duplicate_ok", None
        try:
            with db_transaction.atomic():
                ProcessedAction.objects.create(unique_id=f"smilepayz:{dep.order_no}", action_type="smilepayz_deposit")
        except IntegrityError:
            return "duplicate_ok", None

        usd = _usd(amount_inr, dep.inr_per_usd)
        if usd <= 0:
            raise RuntimeError("amount_too_small")
        user = User.objects.select_for_update().get(pk=dep.user_id)
        wallet_before = Decimal(str(user.wallet_balance or 0))
        if dep.trading_account:
            via = _credit_trading_account(user=user, login=dep.trading_account, amount=usd, order_no=dep.order_no)
            wallet_after = wallet_before
        else:
            via = "wallet"
            user.wallet_balance = wallet_before + usd
            user.save(update_fields=["wallet_balance"])
            wallet_after = user.wallet_balance

        tx = Transaction.objects.create(
            tx_type=Transaction.TxType.CLIENT_DEPOSIT if dep.trading_account else Transaction.TxType.WALLET_DEPOSIT,
            status=Transaction.Status.COMPLETED,
            actor=user,
            amount=usd,
            currency="USD",
            reference=f"SPZ:{dep.order_no}",
            request_uid=f"spz-{dep.order_no}"[:64],
            notes=(
                f"Target Account: {dep.trading_account or 'Wallet'}\n"
                f"SmilePayz India UPI ({via}). Paid {amount_inr} INR at {dep.inr_per_usd} INR/USD"
                f" (asked {dep.requested_amount_inr} INR). tradeNo {trade_no or dep.trade_no}, UTR {utr or '-'}."
            ),
            processed_at=timezone.now(),
        )
        BalanceLedger.objects.create(
            user=user,
            entry_type=BalanceLedger.EntryType.DEPOSIT_APPROVE,
            amount=usd,
            currency="USD",
            wallet_before=wallet_before,
            wallet_after=wallet_after,
            pending_before=Decimal(str(user.pending_withdraw or 0)),
            pending_after=Decimal(str(user.pending_withdraw or 0)),
            reference=dep.order_no[:120],
            note="SmilePayz India UPI deposit",
        )
        dep.status = SmilePayzDeposit.Status.SUCCESS
        dep.trade_no = (trade_no or dep.trade_no)[:64]
        dep.utr = utr[:64]
        dep.credited_amount_inr = amount_inr
        dep.credited_amount_usd = usd
        dep.transaction = tx
        dep.credited_at = timezone.now()
        dep.save(
            update_fields=[
                "status", "trade_no", "utr", "credited_amount_inr", "credited_amount_usd", "transaction",
                "credited_at", "updated_at",
            ]
        )
    return "credited", {"user_id": user.pk, "usd": usd, "inr": amount_inr, "order_no": dep.order_no}


def _after_credit(hook: dict) -> None:
    """Notifications only; a failure here never touches the money already booked."""
    try:
        from django.urls import reverse

        from accounts.models import User
        from admin_panel.templated_mail import send_event_email
        from enterprise.staff_notify import broadcast_staff_notification

        user = User.objects.filter(pk=hook["user_id"]).first()
        if not user:
            return
        try:
            from ib.level_progress import bump_team_deposit_from_transaction

            bump_team_deposit_from_transaction(user.pk, hook["usd"])
        except Exception:
            logger.warning("SmilePayz IB progress update failed", exc_info=True)
        tok = f"[spz_deposit:{hook['order_no']}]"
        broadcast_staff_notification(
            "New India UPI deposit received",
            f"{tok} {user.display_name()} · {hook['usd']} USD ({hook['inr']} INR)",
            action_url=reverse("admin-smilepayz"),
            dedupe_body_contains=tok,
        )
        send_event_email(
            "deposit_approved", to_email=user.email, user=user, extra_context={"amount": f"{hook['usd']} USD"}
        )
    except Exception:
        logger.exception("SmilePayz post-credit notifications failed")


# --------------------------------------------------------------------------------------------- inquiry

def _inquiry_status(resp: dict) -> str:
    for node in (resp, resp.get("data") if isinstance(resp.get("data"), dict) else {}):
        v = node.get("status") if isinstance(node, dict) else None
        if v:
            return str(v).strip().upper()
    return ""


def inquire(dep: SmilePayzDeposit) -> SmilePayzDeposit:
    """Ask SmilePayz for the order's state and record it. Never credits: money moves only on a signed callback.
    A FAILED / EXPIRED answer closes an open order."""
    creds = config.credentials(dep.environment)
    try:
        resp = client.inquiry(creds, order_no=dep.order_no, trade_no=dep.trade_no)
    except client.SmilePayzError as exc:
        resp = {"error": str(exc)[:300]}
    status = _inquiry_status(resp)
    with db_transaction.atomic():
        row = SmilePayzDeposit.objects.select_for_update().get(pk=dep.pk)
        row.last_inquiry_response = resp
        row.last_inquiry_status = status[:40]
        row.last_inquiry_at = timezone.now()
        fields = ["last_inquiry_response", "last_inquiry_status", "last_inquiry_at", "updated_at"]
        if row.is_open and status in FAILED_STATUSES:
            row.status = SmilePayzDeposit.Status.FAILED
            fields.append("status")
        elif row.is_open and status in EXPIRED_STATUSES:
            row.status = SmilePayzDeposit.Status.EXPIRED
            fields.append("status")
        row.save(update_fields=fields)
    return row


def needs_attention(dep: SmilePayzDeposit) -> bool:
    """SmilePayz says paid, but we have not credited (no valid callback yet)."""
    return dep.is_open and dep.last_inquiry_status == SUCCESS
