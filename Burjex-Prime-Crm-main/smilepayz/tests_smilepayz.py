"""SmilePayz India UPI: signing, callback money rules, idempotency, and that nothing but a signed SUCCESS
callback ever credits. No request reaches SmilePayz: the HTTP client is mocked and keys are generated here."""

from __future__ import annotations

import base64
import json
import os
from decimal import Decimal
from unittest import mock

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from smilepayz import services, signing
from smilepayz.models import SmilePayzCallbackLog, SmilePayzDeposit, SmilePayzSettings
from transactions.models import BalanceLedger, Transaction


def _keypair():
    k = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    priv = k.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
    ).decode()
    pub = k.public_key().public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
    ).decode()
    return k, priv, pub


MERCHANT_KEY, MERCHANT_PRIV, MERCHANT_PUB = _keypair()
PLATFORM_KEY, PLATFORM_PRIV, PLATFORM_PUB = _keypair()
OTHER_KEY, _, _ = _keypair()

ENV = {
    "SMILEPAYZ_ENV": "sandbox",
    "SMILEPAYZ_SANDBOX_MERCHANT_ID": "M100",
    "SMILEPAYZ_SANDBOX_MERCHANT_SECRET": "test-secret",
    "SMILEPAYZ_SANDBOX_PRIVATE_KEY": MERCHANT_PRIV,
    "SMILEPAYZ_SANDBOX_PLATFORM_PUBLIC_KEY": PLATFORM_PUB,
    "SMILEPAYZ_CALLBACK_URL": "https://crm.example.test/api/smilepayz/callback/",
}


def platform_sign(trade_no: str, ts: str, key=PLATFORM_KEY) -> str:
    data = f"{trade_no}|{ts}".encode()
    return base64.b64encode(key.sign(data, padding.PKCS1v15(), hashes.SHA256())).decode()


@mock.patch.dict(os.environ, ENV)
class SigningTest(TestCase):
    def test_request_signature_verifies_with_merchant_public_key(self):
        body = signing.minify({"orderNo": "X1", "money": {"currency": "INR", "amount": 500}})
        self.assertEqual(body, '{"orderNo":"X1","money":{"currency":"INR","amount":500}}')
        ts = "2026-12-21T10:00:00+05:30"
        sig = signing.sign_request(timestamp=ts, merchant_secret="test-secret", minified_body=body, private_key=MERCHANT_PRIV)
        MERCHANT_KEY.public_key().verify(
            base64.b64decode(sig), f"{ts}|test-secret|{body}".encode(), padding.PKCS1v15(), hashes.SHA256()
        )

    def test_bare_base64_keys_are_accepted(self):
        bare = "".join(l for l in PLATFORM_PUB.splitlines() if "-----" not in l)
        ts = "2026-12-21T10:00:00+05:30"
        self.assertTrue(
            signing.verify_callback(trade_no="T1", timestamp=ts, signature=platform_sign("T1", ts), platform_public_key=bare)
        )

    def test_callback_verification_fails_closed(self):
        ts = "2026-12-21T10:00:00+05:30"
        good = platform_sign("T1", ts)
        v = signing.verify_callback
        self.assertFalse(v(trade_no="T2", timestamp=ts, signature=good, platform_public_key=PLATFORM_PUB))
        self.assertFalse(v(trade_no="T1", timestamp=ts + "x", signature=good, platform_public_key=PLATFORM_PUB))
        self.assertFalse(v(trade_no="T1", timestamp=ts, signature=platform_sign("T1", ts, OTHER_KEY), platform_public_key=PLATFORM_PUB))
        self.assertFalse(v(trade_no="T1", timestamp=ts, signature="not base64!!", platform_public_key=PLATFORM_PUB))
        self.assertFalse(v(trade_no="T1", timestamp=ts, signature=good, platform_public_key=""))
        self.assertFalse(v(trade_no="T1", timestamp=ts, signature=good, platform_public_key="garbage"))


