"""Deposit / withdrawal decided -> client notification; admin "Send App Notification" page."""

from decimal import Decimal
from unittest import mock

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.urls import reverse

from accounts.models import ClientNotification, MT5Account, PushDevice
from accounts.push import PUSH_TYPES
from accounts.transaction_notify import notification_for
from transactions.models import Transaction

User = get_user_model()
T = Transaction.TxType
S = Transaction.Status


class DecisionNotificationTests(TestCase):
    def setUp(self):
        self.user = User.objects.create_user(username="c1", email="c1@example.com", password="x")
        p = mock.patch("accounts.push.send_notification_push.delay")
        self.push = p.start()
        self.addCleanup(p.stop)
        q = mock.patch("accounts.transaction_notify.notify_decision.apply_async")
        self.later = q.start()
        self.addCleanup(q.stop)

    def _tx(self, tx_type, amount="100.00", status=S.PENDING):
        return Transaction.objects.create(tx_type=tx_type, status=status, actor=self.user, amount=Decimal(amount))

    def _decide(self, tx, status, reason=""):
        tx = Transaction.objects.get(pk=tx.pk)
        tx.status = status
        tx.reject_reason = reason
        with self.captureOnCommitCallbacks(execute=True):
            tx.save(update_fields=["status", "reject_reason"])
        return tx

    def _run_queued(self):
        for call in self.later.call_args_list:
            from accounts.transaction_notify import notify_decision

            with self.captureOnCommitCallbacks(execute=True):
                notify_decision(*call.kwargs["args"])

    def test_deposit_rejected_notifies_at_once_with_reason_and_push(self):
        tx = self._tx(T.CLIENT_DEPOSIT)
        self._decide(tx, S.REJECTED, "Receipt unreadable")
        n = ClientNotification.objects.get(user=self.user)
        self.assertEqual((n.notification_type, n.title), ("deposit", "Deposit Rejected"))
        self.assertIn("100.00 USD", n.message)
        self.assertIn("Reason: Receipt unreadable", n.message)
        self.push.assert_called_once_with(n.pk)
        self.later.assert_not_called()

    def test_withdrawal_rejected_notifies(self):
        tx = self._tx(T.WALLET_WITHDRAW, "25.50")
        self._decide(tx, S.REJECTED)
        n = ClientNotification.objects.get(user=self.user)
        self.assertEqual((n.notification_type, n.title), ("withdrawal", "Withdrawal Rejected"))
        self.assertNotIn("Reason", n.message)

    def test_approval_is_checked_later_and_not_doubled_when_the_screen_wrote_one(self):
        tx = self._tx(T.CLIENT_DEPOSIT)
        self._decide(tx, S.APPROVED)
        self.assertEqual(self.later.call_count, 1)
        self.assertEqual(self.later.call_args.kwargs["countdown"], 20)
        # what the approval screen writes itself right after saving
        ClientNotification.objects.create(
            user=self.user, title="Deposit Approved", message="Your deposit of 100.00 USD to account #5 has been approved.",
            notification_type="deposit",
        )
        self._run_queued()
        self.assertEqual(ClientNotification.objects.filter(user=self.user).count(), 1)

    def test_approval_from_a_path_without_its_own_note_is_notified(self):
        tx = self._tx(T.CLIENT_WITHDRAW, "40.00")
        self._decide(tx, S.APPROVED)
        self._run_queued()
        n = ClientNotification.objects.get(user=self.user)
        self.assertEqual((n.notification_type, n.title), ("withdrawal", "Withdrawal Approved"))
        self.assertIn("40.00 USD", n.message)

    def test_a_note_for_another_amount_does_not_hide_this_one(self):
        ClientNotification.objects.create(
            user=self.user, title="Deposit Approved", message="Your deposit of 999.00 USD has been approved.",
            notification_type="deposit",
        )
        self._decide(self._tx(T.CLIENT_DEPOSIT), S.APPROVED)
        self._run_queued()
        self.assertEqual(ClientNotification.objects.filter(user=self.user).count(), 2)

    def test_no_note_without_a_decision(self):
        tx = self._tx(T.CLIENT_DEPOSIT)
        tx = Transaction.objects.get(pk=tx.pk)
        with self.captureOnCommitCallbacks(execute=True):
            tx.reference = "x"
            tx.save(update_fields=["reference"])  # status unchanged
            self._tx(T.CLIENT_DEPOSIT, status=S.COMPLETED)  # created already done
            done = self._tx(T.CLIENT_DEPOSIT)
        self._decide(done, S.APPROVED)
        self.later.reset_mock()
        self._decide(done, S.COMPLETED)  # APPROVED -> COMPLETED is not a new decision
        self._decide(self._tx(T.INTERNAL_TRANSFER), S.REJECTED)  # not a deposit / withdrawal
        self.assertFalse(ClientNotification.objects.exists())
        self.later.assert_not_called()

    def test_deferred_load_costs_no_query(self):
        tx = self._tx(T.CLIENT_DEPOSIT)
        with self.assertNumQueries(1):
            list(Transaction.objects.filter(pk=tx.pk).only("id"))

    def test_notification_for_text(self):
        tx = Transaction(tx_type=T.IB_WITHDRAW, status=S.APPROVED, amount=Decimal("5"), currency="USDT")
        self.assertEqual(notification_for(tx), ("withdrawal", "Withdrawal Approved", "Your withdrawal of 5.00 USDT has been approved."))
        tx.status = S.PENDING
        self.assertIsNone(notification_for(tx))


