"""Send the staff daily report now (e.g. once after a deploy, to check it arrives).

    python manage.py send_staff_daily_report          # skipped if today's report was already sent
    python manage.py send_staff_daily_report --force  # send again anyway

Read-only: it reads the CRM and B-Trader's deal history and sends email; nothing is changed.
"""

from django.core.management.base import BaseCommand

from admin_panel.staff_reports import recipients, send_daily_report


class Command(BaseCommand):
    help = "Send the staff daily report (top IBs and clients' P/L, last 24 hours) to CRM_STAFF_REPORT_EMAILS."

    def add_arguments(self, parser):
        parser.add_argument("--force", action="store_true", help="Send even if today's report was already sent.")

    def handle(self, *args, **opts):
        if not recipients():
            self.stdout.write(self.style.WARNING("CRM_STAFF_REPORT_EMAILS is empty: nothing to send."))
            return
        result = send_daily_report(force=opts["force"])
        self.stdout.write(str(result))