@mock.patch.dict(os.environ, ENV)
class CallbackTest(TestCase):
    def setUp(self):
        self.user = get_user_model().objects.create_user(username="spz1", email="spz1@example.com", password="Correct-Horse-1")
        self.user.wallet_balance = Decimal("10.00")
        self.user.save(update_fields=["wallet_balance"])
        self.dep = SmilePayzDeposit.objects.create(
            user=self.user,
            environment="SANDBOX",
            order_no="BXPORDER0001",
            trade_no="T-9001",
            status=SmilePayzDeposit.Status.PENDING,
            requested_amount_inr=Decimal("1000.00"),
            inr_per_usd=Decimal("85.0000"),
        )
        self.http = APIClient()
        self.ts = "2026-12-21T10:00:00+05:30"
        patcher = mock.patch.object(services, "_after_credit")
        self.after = patcher.start()
        self.addCleanup(patcher.stop)

    def post(self, *, status="SUCCESS", amount=1000, currency="INR", order_no=None, trade_no="T-9001", sig=None, merchant="M100"):
        body = {
            "orderNo": order_no or self.dep.order_no,
            "tradeNo": trade_no,
            "utr": "UTR777",
            "merchantId": merchant,
            "paymentMethod": "UPI",
            "transactionTime": "2026-12-21T10:00:00+05:30",
            "status": status,
            "money": {"currency": currency, "amount": amount},
        }
        return self.http.post(
            "/api/smilepayz/callback/",
            data=json.dumps(body),
            content_type="application/json",
            HTTP_X_TIMESTAMP=self.ts,
            HTTP_X_SIGNATURE=sig if sig is not None else platform_sign(trade_no, self.ts),
        )

    def wallet(self):
        self.user.refresh_from_db()
        return self.user.wallet_balance

    def test_success_credits_wallet_once_with_callback_amount(self):
        r = self.post()
        self.assertEqual((r.status_code, r.content), (200, b"SUCCESS"))
        self.assertEqual(r["Content-Type"], "text/plain")
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "SUCCESS")
        self.assertEqual(self.dep.credited_amount_inr, Decimal("1000.00"))
        self.assertEqual(self.dep.credited_amount_usd, Decimal("11.76"))  # 1000 / 85 = 11.7647 rounded DOWN
        self.assertEqual(self.dep.utr, "UTR777")
        self.assertEqual(self.wallet(), Decimal("21.76"))
        tx = self.dep.transaction
        self.assertEqual((tx.status, tx.amount, tx.tx_type), (Transaction.Status.COMPLETED, Decimal("11.76"), Transaction.TxType.WALLET_DEPOSIT))
        self.assertEqual(BalanceLedger.objects.filter(user=self.user).count(), 1)
        self.after.assert_called_once()

    def test_duplicate_callback_does_not_credit_twice(self):
        self.post()
        r = self.post()
        self.assertEqual((r.status_code, r.content), (200, b"SUCCESS"))
        self.assertEqual(self.wallet(), Decimal("21.76"))
        self.assertEqual(Transaction.objects.filter(reference="SPZ:BXPORDER0001").count(), 1)
        self.assertEqual(SmilePayzCallbackLog.objects.filter(result="duplicate_ok").count(), 1)

    def test_amount_differs_credits_callback_amount_not_requested(self):
        r = self.post(amount="850.50")
        self.assertEqual(r.status_code, 200)
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.requested_amount_inr, Decimal("1000.00"))
        self.assertEqual(self.dep.credited_amount_inr, Decimal("850.50"))
        self.assertEqual(self.dep.credited_amount_usd, Decimal("10.00"))  # 850.50 / 85 = 10.0058
        self.assertEqual(self.wallet(), Decimal("20.00"))

    def test_invalid_signature_credits_nothing(self):
        r = self.post(sig=platform_sign("T-9001", self.ts, OTHER_KEY))
        self.assertEqual((r.status_code, r.content), (401, b"INVALID_SIGNATURE"))
        r = self.post(sig="")
        self.assertEqual(r.status_code, 401)
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "PENDING")
        self.assertEqual(self.wallet(), Decimal("10.00"))
        self.assertFalse(Transaction.objects.exists())
        self.assertEqual(SmilePayzCallbackLog.objects.filter(signature_valid=False).count(), 2)

    def test_signature_for_other_trade_no_is_refused(self):
        # A genuine signature for another order cannot be replayed onto this one.
        r = self.post(trade_no="T-OTHER", sig=platform_sign("T-9001", self.ts))
        self.assertEqual(r.status_code, 401)
        r = self.post(trade_no="T-OTHER", sig=platform_sign("T-OTHER", self.ts))
        self.assertEqual((r.status_code, r.content), (400, b"TRADE_MISMATCH"))
        self.assertEqual(self.wallet(), Decimal("10.00"))

    def test_failed_and_expired_close_the_order_without_credit(self):
        r = self.post(status="FAILED")
        self.assertEqual((r.status_code, r.content), (200, b"SUCCESS"))
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "FAILED")
        self.assertEqual(self.wallet(), Decimal("10.00"))
        d2 = SmilePayzDeposit.objects.create(
            user=self.user, environment="SANDBOX", order_no="BXPORDER0002", trade_no="T-2",
            status="PENDING", requested_amount_inr=Decimal("500"), inr_per_usd=Decimal("85"),
        )
        self.post(status="EXPIRED", order_no=d2.order_no, trade_no="T-2")
        d2.refresh_from_db()
        self.assertEqual(d2.status, "EXPIRED")
        self.assertFalse(Transaction.objects.exists())

    def test_pending_status_changes_nothing(self):
        r = self.post(status="PROCESSING")
        self.assertEqual(r.status_code, 200)
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "PENDING")
        self.assertEqual(self.wallet(), Decimal("10.00"))

    def test_late_success_after_expiry_still_credits_real_payment(self):
        self.post(status="EXPIRED")
        self.post()
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "SUCCESS")
        self.assertEqual(self.wallet(), Decimal("21.76"))

    def test_unknown_order_currency_merchant_and_amount_are_refused(self):
        self.assertEqual(self.post(order_no="NOPE").status_code, 404)
        self.assertEqual(self.post(currency="USD").content, b"CURRENCY_MISMATCH")
        self.assertEqual(self.post(merchant="M999").content, b"MERCHANT_MISMATCH")
        self.assertEqual(self.post(amount=0).content, b"INVALID_AMOUNT")
        self.assertEqual(self.post(amount="abc").content, b"INVALID_AMOUNT")
        r = self.http.post("/api/smilepayz/callback/", data="not json", content_type="application/json")
        self.assertEqual(r.status_code, 400)
        self.assertEqual(self.wallet(), Decimal("10.00"))
        self.assertFalse(Transaction.objects.exists())

    def test_get_is_not_allowed(self):
        self.assertEqual(self.http.get("/api/smilepayz/callback/").status_code, 405)

    def test_trading_account_target_uses_platform_credit(self):
        self.dep.trading_account = "700123"
        self.dep.save(update_fields=["trading_account"])
        with mock.patch.object(services, "_credit_trading_account", return_value="mt5") as credit:
            r = self.post()
        self.assertEqual(r.status_code, 200)
        credit.assert_called_once()
        self.assertEqual(credit.call_args.kwargs["amount"], Decimal("11.76"))
        self.assertEqual(credit.call_args.kwargs["login"], "700123")
        self.assertEqual(self.wallet(), Decimal("10.00"))  # the wallet is not touched
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.transaction.tx_type, Transaction.TxType.CLIENT_DEPOSIT)

    def test_platform_failure_rolls_back_and_asks_for_retry(self):
        self.dep.trading_account = "700123"
        self.dep.save(update_fields=["trading_account"])
        with mock.patch.object(services, "_credit_trading_account", side_effect=RuntimeError("down")):
            r = self.post()
        self.assertEqual((r.status_code, r.content), (500, b"RETRY"))
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "PENDING")
        self.assertFalse(Transaction.objects.exists())
        with mock.patch.object(services, "_credit_trading_account", return_value="mt5"):
            self.assertEqual(self.post().status_code, 200)  # the retry credits once
        self.assertEqual(Transaction.objects.count(), 1)

    def test_inquiry_never_credits(self):
        with mock.patch.object(services.client, "inquiry", return_value={"code": "00", "status": "SUCCESS"}):
            row = services.inquire(self.dep)
        self.assertEqual(row.status, "PENDING")
        self.assertTrue(services.needs_attention(row))
        self.assertEqual(self.wallet(), Decimal("10.00"))
        with mock.patch.object(services.client, "inquiry", return_value={"data": {"status": "FAILED"}}):
            row = services.inquire(self.dep)
        self.assertEqual(row.status, "FAILED")
        self.assertFalse(Transaction.objects.exists())


