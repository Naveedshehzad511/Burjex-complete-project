from django.apps import AppConfig


class AccountsConfig(AppConfig):
    name = 'accounts'

    def ready(self):
        from accounts import push  # noqa: F401  (registers the client-notification push signal)
        from accounts import transaction_notify  # noqa: F401  (deposit / withdrawal approved or rejected -> note)
