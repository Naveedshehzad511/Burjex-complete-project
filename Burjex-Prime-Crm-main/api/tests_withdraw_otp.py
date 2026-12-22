"""Withdrawal email OTP: the code is sent by email, bound to the request, single use, limited tries."""

from decimal import Decimal
from unittest import mock

from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts.models import User
from admin_panel.models import ComplianceSettings, EmailTemplate
from api.services import treasury_service, withdraw_otp
from transactions.models import Transaction

LOCMEM = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache", "LOCATION": "wd-otp-tests"}}


@override_settings(CACHES=LOCMEM)
class WithdrawOtpTests(TestCase):
    def setUp(self):
        cache.clear()
        self.sent = []
        patcher = mock.patch.object(withdraw_otp, "_send", side_effect=self._capture)
        patcher.start()
        self.addCleanup(patcher.stop)
        for name in ("send_event_email", "send_dynamic_email"):
            p = mock.patch.object(treasury_service, name, lambda *a, **k: (True, "ok"))
            p.start()
            self.addCleanup(p.stop)

        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = True
        cs.allow_withdraw_without_kyc = True
        cs.withdrawal_requires_compliance = False
        cs.save()
        self.user = User.objects.create_user(username="c1", email="client.one@example.test", password="x", role=User.Roles.CLIENT)
        self.user.wallet_balance = Decimal("500.00")
        self.user.save(update_fields=["wallet_balance"])
        treasury_service.ensure_default_withdraw_gateways()
        self.gateway = treasury_service.withdraw_gateway_for_method("bank")
        self.gateway.whitelist_required = False  # manual bank details allowed in these tests
        self.gateway.save(update_fields=["whitelist_required"])
        self.api = APIClient()
        self.api.force_authenticate(self.user)

    def _capture(self, user, code, amount_text):
        self.sent.append((user.email, code, amount_text))
        return True

    def _post(self, amount="100.00", account="12345678", **extra):
        data = {
            "gateway": self.gateway.id,
            "method": "BANK",
            "amount": amount,
            "currency": self.gateway.currency,
            "withdraw_from": "wallet",
            "manual_bank_name": "Test Bank",
            "manual_account_name": "Client One",
            "manual_account_number": account,
            **extra,
        }
        return self.api.post("/api/v1/withdrawals/", data, format="multipart")

    def _withdrawals(self):
        return Transaction.objects.filter(actor=self.user, tx_type=Transaction.TxType.CLIENT_WITHDRAW).count()

    def test_code_is_emailed_then_the_right_code_submits_once(self):
        r = self._post()
        self.assertEqual(r.status_code, 200, r.content)
        body = r.json()["data"]
        self.assertTrue(body["otp_required"])
        self.assertEqual(body["otp_destination"], "cl********@example.test")
        self.assertEqual(len(self.sent), 1)
        self.assertEqual(self.sent[0][2], f"100.00 {self.gateway.currency}")
        self.assertEqual(self._withdrawals(), 0)

        code = self.sent[0][1]
        r = self._post(otp_code=code)
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(self._withdrawals(), 1)
        # Single use: the same code cannot submit a second withdrawal.
        r = self._post(otp_code=code)
        self.assertEqual(r.status_code, 400)
        self.assertEqual(self._withdrawals(), 1)

    def test_wrong_code_and_attempt_limit(self):
        self._post()
        code = self.sent[0][1]
        wrong = "000000" if code != "000000" else "111111"
        for _ in range(withdraw_otp.MAX_ATTEMPTS - 1):
            r = self._post(otp_code=wrong)
            self.assertEqual(r.status_code, 400)
        r = self._post(otp_code=wrong)
        self.assertIn("Too many", r.json()["message"])
        # After the limit even the right code is refused; a new code is needed.
        r = self._post(otp_code=code)
        self.assertEqual(r.status_code, 400)
        self.assertEqual(self._withdrawals(), 0)

    def test_code_does_not_work_for_another_amount_or_account(self):
        self._post(amount="100.00")
        code = self.sent[0][1]
        r = self._post(amount="400.00", otp_code=code)
        self.assertEqual(r.status_code, 400)
        r = self._post(account="99999999", otp_code=code)
        self.assertEqual(r.status_code, 400)
        self.assertEqual(self._withdrawals(), 0)
        # The original request still works with its code.
        r = self._post(amount="100.00", otp_code=code)
        self.assertEqual(r.status_code, 201, r.content)

    def test_resend_is_rate_limited(self):
        self._post()
        r = self._post()
        self.assertEqual(r.status_code, 200)
        self.assertEqual(len(self.sent), 1)  # same request within a minute: no new email, old code still valid
        r = self._post(amount="50.00")
        self.assertEqual(r.status_code, 400)  # another request within a minute: wait
        self.assertEqual(len(self.sent), 1)

    def test_expired_code(self):
        self._post()
        code = self.sent[0][1]
        with mock.patch("api.services.withdraw_otp.time.time", return_value=__import__("time").time() + withdraw_otp.OTP_TTL + 5):
            r = self._post(otp_code=code)
        self.assertEqual(r.status_code, 400)
        self.assertIn("expired", r.json()["message"])

    def test_without_the_setting_no_code_is_asked(self):
        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = False
        cs.save()
        r = self._post()
        if self.gateway.requires_2fa_for_method:
            self.skipTest("gateway itself requires 2FA")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(self.sent, [])

    def test_email_template_is_created_and_admin_editable(self):
        withdraw_otp.ensure_template()
        tpl = EmailTemplate.objects.get(event_key="withdrawal_otp")
        self.assertIn("{{otp}}", tpl.html_content)
        tpl.subject = "Custom"
        tpl.save()
        withdraw_otp.ensure_template()
        self.assertEqual(EmailTemplate.objects.get(event_key="withdrawal_otp").subject, "Custom")
