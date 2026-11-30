from django.apps import AppConfig


class CashbackConfig(AppConfig):
    default_auto_field = "django.db.models.BigAutoField"
    name = "cashback"
    verbose_name = "Cashback"

    def ready(self):
        from cashback import signals  # noqa: F401
