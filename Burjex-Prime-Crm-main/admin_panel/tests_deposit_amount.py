"""Pending deposit approval: the admin can correct the amount the client typed."""

from decimal import Decimal
from unittest import mock

from django.test import TestCase
from django.urls import reverse

from accounts.models import User
from transactions.models import BalanceLedger, Transaction


@mock.patch("admin_panel.views.send_event_email", lambda *a, **k: None)
class DepositApproveAmountTests(TestCase):
    def setUp(self):
        self.admin = User.objects.create_user(username="admin1", email="admin@example.test", password="x", role=User.Roles.ADMIN)
        self.client_user = User.objects.create_user(username="client1", email="client@example.test", password="x", role=User.Roles.CLIENT)
        self.client_user.wallet_balance = Decimal("5.00")
        self.client_user.save(update_fields=["wallet_balance"])
        self.tx = Transaction.objects.create(
            tx_type=Transaction.TxType.WALLET_DEPOSIT,
            status=Transaction.Status.PENDING,
            actor=self.client_user,
            amount=Decimal("1000.00"),
            currency="USD",
            notes="Target Account: Wallet",
        )
        self.client.force_login(self.admin)

    def _approve(self, **extra):
        data = {"tx_id": str(self.tx.id), "action": "approve", **extra}
        return self.client.post(reverse("admin-pending-deposit"), data)

    def test_corrected_amount_is_credited_and_recorded(self):
        self._approve(approved_amount="100.00")
        self.tx.refresh_from_db()
        self.client_user.refresh_from_db()
        self.assertEqual(self.tx.status, Transaction.Status.APPROVED)
        self.assertEqual(self.tx.amount, Decimal("100.00"))
        self.assertIn("Amount corrected by admin@example.test: 1000.00 -> 100.00", self.tx.notes)
        self.assertIn("Target Account: Wallet", self.tx.notes)
        self.assertEqual(self.client_user.wallet_balance, Decimal("105.00"))
        led = BalanceLedger.objects.get(reference=str(self.tx.id))
        self.assertEqual(led.amount, Decimal("100.00"))

    def test_same_amount_changes_nothing(self):
        self._approve(approved_amount="1000")
        self.tx.refresh_from_db()
        self.client_user.refresh_from_db()
        self.assertEqual(self.tx.amount, Decimal("1000.00"))
        self.assertNotIn("corrected", self.tx.notes)
        self.assertEqual(self.client_user.wallet_balance, Decimal("1005.00"))

    def test_no_amount_field_keeps_old_behaviour(self):
        self._approve()
        self.client_user.refresh_from_db()
        self.assertEqual(self.client_user.wallet_balance, Decimal("1005.00"))

    def test_invalid_amounts_are_refused_and_nothing_changes(self):
        for bad in ["0", "-5", "abc", "10.555", "NaN", "Infinity"]:
            self._approve(approved_amount=bad)
            self.tx.refresh_from_db()
            self.client_user.refresh_from_db()
            self.assertEqual(self.tx.status, Transaction.Status.PENDING, bad)
            self.assertEqual(self.tx.amount, Decimal("1000.00"), bad)
            self.assertEqual(self.client_user.wallet_balance, Decimal("5.00"), bad)
        # The lock is released after a refusal, so a valid approve still works.
        self._approve(approved_amount="250.50")
        self.client_user.refresh_from_db()
        self.assertEqual(self.client_user.wallet_balance, Decimal("255.50"))
