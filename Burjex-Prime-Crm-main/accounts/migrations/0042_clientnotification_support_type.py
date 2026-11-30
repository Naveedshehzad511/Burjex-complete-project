from django.db import migrations, models


class Migration(migrations.Migration):
    """Choices only (no database change): adds the "support" notification type for ticket / chat replies."""

    dependencies = [
        ("accounts", "0041_mt5account_reserved_withdraw"),
    ]

    operations = [
        migrations.AlterField(
            model_name="clientnotification",
            name="notification_type",
            field=models.CharField(
                choices=[
                    ("bonus", "Bonus"),
                    ("offer", "Offer"),
                    ("announcement", "Announcement"),
                    ("deposit", "Deposit"),
                    ("withdrawal", "Withdrawal"),
                    ("support", "Support"),
                ],
                default="announcement",
                max_length=20,
            ),
        ),
    ]
