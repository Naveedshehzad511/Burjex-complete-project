"""Withdrawal email OTP: the code is sent by email, bound to the request, single use, limited tries."""

from decimal import Decimal
from unittest import mock

from django.core.cache import cache
from django.test import TestCase, override_settings
from django.urls import reverse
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

    def test_all_codes_share_one_template_and_the_subject_carries_the_code(self):
        withdraw_otp.ensure_template()
        tpl = EmailTemplate.objects.get(event_key="otp_verification")
        tpl.subject = "Your verification code"  # an older subject without the code
        tpl.save()
        withdraw_otp.ensure_template()
        self.assertEqual(EmailTemplate.objects.get(event_key="otp_verification").subject, "Your verification code")
        from admin_panel import templated_mail

        with mock.patch.object(templated_mail, "send_dynamic_email", return_value=(True, "ok")) as sdm, \
                mock.patch.object(templated_mail, "_company_name", return_value="Burjex Prime"):
            subjects = {}
            for purpose in ("email", "password", "withdrawal", ""):
                ok, _ = templated_mail.send_event_email(
                    "otp_verification", to_email=self.user.email, user=self.user,
                    extra_context={"otp": "482913", "password": "482913", "otp_purpose": purpose},
                )
                self.assertTrue(ok)
                subjects[purpose] = sdm.call_args[0][1]
                self.assertIn("482913", sdm.call_args[0][2])
                self.assertIn('display:none', sdm.call_args[0][2].split("482913")[0][-400:])
        self.assertEqual(subjects, {
            "email": "Your email verification code is 482913",
            "password": "Your password reset code is 482913",
            "withdrawal": "Your withdrawal code is 482913",
            "": "Your verification code is 482913",
        })
        self.assertEqual(withdraw_otp.EVENT_KEY, "otp_verification")

    def test_code_email_has_a_copy_button_under_the_code(self):
        from admin_panel import templated_mail

        withdraw_otp.ensure_template()
        with mock.patch.object(templated_mail, "send_dynamic_email", return_value=(True, "ok")) as sdm, \
                mock.patch.dict("os.environ", {"PORTAL_HOST": "portal.example.test"}):
            templated_mail.send_event_email(
                "otp_verification", to_email=self.user.email, user=self.user,
                extra_context={"otp": "079643", "password": "079643", "otp_purpose": "withdrawal"},
            )
        body = sdm.call_args[0][2]
        url = "https://portal.example.test/copy-code.html#079643"
        self.assertIn(url, body)
        self.assertEqual(body.count("copy-code.html"), 1)
        visible = body.split("display:none", 1)[1]
        self.assertLess(visible.find("079643"), visible.find("Copy code"))
        # No portal host configured: no button, the email still goes out.
        with mock.patch.object(templated_mail, "send_dynamic_email", return_value=(True, "ok")) as sdm, \
                mock.patch.dict("os.environ", {"PORTAL_HOST": ""}):
            templated_mail.send_event_email(
                "otp_verification", to_email=self.user.email, user=self.user,
                extra_context={"otp": "079643", "password": "079643"},
            )
        self.assertNotIn("copy-code.html", sdm.call_args[0][2])


