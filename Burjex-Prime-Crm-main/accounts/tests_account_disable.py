from unittest import mock

from django.core.cache import cache
from django.test import TestCase, override_settings
from django.urls import reverse
from rest_framework.authtoken.models import Token

from accounts import client_otp
from accounts.account_disable import DISABLED_MESSAGE, is_disabled
from accounts.models import User

LOCMEM = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache", "LOCATION": "disable-tests"}}


@override_settings(CACHES=LOCMEM)
class DisableClientTests(TestCase):
    def setUp(self):
        cache.clear()
        self.admin = User.objects.create_user(username="adm", email="adm@example.test", password="x", role=User.Roles.ADMIN)
        self.client_user = User.objects.create_user(
            username="cl", email="client@example.test", password="Secret123!", role=User.Roles.CLIENT
        )
        self.client_user.email_verified = True
        self.client_user.save()
        self.assertTrue(self.client_user.is_active)
        self.sync_patcher = mock.patch("accounts.client_otp.sync_btrader_login", return_value=True)
        self.sync = self.sync_patcher.start()
        self.addCleanup(mock.patch.stopall)
        conf = mock.patch("btrader_integration.services.is_btrader_configured", return_value=True)
        conf.start()
        self.addCleanup(conf.stop)

    def _quick(self, action, **extra):
        self.client.force_login(self.admin)
        r = self.client.post(reverse("admin-user-quick-action", args=[self.client_user.pk]), {"action": action, **extra})
        self.client.logout()
        self.client_user.refresh_from_db()
        return r

    def test_disable_signs_out_and_switches_off_the_trading_login(self):
        token = Token.objects.create(user=self.client_user)
        self._quick("disable_user")
        self.assertEqual(self.client_user.account_status, User.AccountStatus.BLOCKED)
        self.assertFalse(self.client_user.is_active)
        self.assertTrue(is_disabled(self.client_user))
        self.assertFalse(Token.objects.filter(user=self.client_user).exists())
        self.sync.assert_called_with(self.client_user, is_active=False)
        r = self.client.get("/api/v1/me/", HTTP_AUTHORIZATION=f"Token {token.key}")
        self.assertEqual(r.status_code, 401)

    def test_disabled_client_gets_the_message_on_sign_in(self):
        self._quick("disable_user")
        r = self.client.post("/api/v1/auth/login/", {"username": "client@example.test", "password": "Secret123!"})
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()["message"], DISABLED_MESSAGE)
        self.assertTrue(r.json()["data"]["account_disabled"])
        # A wrong password must not reveal that the account exists and is disabled.
        r = self.client.post("/api/v1/auth/login/", {"username": "client@example.test", "password": "wrong"})
        self.assertNotIn(DISABLED_MESSAGE, r.content.decode())

    def test_disabled_client_cannot_reset_the_password(self):
        self._quick("disable_user")
        with mock.patch.object(client_otp, "send_otp_email", return_value=(True, "ok")) as send:
            r = self.client.post("/api/v1/auth/forgot-password/", {"email": "client@example.test"})
        self.assertEqual(r.status_code, 400)
        self.assertIn(DISABLED_MESSAGE, r.content.decode())
        send.assert_not_called()
        r = self.client.post(
            "/api/v1/auth/reset-password-otp/",
            {"email": "client@example.test", "otp": "123456", "new_password": "NewSecret123!", "confirm_password": "NewSecret123!"},
        )
        self.assertEqual(r.status_code, 400)
        self.assertIn(DISABLED_MESSAGE, r.content.decode())
        self.client_user.refresh_from_db()
        self.assertTrue(self.client_user.check_password("Secret123!"))

    def test_trading_login_is_never_switched_back_on_for_a_disabled_client(self):
        self._quick("disable_user")
        self.sync_patcher.stop()
        fake = mock.MagicMock()
        with mock.patch("btrader_integration.services._client_from_settings", return_value=fake):
            self.assertTrue(client_otp.sync_btrader_login(self.client_user, password="NewSecret123!", is_active=True))
        self.assertIs(fake.set_user_credentials.call_args[0][0]["isActive"], False)

    def test_enable_gives_access_back(self):
        self._quick("disable_user")
        self._quick("enable_user")
        self.assertEqual(self.client_user.account_status, User.AccountStatus.APPROVED)
        self.assertTrue(self.client_user.is_active)
        self.sync.assert_called_with(self.client_user, is_active=True)
        r = self.client.post("/api/v1/auth/login/", {"username": "client@example.test", "password": "Secret123!"})
        self.assertEqual(r.status_code, 200, r.content)

    def test_disable_login_checkbox_in_user_settings(self):
        self._quick("user_settings_save", disable_login="on")
        self.assertTrue(is_disabled(self.client_user))
        self.assertFalse(self.client_user.is_active)
        self._quick("user_settings_save")
        self.assertFalse(is_disabled(self.client_user))
        self.assertTrue(self.client_user.is_active)

    def test_google_or_apple_sign_in_is_refused(self):
        from api.services import social_auth

        self._quick("disable_user")
        with self.assertRaisesMessage(ValueError, DISABLED_MESSAGE):
            social_auth.get_or_create_social_user({"provider": "google", "sub": "g-1", "email": "client@example.test"})

    def test_profile_page_shows_the_banner(self):
        self._quick("disable_user")
        self.client.force_login(self.admin)
        r = self.client.get(reverse("admin-user-view", args=[self.client_user.pk]))
        self.assertContains(r, "user-disabled-banner")

    def test_block_toggle_in_the_user_list(self):
        Token.objects.create(user=self.client_user)
        self.client.force_login(self.admin)
        self.client.post(reverse("admin-user-block-toggle", args=[self.client_user.pk]))
        self.client_user.refresh_from_db()
        self.assertTrue(is_disabled(self.client_user))
        self.assertFalse(Token.objects.filter(user=self.client_user).exists())
        self.client.post(reverse("admin-user-block-toggle", args=[self.client_user.pk]))
        self.client_user.refresh_from_db()
        self.assertFalse(is_disabled(self.client_user))
        self.assertTrue(self.client_user.is_active)
