"""BTrader "price.alert" webhook event -> one client notification (which carries the push)."""

import hashlib
import hmac
import json
import time
from unittest import mock

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings

from accounts.models import ClientNotification, MT5Account
from accounts.push import PUSH_TYPES
from btrader_integration.price_alerts import alert_text

SECRET = "test-secret"


def _post(client, payload):
    raw = json.dumps(payload)
    ts = str(int(time.time() * 1000))
    sig = hmac.new(SECRET.encode(), f"{ts}.".encode() + raw.encode(), hashlib.sha256).hexdigest()
    return client.post(
        "/api/btrader/webhook/", data=raw, content_type="application/json",
        HTTP_X_BT_TIMESTAMP=ts, HTTP_X_BT_SIGNATURE=sig,
    )


def _event(alert_id="al-1", login="500145"):
    return {
        "id": f"evt-{alert_id}",
        "type": "price.alert",
        "data": {
            "alertId": alert_id, "login": login, "symbol": "EURUSD", "field": "BID", "op": "ABOVE",
            "price": 1.09, "hitPrice": 1.09012, "note": "take profit zone",
        },
    }


@override_settings(CACHES={"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache", "LOCATION": "pa-test"}})
class PriceAlertWebhookTests(TestCase):
    def setUp(self):
        cache.clear()
        self.user = get_user_model().objects.create_user(username="pa_client", email="pa@example.com", password="x")
        MT5Account.objects.create(user=self.user, login_id="500145", server="BTrader")
        p = mock.patch("btrader_integration.webhook.get_webhook_secret", return_value=SECRET)
        p.start()
        self.addCleanup(p.stop)
        q = mock.patch("accounts.push.send_notification_push.delay")
        self.push = q.start()
        self.addCleanup(q.stop)

    def test_an_alert_creates_one_notification_with_a_push(self):
        with self.captureOnCommitCallbacks(execute=True):
            r = _post(self.client, _event())
        self.assertEqual(r.status_code, 204)
        n = ClientNotification.objects.get(user=self.user)
        self.assertEqual(n.notification_type, "price_alert")
        self.assertEqual(n.title, "Price alert: EURUSD")
        self.assertIn("EURUSD Bid is above 1.09 (now 1.09012).", n.message)
        self.assertIn("take profit zone", n.message)
        self.push.assert_called_once_with(n.pk)
        self.assertIn(ClientNotification.NotificationType.PRICE_ALERT, PUSH_TYPES)

    def test_a_repeated_delivery_adds_nothing(self):
        _post(self.client, _event())
        _post(self.client, _event())
        self.assertEqual(ClientNotification.objects.filter(user=self.user).count(), 1)

    def test_an_unknown_login_is_acknowledged_without_a_notification(self):
        r = _post(self.client, _event(alert_id="al-2", login="999999"))
        self.assertEqual(r.status_code, 204)
        self.assertFalse(ClientNotification.objects.exists())

    def test_the_text_for_an_ask_below_alert(self):
        title, msg = alert_text({"symbol": "XAUUSD", "field": "ASK", "op": "BELOW", "price": "2400.50", "hitPrice": 2400.1})
        self.assertEqual(title, "Price alert: XAUUSD")
        self.assertEqual(msg, "XAUUSD Ask is below 2400.5 (now 2400.1).")
