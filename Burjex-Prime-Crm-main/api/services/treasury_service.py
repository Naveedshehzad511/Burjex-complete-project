"""Deposit / withdraw adapters reusing portal forms, KYC gates, and ledger rules."""

from __future__ import annotations

import logging
import uuid
from datetime import timedelta
from decimal import Decimal

from django.db import transaction
from django.db.models import Q, Sum
from django.urls import reverse
from django.utils import timezone
from django.utils.crypto import get_random_string

from accounts.kyc_policy import is_effective_kyc_approved, kyc_blocks_deposit, kyc_blocks_withdraw
from accounts.models import MT5Account, User, VerifiedBankAccount, VerifiedCryptoAddress
from accounts.restrictions import restriction_for_user
from admin_panel.email_service import send_dynamic_email
from admin_panel.models import ComplianceSettings, Match2PayIntegrationSettings, TradingAccount, WalletTreasurySettings
from admin_panel.templated_mail import send_event_email
from enterprise.audit import get_client_ip
from transactions.models import BalanceLedger, Match2PayTransaction, PaymentGateway, Transaction
from transactions import trading_withdraw as trading_withdraw_service
from transactions.real_ledger import filter_real_ledger_transactions
from transactions.services.match2pay_client import (
    ALLOWED_NETWORKS,
    NETWORK_DISPLAY_ORDER,
    create_crypto_deposit,
    crypto_method_label,
)
from user_portal.views import DepositForm, WithdrawForm, _gateway_profile, _match2pay_checkout_url, _wallet_balance_for_user

logger = logging.getLogger(__name__)


def _serialize_gateway(g: PaymentGateway) -> dict:
    profile = _gateway_profile(g)
    is_m2p = profile == "MATCH2PAY"
    return {
        "id": g.id,
        "name": g.name,
        "code": g.code,
        "scope": g.scope,
        "gateway_type": g.gateway_type,
        "payment_method": g.payment_method,
        "currency": g.currency,
        "min_amount": str(g.min_amount),
        "max_amount": str(g.max_amount),
        "processing_time": g.processing_time,
        "charges": g.charges,
        "instructions": "" if is_m2p else g.instructions,
        "description": "" if is_m2p else g.description,
        "visibility_status": g.visibility_status,
        "require_payment_proof": False if is_m2p else g.require_payment_proof,
        "whitelist_required": g.whitelist_required,
        "requires_kyc_for_method": g.requires_kyc_for_method,
        "requires_2fa_for_method": g.requires_2fa_for_method,
        "profile": profile,
        "account_name": "" if is_m2p else g.account_name,
        "bank_name": "" if is_m2p else g.bank_name,
        "account_number": "" if is_m2p else g.account_number,
        "iban": "" if is_m2p else g.iban,
        "swift_code": "" if is_m2p else g.swift_code,
        "wallet_address": "" if is_m2p else g.wallet_address,
        "network": g.network,
        "can_use": g.client_can_use(),
        # Display + conversion data the portal app needs to render the method like the web page.
        "icon": g.icon.url if g.icon else "",
        "display_badge": g.display_badge,
        "category": g.category,
        "processing_mode": g.processing_mode,
        "fee_type": g.fee_type,
        "fee_value": str(g.fee_value),
        "exchange_rate": str(g.exchange_rate),
        "rate_mode": g.rate_mode,
        "rate_markup": str(g.rate_markup),
        # Networks the client can pay this provider method on (USDT: TRC20 / ERC20 / BEP20, others per currency).
        "networks": crypto_networks_for_gateway(g) if is_m2p else [],
    }


def crypto_networks_for_gateway(gateway=None) -> list[dict]:
    currency = ((getattr(gateway, "currency", None) or "USDT") if gateway else "USDT").upper()
    if currency == "USDT":
        nets = ("TRC20", "ERC20", "BEP20")
    else:
        nets = tuple(n for n in NETWORK_DISPLAY_ORDER if n in ALLOWED_NETWORKS)
    return [{"network": n, "label": crypto_method_label(n)} for n in nets]


def deposit_gateways() -> list[dict]:
    m2p = Match2PayIntegrationSettings.get_solo()
    qs = PaymentGateway.objects.filter(
        PaymentGateway.client_visible_q(),
    ).filter(
        Q(scope=PaymentGateway.Scope.DEPOSIT) | Q(scope=PaymentGateway.Scope.BOTH)
    ).order_by("display_order", "name")
    if not m2p.enabled:
        qs = qs.exclude(gateway_type=PaymentGateway.GatewayType.THIRD_PARTY)
    return [_serialize_gateway(g) for g in qs]


_DEFAULT_WITHDRAW_GATEWAYS = (
    ("bank-withdraw", "Bank Withdrawal", PaymentGateway.PaymentMethod.BANK),
    ("crypto-withdraw", "Crypto Withdrawal", PaymentGateway.PaymentMethod.CRYPTO),
)


def _withdraw_gateway_qs():
    return PaymentGateway.objects.filter(
        PaymentGateway.client_visible_q(),
    ).filter(
        Q(scope=PaymentGateway.Scope.WITHDRAW) | Q(scope=PaymentGateway.Scope.BOTH)
    ).order_by("display_order", "name")


