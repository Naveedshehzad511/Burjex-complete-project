from datetime import timedelta
from decimal import Decimal
from unittest import mock

from django.core import mail
from django.test import TestCase, override_settings
from django.utils import timezone

from accounts.models import MT5Account, User
from transactions.models import Transaction


def _user(name, role=User.Roles.CLIENT):
    first, _, last = name.partition(" ")
    return User.objects.create_user(username=name.replace(" ", "_").lower(), email=f"{first.lower()}@example.com", role=role, password="pw12345678", first_name=first, last_name=last)


def _fake_smtp(test):
    """Send through Django's in-memory outbox instead of a real SMTP server."""
    from django.core.mail import get_connection

    cfg = {"from_email": "crm@example.com", "host": "smtp.test", "port": 587, "username": "", "password": "", "use_tls": True, "use_ssl": False}
    for target, value in (
        ("admin_panel.email_service._resolve_outbound_smtp", (cfg, "")),
        ("admin_panel.email_service.get_connection", None),
    ):
        p = mock.patch(target, return_value=value) if value is not None else mock.patch(target, side_effect=lambda **kw: get_connection("django.core.mail.backends.locmem.EmailBackend"))
        p.start()
        test.addCleanup(p.stop)


def _deal(t, profit, swap="0", commission="0"):
    return {"type": t, "profit": profit, "swap": swap, "commission": commission}