@mock.patch.dict(os.environ, ENV)
@mock.patch("api.services.treasury_service.check_deposit_allowed", return_value=(True, ""))
class CreateDepositTest(TestCase):
    def setUp(self):
        self.user = get_user_model().objects.create_user(username="spz2", email="spz2@example.com", password="Correct-Horse-1")
        s = SmilePayzSettings.get_solo()
        s.enabled = True
        s.inr_per_usd = Decimal("85")
        s.min_amount_inr = Decimal("500")
        s.max_amount_inr = Decimal("100000")
        s.save()
        self.api = APIClient()
        self.api.force_authenticate(user=self.user)

    def test_creates_order_and_returns_payment_url(self, _allowed):
        resp = {"code": "00", "tradeNo": "T-55", "channel": {"paymentUrl": "https://pay.example.test/abc"}}
        with mock.patch.object(services.client, "pay_in", return_value=resp) as pay_in:
            r = self.api.post("/api/v1/deposits/smilepayz/", {"amount_inr": "1500"}, format="json")
        self.assertEqual(r.status_code, 201, r.content)
        data = r.json()["data"]
        self.assertEqual(data["payment_url"], "https://pay.example.test/abc")
        self.assertEqual(data["status"], "PENDING")
        body = pay_in.call_args.args[1]
        self.assertEqual(body["money"], {"currency": "INR", "amount": 1500})
        self.assertEqual(body["merchant"], {"merchantId": "M100"})
        self.assertEqual(body["callbackUrl"], ENV["SMILEPAYZ_CALLBACK_URL"])
        self.assertTrue(body["redirectUrl"].endswith(f"/deposit?spz={body['orderNo']}"))
        self.assertLessEqual(len(body["orderNo"]), 32)
        dep = SmilePayzDeposit.objects.get(order_no=data["order_no"])
        self.assertEqual((dep.trade_no, dep.inr_per_usd), ("T-55", Decimal("85.0000")))
        self.assertFalse(Transaction.objects.exists())  # creating an order credits nothing

        r = self.api.get(f"/api/v1/deposits/smilepayz/{dep.order_no}/")
        self.assertEqual(r.json()["data"]["status"], "PENDING")

    def test_amount_rules(self, _allowed):
        with mock.patch.object(services.client, "pay_in") as pay_in:
            for amt in ("100", "100.50", "abc", "-5", "200000"):
                r = self.api.post("/api/v1/deposits/smilepayz/", {"amount_inr": amt}, format="json")
                self.assertEqual(r.status_code, 400, amt)
        pay_in.assert_not_called()

    def test_disabled_or_unconfigured_is_refused(self, _allowed):
        SmilePayzSettings.objects.filter(pk=1).update(enabled=False)
        r = self.api.post("/api/v1/deposits/smilepayz/", {"amount_inr": "1000"}, format="json")
        self.assertEqual(r.status_code, 400)
        SmilePayzSettings.objects.filter(pk=1).update(enabled=True)
        with mock.patch.dict(os.environ, {"SMILEPAYZ_SANDBOX_PLATFORM_PUBLIC_KEY": ""}):
            r = self.api.post("/api/v1/deposits/smilepayz/", {"amount_inr": "1000"}, format="json")
        self.assertEqual(r.status_code, 400)
        self.assertFalse(SmilePayzDeposit.objects.exists())

    def test_gateway_error_marks_order_error(self, _allowed):
        with mock.patch.object(services.client, "pay_in", return_value={"code": "E1", "message": "bad", "_http_status": 400}):
            r = self.api.post("/api/v1/deposits/smilepayz/", {"amount_inr": "1000"}, format="json")
        self.assertEqual(r.status_code, 400)
        self.assertEqual(SmilePayzDeposit.objects.get().status, "ERROR")

    def test_other_clients_order_is_hidden(self, _allowed):
        other = get_user_model().objects.create_user(username="spz3", email="spz3@example.com", password="Correct-Horse-1")
        dep = SmilePayzDeposit.objects.create(
            user=other, environment="SANDBOX", order_no="BXPOTHER", requested_amount_inr=1000, inr_per_usd=85
        )
        self.assertEqual(self.api.get(f"/api/v1/deposits/smilepayz/{dep.order_no}/").status_code, 404)

    def test_methods_payload_has_smilepayz_block(self, _allowed):
        r = self.api.get("/api/v1/deposits/methods/")
        self.assertEqual(r.status_code, 200)
        blk = r.json()["data"]["smilepayz"]
        self.assertTrue(blk["enabled"])
        self.assertEqual(blk["inr_per_usd"], "85.0000")
        self.assertNotIn("secret", json.dumps(blk).lower())


