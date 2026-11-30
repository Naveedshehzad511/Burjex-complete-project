from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ("admin_panel", "0096_mobile_app_access_policy"),
    ]

    operations = [
        migrations.CreateModel(
            name="AppUpdatePolicy",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("android_enabled", models.BooleanField(default=False)),
                ("android_min_build", models.PositiveBigIntegerField(default=0)),
                ("android_recommended_build", models.PositiveBigIntegerField(default=0)),
                (
                    "android_store_url",
                    models.URLField(
                        blank=True,
                        default="https://play.google.com/store/apps/details?id=com.burjexprime.mobile",
                        max_length=300,
                    ),
                ),
                ("ios_enabled", models.BooleanField(default=False)),
                ("ios_min_build", models.PositiveBigIntegerField(default=0)),
                ("ios_recommended_build", models.PositiveBigIntegerField(default=0)),
                ("ios_store_url", models.URLField(blank=True, default="", max_length=300)),
                ("ios_bundle_id", models.CharField(blank=True, default="com.burjexprime.mobile", max_length=120)),
                ("title", models.CharField(default="Update required", max_length=120)),
                (
                    "message",
                    models.TextField(
                        default="A new version of Burjex Prime is available. Please update the app to continue."
                    ),
                ),
                ("recommended_title", models.CharField(default="Update available", max_length=120)),
                (
                    "recommended_message",
                    models.TextField(default="A new version of Burjex Prime is available with the latest improvements."),
                ),
                ("updated_at", models.DateTimeField(auto_now=True)),
            ],
            options={"verbose_name": "App update policy"},
        ),
    ]
