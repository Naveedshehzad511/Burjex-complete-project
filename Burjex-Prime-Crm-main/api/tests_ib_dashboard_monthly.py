from datetime import timedelta
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from ib.models import IBRequest
from transactions.models import Transaction


class IBDashboardMonthlyTeamTotalsTest(TestCase):
    """The IB dashboard shows the team's deposits and withdrawals for the current month (starting again
    from zero on the 1st) next to the lifetime totals, which never reset."""

    def setUp(self):
        User = get_user_model()
        self.ib = User.objects.create_user(username="ib1", email="ib1@example.com", password="Correct-Horse-1")
        self.client_user = User.objects.create_user(
            username="cl1", email="cl1@example.com", password="Correct-Horse-1"
        )
        self.outsider = User.objects.create_user(
            username="cl2", email="cl2@example.com", password="Correct-Horse-1"
        )
        IBRequest.objects.create(ib_user=self.ib, client_user=self.client_user, status=IBRequest.Status.APPROVED)
        self.api = APIClient()
        self.api.force_authenticate(user=self.ib)
        now = timezone.now()
        month_start = timezone.localtime(now).replace(day=1, hour=12, minute=0, second=0, microsecond=0)
        self.this_month = now
        self.last_month = month_start - timedelta(days=5)

    def _tx(self, actor, tx_type, amount, when, status=Transaction.Status.APPROVED, demo=False):
        return Transaction.objects.create(
            actor=actor, tx_type=tx_type, amount=Decimal(amount), status=status, created_at=when, is_demo_ledger=demo
        )

    def _data(self):
        r = self.api.get("/api/v1/ib/dashboard/")
        self.assertEqual(r.status_code, 200, r.content)
        body = r.json()
        return body.get("data", body)

    def test_month_figures_reset_and_lifetime_keeps_everything(self):
        T = Transaction.TxType
        self._tx(self.client_user, T.CLIENT_DEPOSIT, "100", self.this_month)
        self._tx(self.client_user, T.WALLET_DEPOSIT, "50", self.this_month)
        self._tx(self.client_user, T.CLIENT_WITHDRAW, "30", self.this_month)
        self._tx(self.client_user, T.CLIENT_DEPOSIT, "1000", self.last_month)
        self._tx(self.client_user, T.WALLET_WITHDRAW, "400", self.last_month)
        # Never counted: pending, demo ledger, and someone outside the team.
        self._tx(self.client_user, T.CLIENT_DEPOSIT, "7", self.this_month, status=Transaction.Status.PENDING)
        self._tx(self.client_user, T.CLIENT_DEPOSIT, "9", self.this_month, demo=True)
        self._tx(self.outsider, T.CLIENT_DEPOSIT, "500", self.this_month)

        d = self._data()
        self.assertEqual(Decimal(str(d["team_deposits_month"])), Decimal("150"))
        self.assertEqual(Decimal(str(d["team_withdrawals_month"])), Decimal("30"))
        self.assertEqual(Decimal(str(d["team_net_month"])), Decimal("120"))
        self.assertEqual(Decimal(str(d["team_deposits"])), Decimal("1150"))
        self.assertEqual(Decimal(str(d["team_withdrawals"])), Decimal("430"))
        self.assertEqual(Decimal(str(d["team_net"])), Decimal("720"))
        self.assertEqual(d["month_start"], timezone.localtime(timezone.now()).date().replace(day=1).isoformat())

    def test_empty_team_reports_zero_for_the_month(self):
        d = self._data()
        self.assertEqual(Decimal(str(d["team_deposits_month"])), Decimal("0"))
        self.assertEqual(Decimal(str(d["team_withdrawals_month"])), Decimal("0"))
        self.assertEqual(Decimal(str(d["team_net_month"])), Decimal("0"))
