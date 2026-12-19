from django.db import migrations, models


class Migration(migrations.Migration):
    """Choices only (no database change): adds the "price_alert" notification type for BTrader price alerts."""

    dependencies = [
        ("accounts", "0042_clientnotification_support_type"),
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
                    ("price_alert", "Price alert"),
                ],
                default="announcement",
                max_length=20,
            ),
        ),
    ]