@override_settings(CACHES=LOCMEM)
class IbWithdrawOtpTests(TestCase):
    def setUp(self):
        from ib.models import IBProfile

        cache.clear()
        self.sent = []
        patcher = mock.patch.object(withdraw_otp, "_send", side_effect=lambda u, c, a: self.sent.append(c) or True)
        patcher.start()
        self.addCleanup(patcher.stop)
        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = True
        cs.save()
        self.ib = User.objects.create_user(username="ib1", email="ib.one@example.test", password="x", role=User.Roles.IB)
        IBProfile.objects.create(user=self.ib, ib_code="IBTEST1")
        # 300 USD of approved commission in the IB wallet.
        Transaction.objects.create(
            tx_type=Transaction.TxType.IB_WITHDRAW,
            status=Transaction.Status.APPROVED,
            actor=self.ib,
            amount=Decimal("300.00"),
            currency="USD",
        )
        self.api = APIClient()
        self.api.force_authenticate(self.ib)

    def _post(self, amount="100", **extra):
        return self.api.post("/api/v1/ib/withdraw/", {"method": "manual", "amount": amount, **extra}, format="json")

    def _pending(self):
        return Transaction.objects.filter(actor=self.ib, tx_type=Transaction.TxType.PENDING_IB_WITHDRAW).count()

    def test_ib_withdrawal_needs_the_emailed_code(self):
        r = self._post()
        self.assertEqual(r.status_code, 200, r.content)
        self.assertTrue(r.json()["data"]["otp_required"])
        self.assertEqual(self._pending(), 0)
        wrong = "000000" if self.sent[0] != "000000" else "111111"
        self.assertEqual(self._post(otp_code=wrong).status_code, 400)
        self.assertEqual(self._post(amount="250", otp_code=self.sent[0]).status_code, 400)
        self.assertEqual(self._pending(), 0)
        r = self._post(otp_code=self.sent[0])
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(self._pending(), 1)
        self.assertEqual(self._post(otp_code=self.sent[0]).status_code, 400)
        self.assertEqual(self._pending(), 1)

    def test_without_the_setting_ib_withdrawal_goes_straight_through(self):
        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = False
        cs.save()
        self.assertEqual(self._post().status_code, 201)
        self.assertEqual(self.sent, [])

    def test_old_portal_ib_withdrawal_is_refused_while_otp_is_on(self):
        self.client.force_login(self.ib)
        self.client.post("/user/ib-program/withdraw-request/", {"method": "manual", "amount": "100", "account_details": "x"})
        self.assertEqual(self._pending(), 0)
        # The same request goes through on the old page once withdrawal OTP is off (so the refusal above is the OTP).
        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = False
        cs.save()
        self.client.post("/user/ib-program/withdraw-request/", {"method": "manual", "amount": "100", "account_details": "x"})
        self.assertEqual(self._pending(), 1)


@override_settings(CACHES=LOCMEM)
class WithdrawOtpAdminPageTests(TestCase):
    def setUp(self):
        self.admin = User.objects.create_user(username="adm", email="adm@example.test", password="x", role=User.Roles.ADMIN)
        self.client.force_login(self.admin)

    def test_page_turns_the_otp_on_and_off(self):
        r = self.client.get(reverse("admin-withdrawal-otp-settings"))
        self.assertEqual(r.status_code, 200)
        self.assertContains(r, "Turn ON")
        self.assertTrue(EmailTemplate.objects.filter(event_key="otp_verification").exists())
        self.client.post(reverse("admin-withdrawal-otp-settings"), {"action": "toggle", "enabled": "on"})
        self.assertTrue(ComplianceSettings.get_solo().otp_email_enabled)
        self.assertContains(self.client.get(reverse("admin-withdrawal-otp-settings")), "Turn OFF")
        self.client.post(reverse("admin-withdrawal-otp-settings"), {"action": "toggle", "enabled": "off"})
        self.assertFalse(ComplianceSettings.get_solo().otp_email_enabled)

    def test_saving_the_compliance_form_does_not_switch_the_otp_off(self):
        cs = ComplianceSettings.get_solo()
        cs.otp_email_enabled = True
        cs.save()
        r = self.client.get(reverse("admin-compliance-settings"))
        self.assertContains(r, "Withdrawal Security (Email OTP)")
        self.client.post(reverse("admin-compliance-settings"), {"action": "save_security"})
        self.assertTrue(ComplianceSettings.get_solo().otp_email_enabled)

    def test_test_email(self):
        with mock.patch.object(withdraw_otp, "_send", return_value=True) as send:
            self.client.post(reverse("admin-withdrawal-otp-settings"), {"action": "test"})
        send.assert_called_once()
        self.assertEqual(send.call_args[0][1], "123456")

    def test_listed_in_the_settings_hubs(self):
        self.assertContains(self.client.get(reverse("admin-treasury-hub")), reverse("admin-withdrawal-otp-settings"))
