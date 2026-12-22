from unittest import mock

from django.core.cache import cache
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase, override_settings
from django.urls import reverse

from accounts.models import User
from admin_panel import bulk_email


def _user(email, role=User.Roles.CLIENT, **kw):
    u = User.objects.create_user(username=email, email=email, password="x-Pass-12345", role=role, **kw)
    User.objects.filter(pk=u.pk).update(is_active=kw.get("is_active", True))
    u.refresh_from_db()
    return u


@override_settings(CELERY_TASK_ALWAYS_EAGER=True)
class BulkEmailTests(TestCase):
    def setUp(self):
        cache.clear()
        bulk_email.PAUSE_SECONDS = 0
        self.admin = User.objects.create_superuser(username="boss", email="boss@example.test", password="x-Pass-12345")
        self.admin.role = User.Roles.ADMIN
        self.admin.save()
        self.client.force_login(self.admin)
        self.verified = _user("v@example.test", kyc_status=User.KYCStatus.APPROVED)
        self.plain = _user("p@example.test")
        self.ib = _user("ib@example.test", role=User.Roles.IB)
        self.blocked = _user("b@example.test", kyc_status=User.KYCStatus.APPROVED)
        User.objects.filter(pk=self.blocked.pk).update(account_status=User.AccountStatus.BLOCKED)
        self.inactive = _user("i@example.test", is_active=False)

    def emails(self, audience, one=""):
        return set(bulk_email.recipients_qs(audience, one).values_list("email", flat=True))

    def test_audiences(self):
        self.assertEqual(self.emails("all_clients"), {"v@example.test", "p@example.test"})
        self.assertEqual(self.emails("verified"), {"v@example.test"})
        self.assertEqual(self.emails("ib"), {"ib@example.test"})
        self.assertEqual(self.emails("all_users"), {"v@example.test", "p@example.test", "ib@example.test"})
        self.assertEqual(self.emails("one", "IB@example.test"), {"ib@example.test"})
        self.assertEqual(self.emails("one", "b@example.test"), set())  # disabled: never
        self.assertEqual(self.emails("bogus"), set())

    def test_page_renders_with_sidebar_link(self):
        r = self.client.get(reverse("admin-bulk-email"))
        self.assertEqual(r.status_code, 200)
        self.assertContains(r, "Send Email to Clients")
        self.assertContains(r, reverse("admin-bulk-email"))

    def test_send_needs_confirmation(self):
        with mock.patch("admin_panel.email_service.send_dynamic_email") as sdm:
            r = self.client.post(reverse("admin-bulk-email"), {
                "action": "send", "audience": "all_clients", "subject": "Hi", "body": "<p>x</p>",
            })
        self.assertEqual(r.status_code, 200, r.get("Location"))
        self.assertContains(r, "Tick the confirmation box")
        sdm.assert_not_called()

    def test_send_to_verified_personalises_and_wraps(self):
        with mock.patch("admin_panel.email_service.send_dynamic_email", return_value=(True, "ok")) as sdm:
            r = self.client.post(reverse("admin-bulk-email"), {
                "action": "send", "audience": "verified", "confirm": "yes",
                "subject": "Hello {{first_name}}", "body": "<p>Dear {{name}}, news.</p>",
            })
        self.assertEqual(r.status_code, 302)
        self.assertEqual(sdm.call_count, 1)
        to, subject, html_body = sdm.call_args[0][:3]
        self.assertEqual(to, "v@example.test")
        self.assertNotIn("{{", subject)
        self.assertIn("news.", html_body)
        self.assertIn("<html", html_body.lower())  # branded layout around the text
        self.assertTrue(sdm.call_args.kwargs["event_key"].startswith("bulk:"))
        job = bulk_email.recent_jobs()[0]
        self.assertEqual((job["total"], job["sent"], job["failed"], job["done"]), (1, 1, 0, True))

    def test_full_html_document_is_sent_as_is(self):
        doc = "<!DOCTYPE html><html><body><h1>Promo</h1></body></html>"
        with mock.patch("admin_panel.email_service.send_dynamic_email", return_value=(True, "ok")) as sdm:
            self.client.post(reverse("admin-bulk-email"), {
                "action": "send", "audience": "ib", "confirm": "yes", "subject": "Promo", "body": doc,
            })
        self.assertEqual(sdm.call_args[0][2], doc)

    def test_test_email_goes_only_to_the_admin(self):
        with mock.patch("admin_panel.email_service.send_dynamic_email", return_value=(True, "ok")) as sdm:
            r = self.client.post(reverse("admin-bulk-email"), {
                "action": "test", "audience": "all_users", "subject": "Hi", "body": "<p>x</p>",
            })
        self.assertEqual(r.status_code, 200)
        self.assertEqual(sdm.call_count, 1)
        self.assertEqual(sdm.call_args[0][0], "boss@example.test")
        self.assertTrue(sdm.call_args[0][1].startswith("[TEST]"))

    def test_user_disabled_after_queueing_is_skipped(self):
        job = bulk_email.create_job(subject="s", body="<p>b</p>", audience="all_clients",
                                    user_ids=[self.plain.pk], created_by=self.admin)
        User.objects.filter(pk=self.plain.pk).update(account_status=User.AccountStatus.BLOCKED, is_active=False)
        with mock.patch("admin_panel.email_service.send_dynamic_email") as sdm:
            bulk_email.run_chunk(job["id"], [self.plain.pk])
        sdm.assert_not_called()
        self.assertEqual(bulk_email.recent_jobs()[0]["failed"], 1)

    def test_clients_cannot_open_the_page(self):
        self.client.force_login(self.plain)
        r = self.client.get(reverse("admin-bulk-email"))
        self.assertNotEqual(r.status_code, 200)

    def test_image_upload_accepts_images_only(self):
        import io
        import tempfile

        from PIL import Image

        buf = io.BytesIO()
        Image.new("RGB", (4, 4), "red").save(buf, "PNG")
        with tempfile.TemporaryDirectory() as tmp, override_settings(MEDIA_ROOT=tmp):
            r = self.client.post(reverse("admin-bulk-email-image"), {"file": SimpleUploadedFile("a.png", buf.getvalue())})
            self.assertEqual(r.status_code, 200)
            self.assertRegex(r.json()["location"], r"^https?://.+/media/email_images/[0-9a-f]+\.png$")
            r = self.client.post(reverse("admin-bulk-email-image"), {"file": SimpleUploadedFile("a.png", b"<script>")})
            self.assertEqual(r.status_code, 400)