def ensure_default_withdraw_gateways() -> None:
    """Guarantee one payout rail per method.

    Clients choose a KYC-verified destination, never a gateway, so a missing or
    hidden Bank/Crypto withdraw rail silently breaks every withdrawal.
    """
    for code, name, method in _DEFAULT_WITHDRAW_GATEWAYS:
        if _withdraw_gateway_qs().filter(payment_method=method).exists():
            continue
        gateway, created = PaymentGateway.objects.get_or_create(
            code=code,
            defaults={
                "name": name,
                "scope": PaymentGateway.Scope.WITHDRAW,
                "gateway_type": PaymentGateway.GatewayType.LOCAL,
                "payment_method": method,
                "currency": "USD",
                "min_amount": 1,
                "max_amount": 0,
                "visibility_status": PaymentGateway.VisibilityStatus.ACTIVE,
                "is_active": True,
                "processing_mode": PaymentGateway.ProcessingMode.MANUAL,
                "whitelist_required": True,
                "instructions": "Withdraw to your KYC-verified destination. Admin approval required.",
            },
        )
        if created:
            continue
        gateway.scope = PaymentGateway.Scope.WITHDRAW
        gateway.payment_method = method
        gateway.visibility_status = PaymentGateway.VisibilityStatus.ACTIVE
        gateway.is_active = True
        gateway.save(update_fields=["scope", "payment_method", "visibility_status", "is_active"])


def withdraw_gateways() -> list[dict]:
    ensure_default_withdraw_gateways()
    return [_serialize_gateway(g) for g in _withdraw_gateway_qs()]


def withdraw_gateway_for_method(method: str) -> PaymentGateway | None:
    method = (method or "").strip().upper()
    if method in {"BANK", "CRYPTO"}:
        return _withdraw_gateway_qs().filter(payment_method=method).first()
    return None


def check_deposit_allowed(user) -> tuple[bool, str]:
    r = restriction_for_user(user)
    ws = WalletTreasurySettings.get_solo()
    if not ws.wallet_system_enabled:
        return False, "Wallet is not available."
    if not ws.allow_deposits_to_wallet:
        return False, "Deposits are disabled. Please contact support."
    if ws.wallet_deposit_maintenance:
        return False, "Deposits are temporarily under maintenance."
    if r and r.disable_deposit:
        return False, "Deposits are disabled for your account. Please contact support."
    if kyc_blocks_deposit(user, ComplianceSettings.get_solo()):
        return False, "KYC approval is required before you can deposit."
    return True, ""


def check_withdraw_allowed(user) -> tuple[bool, str]:
    r = restriction_for_user(user)
    ws = WalletTreasurySettings.get_solo()
    if not ws.wallet_system_enabled:
        return False, "Wallet is not available."
    if not ws.allow_withdrawals_from_wallet:
        return False, "Withdrawals are disabled. Please contact support."
    if ws.wallet_withdraw_maintenance:
        return False, "Withdrawals are temporarily under maintenance."
    if r and r.disable_withdraw:
        return False, "Withdrawals are disabled for your account. Please contact support."
    if kyc_blocks_withdraw(user, ComplianceSettings.get_solo()):
        return False, "KYC required before withdrawal."
    return True, ""


def create_manual_deposit(user, data, files=None) -> tuple[bool, dict]:
    ok, msg = check_deposit_allowed(user)
    if not ok:
        return False, {"message": msg}

    ws = WalletTreasurySettings.get_solo()
    m2p_settings = Match2PayIntegrationSettings.get_solo()
    form = DepositForm(data, files or {})
    if not form.is_valid():
        return False, {
            "message": "Validation failed.",
            "errors": {k: [str(e) for e in v] for k, v in form.errors.items()},
        }

    gateway = form.cleaned_data["gateway"]
    if _gateway_profile(gateway) == "MATCH2PAY":
        if not m2p_settings.enabled:
            return False, {"message": "This deposit method is not available."}
        return False, {"message": "Use the cryptocurrency deposit endpoint for this method."}
    if not gateway.client_can_use():
        return False, {"message": "This deposit method is temporarily under maintenance."}

    amt = form.cleaned_data["amount"]
    if ws.wallet_min_deposit > 0 and amt < ws.wallet_min_deposit:
        return False, {"message": f"Minimum deposit amount is {ws.wallet_min_deposit}."}
    if ws.wallet_max_deposit > 0 and amt > ws.wallet_max_deposit:
        return False, {"message": f"Maximum deposit amount is {ws.wallet_max_deposit}."}

    profile = _gateway_profile(gateway)
    need_proof = gateway.require_payment_proof or profile == "MANUAL"
    if need_proof and not form.cleaned_data.get("payment_screenshot"):
        return False, {"message": "Payment proof upload is required for this method."}

    trading_account_selection = (data.get("trading_account") or "").strip()
    if trading_account_selection and trading_account_selection != "wallet":
        base_notes = f"Target Account: {trading_account_selection}\nManual deposit request from client portal."
    else:
        base_notes = "Target Account: Wallet\nManual deposit request from client portal."
    client_notes = (form.cleaned_data.get("notes") or "").strip()
    if client_notes:
        base_notes += f"\n\nClient Notes:\n{client_notes}"

    try:
        with transaction.atomic():
            tx = Transaction.objects.create(
                tx_type=Transaction.TxType.CLIENT_DEPOSIT,
                status=Transaction.Status.PENDING,
                actor=user,
                amount=form.cleaned_data["amount"],
                currency=form.cleaned_data["currency"],
                reference=form.cleaned_data.get("reference", "") or "",
                payment_gateway=gateway,
                payment_screenshot=form.cleaned_data.get("payment_screenshot"),
                notes=base_notes,
            )
    except Exception:
        logger.exception("API deposit create failed user=%s", user.id)
        return False, {"message": "Unable to submit deposit request. Please try again."}

    return True, {
        "transaction_id": tx.id,
        "reference": tx.reference,
        "status": tx.status,
        "amount": str(tx.amount),
        "currency": tx.currency,
        "message": "Deposit request submitted successfully.",
    }