@override_settings(CRM_STAFF_REPORT_EMAILS="ops@example.com, boss@example.com", EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend")
class DailyReportTests(TestCase):
    def setUp(self):
        _fake_smtp(self)
        self.ali = _user("Ali Raza")
        self.sara = _user("Sara Khan")
        self.ib = _user("Imran Ib", User.Roles.IB)
        MT5Account.objects.create(user=self.ali, login_id="70001", server="BTrader")
        MT5Account.objects.create(user=self.ali, login_id="70002", server="BTrader")
        MT5Account.objects.create(user=self.sara, login_id="70003", server="BTrader")
        MT5Account.objects.create(user=self.sara, login_id="70009", server="BTrader", account_type=MT5Account.AccountType.DEMO)
        self.deals = {
            "70001": [_deal("CLOSE", "120.50", "-0.50"), _deal("CLOSE", "-20"), _deal("DEPOSIT", "5000"), _deal("OPEN", "0")],
            "70002": [_deal("PARTIAL_CLOSE", "30", "0", "-2")],
            "70003": [_deal("CLOSE", "-75.25")],
            "70009": [_deal("CLOSE", "99999")],  # demo: must never be counted
        }

    def fetch(self, login):
        if login == "70009":
            raise AssertionError("demo account must not be read")
        return self.deals[login]

    def test_client_pnl_real_only_close_deals(self):
        from admin_panel.staff_reports import build_daily_report

        r = build_daily_report(fetch=self.fetch)
        self.assertEqual(r.accounts_checked, 3)
        ali = r.clients[0]
        self.assertEqual(ali.name, "Ali Raza")
        self.assertEqual(sorted(ali.logins), ["70001", "70002"])
        self.assertEqual(ali.trades, 3)
        self.assertEqual(ali.profit, Decimal("148.00"))  # 120.50-0.50 + 30-2
        self.assertEqual(ali.loss, Decimal("-20"))
        self.assertEqual(ali.net, Decimal("128.00"))
        self.assertEqual(len(r.clients), 1)  # only clients in profit
        self.assertEqual([c.name for c in r.losers], ["Sara Khan"])
        self.assertEqual(r.total_profit, Decimal("148.00"))
        self.assertEqual(r.total_loss, Decimal("-95.25"))
        self.assertEqual(r.total_net, Decimal("52.75"))
        self.assertEqual(r.total_trades, 4)

    def test_failed_account_is_reported_not_fatal(self):
        from admin_panel.staff_reports import build_daily_report, render_daily_report

        def fetch(login):
            if login == "70003":
                raise RuntimeError("timeout")
            return self.fetch(login)

        r = build_daily_report(fetch=fetch)
        self.assertEqual(r.accounts_failed, ["70003"])
        self.assertIn("70003", render_daily_report(r)[1])

    def test_top_ibs_in_window(self):
        from admin_panel.staff_reports import top_ibs
        from ib.models import ProcessedBTraderDeal

        now = timezone.now()
        ProcessedBTraderDeal.objects.create(deal_id="d1", login_id="70001", symbol="XAUUSD", volume_lots=Decimal("1"), rebate_per_lot=Decimal("5"), rebate_amount=Decimal("5.00"), ib_user=self.ib)
        ProcessedBTraderDeal.objects.create(deal_id="d2", login_id="70001", symbol="XAUUSD", volume_lots=Decimal("0.5"), rebate_per_lot=Decimal("5"), rebate_amount=Decimal("2.50"), ib_user=self.ib)
        old = ProcessedBTraderDeal.objects.create(deal_id="d3", login_id="70001", symbol="XAUUSD", volume_lots=Decimal("9"), rebate_per_lot=Decimal("5"), rebate_amount=Decimal("45"), ib_user=self.ib)
        ProcessedBTraderDeal.objects.filter(pk=old.pk).update(created_at=now - timedelta(days=2))
        rows, total, count = top_ibs(now - timedelta(hours=24), now + timedelta(seconds=1))
        self.assertEqual(count, 1)
        self.assertEqual(total, Decimal("7.50"))
        self.assertEqual(rows[0].name, "Imran Ib")
        self.assertEqual(rows[0].trades, 2)
        self.assertEqual(rows[0].lots, Decimal("1.5"))

    def test_send_once_per_day(self):
        from admin_panel import staff_reports

        with mock.patch.object(staff_reports, "client_pnl", return_value=({}, 0, [])):
            first = staff_reports.send_daily_report()
            again = staff_reports.send_daily_report()
        self.assertEqual(first["sent"], 2)
        self.assertEqual(again["reason"], "already_sent")
        self.assertEqual(len(mail.outbox), 2)
        self.assertIn("daily report", mail.outbox[0].subject.lower())

    @override_settings(CRM_STAFF_REPORT_EMAILS="")
    def test_no_recipients_sends_nothing(self):
        from admin_panel.staff_reports import send_daily_report

        self.assertEqual(send_daily_report()["reason"], "no_recipients")
        self.assertEqual(len(mail.outbox), 0)


@override_settings(CRM_STAFF_REPORT_EMAILS="ops@example.com", EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend")
class RequestAlertTests(TestCase):
    def setUp(self):
        _fake_smtp(self)
        self.ali = _user("Ali Raza")

    def _tx(self, tx_type, status=Transaction.Status.PENDING, **kw):
        with self.captureOnCommitCallbacks(execute=True):
            with mock.patch("admin_panel.tasks.staff_request_alert_task.delay", side_effect=RuntimeError("no broker")):
                return Transaction.objects.create(tx_type=tx_type, status=status, actor=self.ali, amount=Decimal("250"), currency="USD", **kw)

    def test_new_withdrawal_and_pending_deposit_alert(self):
        self._tx(Transaction.TxType.CLIENT_WITHDRAW)
        self._tx(Transaction.TxType.PENDING_DEPOSIT)
        self.assertEqual(len(mail.outbox), 2)
        self.assertIn("withdrawal request - 250.00 USD - Ali Raza", mail.outbox[0].subject)
        self.assertIn("deposit request", mail.outbox[1].subject)
        self.assertEqual(mail.outbox[0].to, ["ops@example.com"])

    def test_no_alert_for_completed_or_commission_or_demo(self):
        self._tx(Transaction.TxType.CLIENT_DEPOSIT, status=Transaction.Status.COMPLETED)
        self._tx(Transaction.TxType.IB_WITHDRAW, status=Transaction.Status.COMPLETED)  # an IB commission credit
        self._tx(Transaction.TxType.INTERNAL_TRANSFER)
        self._tx(Transaction.TxType.CLIENT_WITHDRAW, is_demo_ledger=True)
        self.assertEqual(len(mail.outbox), 0)

    def test_status_change_does_not_alert_again(self):
        tx = self._tx(Transaction.TxType.CLIENT_WITHDRAW)
        with self.captureOnCommitCallbacks(execute=True):
            tx.status = Transaction.Status.APPROVED
            tx.save()
        self.assertEqual(len([m for m in mail.outbox if "request" in m.subject]), 1)


@override_settings(CRM_STAFF_REPORT_EMAILS="ops@example.com", EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend")
class KycAlertTests(TestCase):
    def setUp(self):
        _fake_smtp(self)
        self.ali = _user("Ali Raza")

    def _save(self, obj):
        with self.captureOnCommitCallbacks(execute=True):
            with mock.patch("admin_panel.tasks.staff_kyc_alert_task.delay", side_effect=RuntimeError("no broker")):
                obj.save()
        return obj

    def _kyc_mails(self):
        return [m for m in mail.outbox if "KYC" in m.subject]

    def test_new_identity_and_address_alert(self):
        from accounts.models import KYCAddress, KYCIdentity

        self._save(KYCIdentity(user=self.ali, document_type="Passport", front_file="kyc/identity/front/a.jpg"))
        self._save(KYCAddress(user=self.ali, document_type="Utility bill", document_file="kyc/address/b.pdf"))
        subjects = [m.subject for m in self._kyc_mails()]
        self.assertEqual(subjects, ["New KYC pending - Identity document - Ali Raza", "New KYC pending - Proof of address - Ali Raza"])

    def test_review_does_not_alert_resubmit_does(self):
        from accounts.models import KYCIdentity

        row = self._save(KYCIdentity(user=self.ali, front_file="kyc/identity/front/a.jpg"))
        row.status = KYCIdentity.Status.REJECTED
        self._save(row)  # admin rejects: no alert
        self.assertEqual(len(self._kyc_mails()), 1)
        row.status = KYCIdentity.Status.PENDING
        row.front_file = "kyc/identity/front/new.jpg"
        self._save(row)  # client sends new documents: alert
        self.assertEqual(len(self._kyc_mails()), 2)
        row.document_type = "National ID"
        self._save(row)  # another edit, same files, still pending: no alert
        self.assertEqual(len(self._kyc_mails()), 2)