@mock.patch.dict(os.environ, ENV)
class AdminPageTest(TestCase):
    def setUp(self):
        User = get_user_model()
        self.admin = User.objects.create_user(username="spzadm", email="spzadm@example.com", password="x", role=User.Roles.ADMIN)
        self.client_user = User.objects.create_user(username="spzc", email="spzc@example.com", password="x")
        self.dep = SmilePayzDeposit.objects.create(
            user=self.client_user, environment="SANDBOX", order_no="BXPADMIN1", trade_no="T-A",
            status="PENDING", requested_amount_inr=1000, inr_per_usd=85,
        )

    def test_page_settings_and_inquiry(self):
        self.client.force_login(self.admin)
        url = self._url("admin-smilepayz")
        r = self.client.get(url)
        self.assertEqual(r.status_code, 200)
        self.assertContains(r, "BXPADMIN1")
        self.assertNotContains(r, "test-secret")
        self.assertNotContains(r, MERCHANT_PRIV.splitlines()[1])  # no line of the private key
        r = self.client.post(url, {"enabled": "on", "inr_per_usd": "86.5", "min_amount_inr": "500", "max_amount_inr": "0", "payment_method": "CASHIER_IN", "expiry_minutes": "30", "display_name": "India UPI"})
        self.assertEqual(r.status_code, 302)
        self.assertEqual(SmilePayzSettings.get_solo().inr_per_usd, Decimal("86.5"))
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.inr_per_usd, Decimal("85"))  # existing orders keep their rate
        with mock.patch.object(services.client, "inquiry", return_value={"status": "SUCCESS"}):
            r = self.client.post(self._url("admin-smilepayz-inquire", self.dep.pk))
        self.assertEqual(r.status_code, 302)
        self.dep.refresh_from_db()
        self.assertEqual(self.dep.status, "PENDING")  # an inquiry never credits
        self.assertFalse(Transaction.objects.exists())

    def test_client_cannot_open_admin_page(self):
        self.client.force_login(self.client_user)
        r = self.client.get(self._url("admin-smilepayz"))
        self.assertNotEqual(r.status_code, 200)

    def _url(self, name, *args):
        from django.urls import reverse

        return reverse(name, args=args)