def create_crypto_deposit_session(user, data: dict) -> tuple[bool, dict]:
    ok, msg = check_deposit_allowed(user)
    if not ok:
        return False, {"message": msg}

    ws = WalletTreasurySettings.get_solo()
    m2p_settings = Match2PayIntegrationSettings.get_solo()
    if not m2p_settings.enabled:
        return False, {"message": "This deposit method is not available."}

    gateway_qs = PaymentGateway.objects.filter(
        PaymentGateway.client_visible_q(),
    ).filter(
        Q(scope=PaymentGateway.Scope.DEPOSIT) | Q(scope=PaymentGateway.Scope.BOTH)
    )
    gateway = gateway_qs.filter(id=data.get("gateway")).first()
    if not gateway or not gateway.client_can_use():
        return False, {"message": "Invalid deposit method."}
    if _gateway_profile(gateway) != "MATCH2PAY":
        return False, {"message": "Invalid deposit method."}

    network = (data.get("crypto_network") or "").strip().upper()
    if network not in ALLOWED_NETWORKS:
        return False, {"message": "Unsupported network."}

    acc_str = (data.get("trading_account") or "").strip()
    selected_account = None
    if acc_str and acc_str != "wallet":
        selected_account = (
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
        if not selected_account:
            return False, {"message": "Select a valid live account."}

    try:
        amt = Decimal(str(data.get("amount") or "0"))
    except Exception:
        amt = Decimal("0")
    if amt <= 0:
        return False, {"message": "Enter a valid amount."}
    if ws.wallet_min_deposit > 0 and amt < ws.wallet_min_deposit:
        return False, {"message": f"Minimum deposit amount is {ws.wallet_min_deposit}."}
    if ws.wallet_max_deposit > 0 and amt > ws.wallet_max_deposit:
        return False, {"message": f"Maximum deposit amount is {ws.wallet_max_deposit}."}

    currency = (gateway.currency or "USD").strip().upper()[:10] or "USD"
    ok, result = create_crypto_deposit(
        m2p_settings,
        user=user,
        gateway=gateway,
        amount=amt,
        currency=currency,
        network=network,
        trading_account_login=selected_account.account_number if selected_account else "",
    )
    if not ok:
        logger.warning("API Match2Pay create failed user=%s detail=%s", user.id, result)
        detail = result if isinstance(result, str) else "Unable to generate payment address, please try again."
        return False, {"message": detail}

    parsed = result
    try:
        with transaction.atomic():
            m2p_tx = Match2PayTransaction.objects.create(
                user=user,
                payment_gateway=gateway,
                amount=amt,
                currency=currency,
                network=network,
                payment_id=parsed["payment_id"][:120],
                address=(parsed.get("address") or "")[:255],
                qr_code_data=parsed.get("qr_code_data") or "",
                raw_create_response={
                    **(parsed.get("raw") or {}),
                    "checkout_url": _match2pay_checkout_url(parsed),
                    "trading_account": selected_account.account_number if selected_account else "wallet",
                },
            )
    except Exception:
        logger.exception("API Match2Pay session save failed user=%s", user.id)
        return False, {"message": "Unable to generate payment address, please try again."}

    return True, {
        "payment_id": m2p_tx.payment_id,
        "address": m2p_tx.address,
        "network": m2p_tx.network,
        "amount": str(m2p_tx.amount),
        "currency": m2p_tx.currency,
        "qr_code_data": m2p_tx.qr_code_data,
        "checkout_url": _match2pay_checkout_url(parsed),
        "message": "Payment session generated.",
    }


def _with_resolved_gateway(data: dict) -> tuple[dict, str]:
    """Let clients post only a KYC destination; derive the payout rail from it."""
    payload = data.dict() if hasattr(data, "dict") else dict(data)
    if payload.get("gateway"):
        return payload, ""

    ensure_default_withdraw_gateways()
    method = (payload.get("method") or payload.get("payment_method") or "").strip().upper()
    if not method:
        if payload.get("crypto_address"):
            method = PaymentGateway.PaymentMethod.CRYPTO
        elif payload.get("bank_account"):
            method = PaymentGateway.PaymentMethod.BANK
    if not method:
        return payload, "Select a withdrawal method (bank or crypto)."

    gateway = withdraw_gateway_for_method(method)
    if gateway is None:
        return payload, "This withdrawal method is not available. Please contact support."
    payload["gateway"] = gateway.id
    return payload, ""


def create_withdraw(request, user, data: dict) -> tuple[bool, dict]:
    """Mirror withdraw_feature POST business rules (wallet-only, KYC, OTP, ledger hold)."""
    ok, msg = check_withdraw_allowed(user)
    if not ok:
        return False, {"message": msg}

    ws = WalletTreasurySettings.get_solo()
    data, gateway_error = _with_resolved_gateway(data)
    if gateway_error:
        return False, {"message": gateway_error}
    form = WithdrawForm(data, user=user)
    if not form.is_valid():
        return False, {
            "message": "Validation failed.",
            "errors": {k: [str(e) for e in v] for k, v in form.errors.items()},
        }

    compliance_settings = ComplianceSettings.get_solo()
    gateway = form.cleaned_data["gateway"]
    if not gateway.client_can_use():
        return False, {"message": "This withdrawal method is temporarily under maintenance."}

    withdraw_from = (data.get("withdraw_from") or "wallet").strip()
    # Cashback: the amount moves from the cashback balance to the wallet in the request's own transaction, then
    # follows the normal wallet withdrawal (approval, emails, reports). See cashback.services.hold_for_withdrawal.
    from_cashback = withdraw_from.lower() == "cashback"
    source_account = None
    if not from_cashback and trading_withdraw_service.is_trading_source(withdraw_from):
        # Wallet-only unless an administrator has switched direct trading-account withdrawals on.
        if not ws.allow_direct_trading_withdraw:
            return False, {
                "message": "Withdrawals are only allowed from Wallet. Please transfer funds to Wallet first.",
            }
        # Ownership, status and live/BTrader eligibility are decided here from the id alone.
        source_account = trading_withdraw_service.resolve_source(user, withdraw_from)
        if source_account is None:
            return False, {"message": "Select a valid live trading account."}

    if (
        compliance_settings.withdrawal_requires_compliance
        or gateway.requires_kyc_for_method
        or ws.require_kyc_wallet_withdraw
    ):
        if not is_effective_kyc_approved(user, compliance_settings):
            return False, {"message": "Complete KYC identity approval before withdrawal."}

    request_uid = (data.get("request_uid") or "").strip() or uuid.uuid4().hex
    method = gateway.payment_method

    if method == PaymentGateway.PaymentMethod.BANK:
        selected_bank = form.cleaned_data.get("bank_account")
        has_approved_banks = VerifiedBankAccount.objects.filter(
            user=user, status=VerifiedBankAccount.Status.APPROVED
        ).exists()
        if selected_bank:
            account_details = (
                f"Type: BANK\nAccount Name: {selected_bank.account_name}\nBank Name: {selected_bank.bank_name}\n"
                f"Account Number: {selected_bank.account_number}\nIBAN: {selected_bank.iban}\nVerified Bank ID: {selected_bank.id}"
            )
        elif has_approved_banks:
            return False, {"message": "Please select a bank account from your KYC verified accounts."}
        elif gateway.whitelist_required:
            return False, {"message": "Add and verify a bank account before requesting withdrawal."}
        else:
            manual_bank = form.cleaned_data.get("manual_bank_name")
            manual_acc_name = form.cleaned_data.get("manual_account_name")
            manual_acc_num = form.cleaned_data.get("manual_account_number")
            manual_iban = form.cleaned_data.get("manual_iban")
            manual_swift = form.cleaned_data.get("manual_swift_code")
            if not manual_bank or not manual_acc_name or (not manual_acc_num and not manual_iban):
                return False, {
                    "message": "Please fill in all required bank details. Alternatively, select a verified bank account.",
                }
            account_details = (
                f"Type: BANK (Manual)\nAccount Name: {manual_acc_name}\nBank Name: {manual_bank}\n"
                f"Account Number: {manual_acc_num}\nIBAN: {manual_iban}\nSWIFT Code: {manual_swift}"
            )
    elif method == PaymentGateway.PaymentMethod.CRYPTO:
        selected_crypto = form.cleaned_data.get("crypto_address")
        has_approved_crypto = VerifiedCryptoAddress.objects.filter(
            user=user, status=VerifiedCryptoAddress.Status.APPROVED
        ).exists()
        if selected_crypto:
            wn = (selected_crypto.wallet_name or "").strip()
            account_details = (
                f"Type: CRYPTO\n"
                + (f"Wallet Name: {wn}\n" if wn else "")
                + f"Wallet Address: {selected_crypto.wallet_address}\nNetwork: {selected_crypto.network}\n"
                f"Verified Crypto ID: {selected_crypto.id}"
            )
        elif has_approved_crypto:
            return False, {"message": "Please select a crypto address from your KYC verified accounts."}
        elif gateway.whitelist_required:
            return False, {"message": "Add and verify a crypto wallet before requesting withdrawal."}
        else:
            manual_addr = form.cleaned_data.get("manual_crypto_address")
            manual_net = form.cleaned_data.get("manual_crypto_network")
            if not manual_addr or not manual_net:
                return False, {
                    "message": "Please fill in all required manual crypto details. Alternatively, select a verified crypto address.",
                }
            account_details = (
                f"Type: CRYPTO (Manual)\nWallet Address: {manual_addr}\nNetwork: {manual_net}"
            )
    else:
        return False, {"message": "Unsupported withdrawal method. Use Bank or Crypto only."}

    amount = form.cleaned_data["amount"]
    if gateway.min_amount > 0 and amount < gateway.min_amount:
        return False, {
            "message": f"Minimum withdrawal amount for this method is {gateway.min_amount} {gateway.currency}.",
        }
    if gateway.max_amount > 0 and amount > gateway.max_amount:
        return False, {
            "message": f"Maximum withdrawal amount for this method is {gateway.max_amount} {gateway.currency}.",
        }
    if ws.wallet_min_withdraw > 0 and amount < ws.wallet_min_withdraw:
        return False, {"message": f"Minimum withdrawal amount is {ws.wallet_min_withdraw}."}
    if ws.wallet_max_withdraw > 0 and amount > ws.wallet_max_withdraw:
        return False, {"message": f"Maximum withdrawal amount is {ws.wallet_max_withdraw}."}

    if ws.wallet_daily_withdraw_limit > 0:
        today_sum = (
            filter_real_ledger_transactions(
                Transaction.objects.filter(
                    actor=user,
                    tx_type__in=[
                        Transaction.TxType.CLIENT_WITHDRAW,
                        Transaction.TxType.WALLET_WITHDRAW,
                        Transaction.TxType.PENDING_WITHDRAW,
                    ],
                    created_at__date=timezone.localdate(),
                    status__in=[
                        Transaction.Status.PENDING,
                        Transaction.Status.APPROVED,
                        Transaction.Status.COMPLETED,
                    ],
                )
            ).aggregate(s=Sum("amount"))["s"]
            or 0
        )
        if Decimal(str(today_sum)) + amount > ws.wallet_daily_withdraw_limit:
            return False, {"message": "Daily withdrawal limit reached."}

    if ws.wallet_max_pending_withdrawals > 0:
        pend_n = filter_real_ledger_transactions(
            Transaction.objects.filter(
                actor=user,
                tx_type__in=[
                    Transaction.TxType.CLIENT_WITHDRAW,
                    Transaction.TxType.WALLET_WITHDRAW,
                    Transaction.TxType.PENDING_WITHDRAW,
                ],
                status=Transaction.Status.PENDING,
            )
        ).count()
        if pend_n >= ws.wallet_max_pending_withdrawals:
            return False, {"message": "Maximum pending withdrawals reached. Please wait for processing."}

    if from_cashback:
        from cashback import services as cashback_services
        from cashback.models import CashbackSettings

        cb_min = CashbackSettings.get_solo().min_transfer
        if amount < cb_min:
            return False, {"message": f"The minimum cashback withdrawal is {cb_min} USD."}
        if amount > cashback_services.available(user):
            return False, {"message": "The amount is more than your cashback available."}

    live_allowed = None
    if source_account is not None:
        # Check the live funds before an OTP is sent for a request that cannot be honoured. Open
        # positions reduce free margin; the user's other pending requests on this account count too.
        live_allowed, _snapshot, live_err = trading_withdraw_service.live_allowed(source_account)
        if live_allowed is None:
            return False, {"message": live_err}
        # Requests made now are already out of the balance; only old held ones are still inside it.
        live_allowed = max(Decimal("0"), live_allowed - trading_withdraw_service.held_in_balance(_snapshot))
        if amount > live_allowed:
            return False, {
                "message": "Insufficient available funds on the selected trading account "
                "(open positions and pending withdrawal requests reduce what can be withdrawn).",
            }

    otp_required = (
        compliance_settings.otp_email_enabled
        or compliance_settings.otp_sms_enabled
        or gateway.requires_2fa_for_method
        or ws.require_2fa_wallet_withdraw
    )
    if otp_required:
        from api.services import withdraw_otp

        # The code confirms this exact request: who, from where, how much, by which method, and to which
        # bank account / wallet address. Changing any of them needs a new code.
        fp = withdraw_otp.fingerprint(
            user.id, gateway.id, withdraw_from.lower(), amount, gateway.currency, account_details
        )
        submitted_otp = (data.get("otp_code") or "").strip()
        if not submitted_otp:
            amount_text = f"{amount} {gateway.currency or 'USD'}"
            sent = withdraw_otp.issue(user, fp, amount_text)
            if sent["error"]:
                return False, {"message": sent["error"]}
            return True, {
                "otp_required": True,
                "otp_channel": "email",
                "otp_destination": withdraw_otp.mask_email(user.email),
                "otp_expires_in": withdraw_otp.OTP_TTL,
                "otp_resend_in": sent["resend_in"],
                "gateway_id": gateway.id,
                "request_uid": request_uid,
                "message": (
                    "A verification code was sent to your email. Enter it to submit the withdrawal."
                    if sent["sent"]
                    else "A verification code was already sent to your email. Enter it to submit the withdrawal."
                ),
            }
        otp_error = withdraw_otp.verify(user, fp, submitted_otp)
        if otp_error:
            return False, {"message": otp_error, "errors": {"otp_code": [otp_error]}}

    if source_account is not None:
        return _create_trading_withdraw(
            user=user,
            form=form,
            gateway=gateway,
            account_details=account_details,
            amount=amount,
            request_uid=request_uid,
            withdraw_from=withdraw_from,
            live_allowed=live_allowed,
        )

    try:
        with transaction.atomic():
            locked_user = User.objects.select_for_update().get(id=user.id)
            if filter_real_ledger_transactions(
                Transaction.objects.select_for_update().filter(
                    actor=locked_user,
                    request_uid=request_uid,
                )
            ).exists():
                return False, {"message": "Duplicate withdrawal request blocked."}
            duplicate_cutoff = timezone.now() - timedelta(seconds=8)
            if filter_real_ledger_transactions(
                Transaction.objects.filter(
                    actor=locked_user,
                    tx_type=Transaction.TxType.CLIENT_WITHDRAW,
                    status=Transaction.Status.PENDING,
                    amount=amount,
                    payment_gateway=gateway,
                    created_at__gte=duplicate_cutoff,
                )
            ).exists():
                return False, {"message": "Duplicate withdrawal blocked. Please wait a moment."}

            if amount <= 0:
                return False, {"message": "Withdrawal amount must be greater than zero."}
            cashback_entry = None
            if from_cashback:
                from cashback.services import CashbackError, hold_for_withdrawal

                try:
                    cashback_entry = hold_for_withdrawal(locked_user, amount, request_uid)
                except CashbackError as exc:
                    transaction.set_rollback(True)
                    return False, {"message": str(exc)}
            wallet_bal = Decimal(str(locked_user.wallet_balance or 0))
            pending_before = Decimal(str(locked_user.pending_withdraw or 0))
            # Pending wallet→* internal transfers also reduce spendable balance.
            from transactions.models import InternalTransfer as _IT

            pending_xfer = (
                _IT.objects.select_for_update()
                .filter(
                    user=locked_user,
                    from_account="WALLET",
                    status=_IT.Status.PENDING,
                )
                .aggregate(s=Sum("amount"))["s"]
                or 0
            )
            available = wallet_bal - pending_before - Decimal(str(pending_xfer))
            if available < amount:
                return False, {
                    "message": "Insufficient wallet balance for this withdrawal (pending requests reduce available funds).",
                }

            locked_user.pending_withdraw = pending_before + amount
            locked_user.save(update_fields=["pending_withdraw"])
            refreshed = User.objects.select_for_update().get(id=locked_user.id)

            tx = Transaction.objects.create(
                tx_type=Transaction.TxType.CLIENT_WITHDRAW,
                status=Transaction.Status.PENDING,
                actor=locked_user,
                amount=amount,
                currency=form.cleaned_data["currency"],
                reference=form.cleaned_data.get("reference", "") or "",
                account_details=account_details,
                payment_gateway=gateway,
                notes=form.cleaned_data.get("notes", "")
                or ("Withdraw request from cashback." if from_cashback else "Withdraw request from client portal."),
                request_uid=request_uid,
                balance_snapshot_wallet=refreshed.wallet_balance,
                balance_snapshot_pending=refreshed.pending_withdraw,
            )
            if cashback_entry is not None:
                cashback_entry.transaction = tx
                cashback_entry.note = gateway.get_payment_method_display()[:255]
                cashback_entry.save(update_fields=["transaction", "note", "updated_at"])
            if refreshed.wallet_balance != wallet_bal:
                raise ValueError("Wallet balance changed unexpectedly during withdrawal submit")
            if refreshed.pending_withdraw != pending_before + amount:
                raise ValueError("Pending withdrawal reservation mismatch")

            BalanceLedger.objects.create(
                user=locked_user,
                entry_type=BalanceLedger.EntryType.WITHDRAW_HOLD,
                amount=amount,
                currency=tx.currency,
                wallet_before=wallet_bal,
                wallet_after=refreshed.wallet_balance,
                pending_before=pending_before,
                pending_after=refreshed.pending_withdraw,
                reference=str(tx.id),
                note="Withdrawal requested — amount reserved until admin approval (wallet not debited yet)",
            )
    except Exception:
        logger.exception("API withdrawal create failed", extra={"user_id": user.id})
        return False, {"message": "Unable to create withdrawal request. Please retry."}

    try:
        from enterprise.staff_notify import broadcast_staff_notification

        wdr_tok = f"[withdraw_tx:{tx.id}]"
        submitted_local = timezone.localtime(timezone.now()).strftime("%Y-%m-%d %H:%M")
        broadcast_staff_notification(
            "New Withdrawal Request",
            f"{wdr_tok} {user.display_name()} · {amount} {tx.currency} · "
            f"{gateway.get_payment_method_display()} ({gateway.name}) · {submitted_local} · Ref #{tx.id}",
            action_url=reverse("admin-pending-withdraw"),
            dedupe_body_contains=wdr_tok,
        )
    except Exception:
        logger.exception("Withdrawal staff notification failed", extra={"tx_id": tx.id})

    try:
        send_event_email(
            "withdrawal_submitted",
            to_email=user.email,
            user=user,
            extra_context={"amount": f"{amount} {form.cleaned_data['currency']}", "status": "Pending"},
        )
    except Exception:
        logger.exception("Withdrawal submitted email failed", extra={"tx_id": tx.id})

    return True, {
        "otp_required": False,
        "transaction_id": tx.id,
        "status": tx.status,
        "amount": str(tx.amount),
        "currency": tx.currency,
        "request_uid": request_uid,
        "message": "Your withdrawal request has been successfully submitted",
    }


class _ReservationRefused(Exception):
    """The trading engine would not (or could not) hold the funds for a new request."""


def _release_quietly(account, ref) -> None:
    """Best-effort release of a reservation whose request was not saved. Never raises; an unreachable engine is
    logged loudly with the reference, because a reservation without a request would hold funds."""
    if account is None or not ref:
        return
    state, err = trading_withdraw_service.release(account, ref)
    if state is None:
        logger.critical("WITHDRAWAL RESERVATION NOT RELEASED - release by hand: ref=%s error=%s", ref, err)


def _create_trading_withdraw(
    *, user, form, gateway, account_details, amount, request_uid, withdraw_from, live_allowed
) -> tuple[bool, dict]:
    """Record a withdrawal request taken from a trading account (direct-withdraw setting on).

    The wallet / `pending_withdraw` are not touched and nothing is debited yet: the account is debited
    only when an administrator approves (see transactions.trading_withdraw). The amount IS reserved in the
    trading engine in the same step, so it cannot be traded away while the request is pending; if the
    engine refuses (or cannot be reached) the request is not created. Duplicate requests are blocked by
    `request_uid` and a short same-amount window, exactly as for wallet withdrawals.
    """
    reserve_ref = None  # set before the engine is asked: even a reply that never arrived is then cleaned up
    src_for_release = None
    try:
        with transaction.atomic():
            locked_user = User.objects.select_for_update().get(id=user.id)
            if filter_real_ledger_transactions(
                Transaction.objects.select_for_update().filter(actor=locked_user, request_uid=request_uid)
            ).exists():
                return False, {"message": "Duplicate withdrawal request blocked."}
            duplicate_cutoff = timezone.now() - timedelta(seconds=8)
            if filter_real_ledger_transactions(
                Transaction.objects.filter(
                    actor=locked_user,
                    tx_type=Transaction.TxType.CLIENT_WITHDRAW,
                    status=Transaction.Status.PENDING,
                    amount=amount,
                    payment_gateway=gateway,
                    created_at__gte=duplicate_cutoff,
                )
            ).exists():
                return False, {"message": "Duplicate withdrawal blocked. Please wait a moment."}
            if amount <= 0:
                return False, {"message": "Withdrawal amount must be greater than zero."}

            # Serialise requests on this account, then count what is already pending against it.
            locked_src = trading_withdraw_service.resolve_source(locked_user, withdraw_from, lock=True)
            if locked_src is None:
                return False, {"message": "Select a valid live trading account."}
            # The engine checks the funds again under its account lock when it takes the amount out (`reserve`).
            if amount > live_allowed:
                return False, {
                    "message": "Insufficient available funds on the selected trading account "
                    "(open positions and pending withdrawal requests reduce what can be withdrawn).",
                }

            tx = Transaction.objects.create(
                tx_type=Transaction.TxType.CLIENT_WITHDRAW,
                status=Transaction.Status.PENDING,
                actor=locked_user,
                amount=amount,
                currency=form.cleaned_data["currency"],
                reference=form.cleaned_data.get("reference", "") or "",
                account_details=account_details,
                payment_gateway=gateway,
                notes=form.cleaned_data.get("notes", "")
                or f"Withdraw request from client portal (source: {trading_withdraw_service.source_label(locked_src)}).",
                request_uid=request_uid,
                trading_account=locked_src,
                balance_snapshot_wallet=locked_user.wallet_balance,
                balance_snapshot_pending=locked_user.pending_withdraw,
            )
            # Last step: hold the funds in the engine. A refusal rolls the request back with everything else.
            reserve_ref = trading_withdraw_service.reservation_ref(tx)
            src_for_release = locked_src
            reserved, reserve_msg = trading_withdraw_service.reserve(
                locked_src, amount, reserve_ref, comment=f"CRM withdrawal #{tx.id}"
            )
            if not reserved:
                raise _ReservationRefused(reserve_msg)
    except _ReservationRefused as refused:
        # Nothing was kept: release anyway in case the engine applied a reply we never received (a no-op if not).
        _release_quietly(src_for_release, reserve_ref)
        return False, {"message": str(refused)}
    except Exception:
        logger.exception("API trading-account withdrawal create failed", extra={"user_id": user.id})
        # The request is not saved, so a reservation made for it must not stay (idempotent; a no-op if none).
        _release_quietly(src_for_release, reserve_ref)
        return False, {"message": "Unable to create withdrawal request. Please retry."}

    source = trading_withdraw_service.source_label(tx.trading_account)
    try:
        from enterprise.staff_notify import broadcast_staff_notification

        wdr_tok = f"[withdraw_tx:{tx.id}]"
        submitted_local = timezone.localtime(timezone.now()).strftime("%Y-%m-%d %H:%M")
        broadcast_staff_notification(
            "New Withdrawal Request",
            f"{wdr_tok} {user.display_name()} · {amount} {tx.currency} · "
            f"{gateway.get_payment_method_display()} ({gateway.name}) · from {source} · {submitted_local} · Ref #{tx.id}",
            action_url=reverse("admin-pending-withdraw"),
            dedupe_body_contains=wdr_tok,
        )
    except Exception:
        logger.exception("Withdrawal staff notification failed", extra={"tx_id": tx.id})

    try:
        send_event_email(
            "withdrawal_submitted",
            to_email=user.email,
            user=user,
            extra_context={"amount": f"{amount} {form.cleaned_data['currency']}", "status": "Pending"},
        )
    except Exception:
        logger.exception("Withdrawal submitted email failed", extra={"tx_id": tx.id})

    return True, {
        "otp_required": False,
        "transaction_id": tx.id,
        "status": tx.status,
        "amount": str(tx.amount),
        "currency": tx.currency,
        "request_uid": request_uid,
        "withdraw_from": withdraw_from,
        "source_account": tx.trading_account.account_number,
        "message": "Your withdrawal request has been successfully submitted",
    }


def withdraw_trading_sources(user) -> tuple[bool, list[dict]]:
    """(setting on, accounts a withdrawal may be taken from, with their live withdrawable amount).

    With the setting off this is (False, []) and the client shows the wallet only. A failed live
    lookup for one account is reported on that account and never hides the wallet or the others.
    """
    if not trading_withdraw_service.direct_withdraw_enabled():
        return False, []
    rows = []
    for account in trading_withdraw_service.eligible_accounts(user):
        withdrawable, snapshot, err = trading_withdraw_service.available_now(account)
        mt5 = account.mt5_account
        rows.append(
            {
                "id": account.id,
                "key": f"{trading_withdraw_service.SOURCE_PREFIX}{account.id}",
                "account_number": account.account_number,
                "login_id": trading_withdraw_service.account_login(account),
                "account_type": account.account_type,
                "currency": account.currency,
                "balance": str(snapshot.get("balance", mt5.balance if mt5 else account.balance)),
                "free_margin": str(snapshot.get("freeMargin", mt5.free_margin if mt5 else 0)),
                "withdrawable": None if withdrawable is None else str(withdrawable),
                "error": err or None,
            }
        )
    return True, rows


def wallet_summary(user) -> dict:
    user.refresh_from_db(fields=["wallet_balance", "pending_withdraw"])
    ws = WalletTreasurySettings.get_solo()
    wallet_balance = _wallet_balance_for_user(user)
    reserved = Decimal(str(user.pending_withdraw or 0))
    available = max(Decimal("0"), wallet_balance - reserved)
    total_deposit = (
        filter_real_ledger_transactions(
            Transaction.objects.filter(
                actor=user,
                tx_type__in=[Transaction.TxType.CLIENT_DEPOSIT, Transaction.TxType.WALLET_DEPOSIT],
                status__in=[Transaction.Status.APPROVED, Transaction.Status.COMPLETED],
            )
        ).aggregate(total=Sum("amount"))["total"]
        or 0
    )
    return {
        "wallet_system_enabled": ws.wallet_system_enabled,
        "wallet_balance": str(wallet_balance),
        "pending_withdraw": str(reserved),
        "available_balance": str(available),
        "total_deposits": str(total_deposit),
        "allow_deposits": ws.allow_deposits_to_wallet and not ws.wallet_deposit_maintenance,
        "allow_withdrawals": ws.allow_withdrawals_from_wallet and not ws.wallet_withdraw_maintenance,
        "min_deposit": str(ws.wallet_min_deposit),
        "max_deposit": str(ws.wallet_max_deposit),
        "min_withdraw": str(ws.wallet_min_withdraw),
        "max_withdraw": str(ws.wallet_max_withdraw),
        "allowed_crypto_networks": list(ALLOWED_NETWORKS),
    }


def serialize_transaction(tx: Transaction) -> dict:
    return {
        "id": tx.id,
        "tx_type": tx.tx_type,
        "status": tx.status,
        "amount": str(tx.amount),
        "currency": tx.currency,
        "reference": tx.reference,
        "notes": tx.notes,
        "account_details": getattr(tx, "account_details", "") or "",
        "gateway": tx.payment_gateway.name if tx.payment_gateway_id else None,
        "gateway_id": tx.payment_gateway_id,
        "created_at": tx.created_at.isoformat() if tx.created_at else None,
        # Where a withdrawal is taken from: null = the wallet (the original behaviour).
        "source_account": tx.trading_account.account_number if tx.trading_account_id else None,
        "source": trading_withdraw_service.source_label(tx.trading_account) if tx.trading_account_id else "Wallet",
    }


def list_user_transactions(user, *, tx_types=None, limit=50):
    qs = Transaction.objects.filter(actor=user).select_related("payment_gateway", "trading_account").order_by("-created_at")
    if tx_types:
        qs = qs.filter(tx_type__in=tx_types)
    qs = filter_real_ledger_transactions(qs)
    return [serialize_transaction(tx) for tx in qs[:limit]]