class AdminNotificationPushTypesTests(TestCase):
    def test_admin_kinds_push(self):
        for kind in ("announcement", "offer", "bonus", "deposit", "withdrawal", "price_alert"):
            self.assertIn(kind, PUSH_TYPES)


class SendNotificationPageTests(TestCase):
    def setUp(self):
        self.admin = User.objects.create_user(username="adm", email="adm@example.com", password="x", role=User.Roles.ADMIN)
        self.a = User.objects.create_user(username="a", email="a@example.com", password="x", email_verified=True)
        self.b = User.objects.create_user(username="b", email="b@example.com", password="x", email_verified=True)
        User.objects.create_user(
            username="gone", email="gone@example.com", password="x", email_verified=True,
            account_status=User.AccountStatus.BLOCKED,
        )
        MT5Account.objects.create(user=self.b, login_id="500777", server="BTrader")
        PushDevice.objects.create(user=self.a, token="tok-a", platform="android", is_active=True)
        self.client.force_login(self.admin)
        p = mock.patch("accounts.push.send_notification_push.delay")
        self.push = p.start()
        self.addCleanup(p.stop)
        self.url = reverse("admin-send-client-notification")

    def _post(self, **data):
        base = {"kind": "announcement", "audience": "all", "title": "Hello", "message": "Weekend markets closed"}
        base.update(data)
        with self.captureOnCommitCallbacks(execute=True):
            return self.client.post(self.url, base)

    def test_page_opens(self):
        r = self.client.get(self.url)
        self.assertEqual(r.status_code, 200)
        self.assertContains(r, "Send Notification")

    def test_all_active_clients_get_one_each_and_app_users_a_push(self):
        r = self._post()
        self.assertEqual(r.status_code, 302)
        got = set(ClientNotification.objects.values_list("user__username", flat=True))
        self.assertEqual(got, {"a", "b"})
        na = ClientNotification.objects.get(user=self.a)
        self.push.assert_called_once_with(na.pk)

    def test_only_app_users(self):
        self._post(audience="app", kind="offer")
        self.assertEqual(list(ClientNotification.objects.values_list("user__username", "notification_type")), [("a", "offer")])

    def test_one_client_by_account_number(self):
        self._post(audience="one", client="500777", kind="bonus")
        n = ClientNotification.objects.get()
        self.assertEqual((n.user, n.notification_type), (self.b, "bonus"))

    def test_unknown_client_and_bad_input_send_nothing(self):
        r = self._post(audience="one", client="nobody@example.com")
        self.assertEqual(r.status_code, 200)
        self._post(title="")
        self._post(kind="deposit")  # automatic kinds cannot be sent by hand
        self.assertFalse(ClientNotification.objects.exists())

    def test_non_admin_is_refused(self):
        self.client.force_login(self.a)
        self._post()
        self.assertFalse(ClientNotification.objects.exists())