class AdminCredentialsTest(TestCase):
    """Credentials entered on the admin page: encrypted at rest, never shown back, Admin only."""

    URL = "/admin/system-management/integrations/smilepayz/"

    def setUp(self):
        User = get_user_model()
        self.admin = User.objects.create_user(username="spzk1", email="spzk1@example.com", password="x", role=User.Roles.ADMIN)
        self.banker = User.objects.create_user(username="spzk2", email="spzk2@example.com", password="x", role=User.Roles.BANKER)
        self.client.force_login(self.admin)
        env = {k: v for k, v in os.environ.items() if not k.startswith("SMILEPAYZ_")}
        patcher = mock.patch.dict(os.environ, env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)

    def save(self, **fields):
        return self.client.post(self.URL, {"action": "credentials", "env": "SANDBOX", **fields})

    def test_saved_encrypted_used_and_never_shown(self):
        from smilepayz import config

        self.save(merchant_id="21596", merchant_secret="topsecret-094a", platform_public_key=PLATFORM_PUB, private_key=MERCHANT_PRIV)
        s = SmilePayzSettings.get_solo()
        self.assertEqual(s.sandbox_merchant_id, "21596")
        self.assertNotIn("topsecret", s.sandbox_merchant_secret_enc)  # encrypted at rest
        self.assertNotIn("PRIVATE KEY", s.sandbox_private_key_enc)
        c = config.credentials("SANDBOX")
        self.assertTrue(c.complete)
        self.assertEqual(c.merchant_secret, "topsecret-094a")
        self.assertEqual(c.sources["MERCHANT_SECRET"], "admin")
        page = self.client.get(self.URL).content.decode()
        self.assertNotIn("topsecret-094a", page)
        self.assertNotIn(MERCHANT_PRIV.splitlines()[1], page)
        self.assertIn("ends 094a", page)
        self.assertIn(signing.public_key_of(MERCHANT_PRIV), page)  # our public key is shown to copy

    def test_blank_fields_keep_saved_values(self):
        self.save(merchant_id="21596", merchant_secret="first-secret")
        self.save(merchant_id="21596", merchant_secret="")
        from smilepayz import config

        self.assertEqual(config.credentials("SANDBOX").merchant_secret, "first-secret")

    def test_invalid_keys_are_refused(self):
        self.save(platform_public_key="not a key", merchant_secret="s1")
        s = SmilePayzSettings.get_solo()
        self.assertEqual((s.sandbox_platform_public_key, s.sandbox_merchant_secret_enc), ("", ""))  # nothing saved
        self.save(private_key="garbage")
        self.assertEqual(SmilePayzSettings.get_solo().sandbox_private_key_enc, "")

    def test_generate_key_pair_and_replace_needs_confirmation(self):
        from smilepayz import config

        self.client.post(self.URL, {"action": "generate_key", "env": "SANDBOX"})
        first = config.credentials("SANDBOX").private_key
        self.assertIn("PRIVATE KEY", first)
        self.client.post(self.URL, {"action": "generate_key", "env": "SANDBOX"})
        self.assertEqual(config.credentials("SANDBOX").private_key, first)  # not replaced without the tick
        self.client.post(self.URL, {"action": "generate_key", "env": "SANDBOX", "confirm_replace": "on"})
        self.assertNotEqual(config.credentials("SANDBOX").private_key, first)

    def test_sandbox_and_production_are_separate_and_switch_needs_confirmation(self):
        from smilepayz import config

        self.save(merchant_id="SB1")
        self.client.post(self.URL, {"action": "credentials", "env": "PRODUCTION", "merchant_id": "PR1"})
        self.assertEqual(config.credentials("SANDBOX").merchant_id, "SB1")
        self.assertEqual(config.credentials("PRODUCTION").merchant_id, "PR1")
        self.client.post(self.URL, {"action": "environment", "env": "PRODUCTION"})
        self.assertEqual(config.environment(), "SANDBOX")
        self.client.post(self.URL, {"action": "environment", "env": "PRODUCTION", "confirm_production": "on"})
        self.assertEqual(config.environment(), "PRODUCTION")

    def test_server_environment_overrides_saved_values(self):
        from smilepayz import config

        self.save(merchant_id="FROM-ADMIN")
        with mock.patch.dict(os.environ, {"SMILEPAYZ_SANDBOX_MERCHANT_ID": "FROM-SERVER", "SMILEPAYZ_ENV": "sandbox"}):
            c = config.credentials()
            self.assertEqual((c.merchant_id, c.sources["MERCHANT_ID"]), ("FROM-SERVER", "server"))

    def test_banker_can_view_but_not_change_keys(self):
        self.client.force_login(self.banker)
        self.assertEqual(self.client.get(self.URL).status_code, 200)
        self.save(merchant_id="HACK", merchant_secret="x")
        s = SmilePayzSettings.get_solo()
        self.assertEqual((s.sandbox_merchant_id, s.sandbox_merchant_secret_enc), ("", ""))

    def test_unreadable_saved_secret_counts_as_missing(self):
        from smilepayz import config

        s = SmilePayzSettings.get_solo()
        s.sandbox_merchant_secret_enc = "gAAAA-broken-token"
        s.save()
        self.assertEqual(config.credentials("SANDBOX").merchant_secret, "")

    def test_deposit_works_with_admin_saved_credentials(self):
        self.save(merchant_id="21596", merchant_secret="sec", platform_public_key=PLATFORM_PUB, private_key=MERCHANT_PRIV)
        user = get_user_model().objects.create_user(username="spzk3", email="spzk3@example.com", password="x")
        dep = SmilePayzDeposit.objects.create(
            user=user, environment="SANDBOX", order_no="BXPKEYS1", trade_no="TK1", status="PENDING",
            requested_amount_inr=850, inr_per_usd=85,
        )
        ts = "2026-12-21T10:00:00+05:30"
        body = {"orderNo": dep.order_no, "tradeNo": "TK1", "merchantId": "21596", "status": "SUCCESS",
                "money": {"currency": "INR", "amount": 850}}
        with mock.patch.object(services, "_after_credit"):
            r = self.client.post("/api/smilepayz/callback/", data=json.dumps(body), content_type="application/json",
                                 HTTP_X_TIMESTAMP=ts, HTTP_X_SIGNATURE=platform_sign("TK1", ts))
        self.assertEqual(r.status_code, 200, r.content)
        user.refresh_from_db()
        self.assertEqual(user.wallet_balance, Decimal("10.00"))
