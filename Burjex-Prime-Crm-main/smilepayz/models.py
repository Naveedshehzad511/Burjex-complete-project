"""SmilePayz India (INR, UPI) deposits: settings, one row per deposit order, and every callback received."""

from __future__ import annotations

from decimal import Decimal

from django.conf import settings
from django.db import models
from django.utils import timezone


class SmilePayzSettings(models.Model):
    """Settings an administrator may change, and the SmilePayz credentials entered on the admin page.

    The merchant secret and our private key are stored encrypted and are never shown again once saved.
    A value set in the server environment (``SMILEPAYZ_*``) takes precedence over the one saved here."""

    class Environment(models.TextChoices):
        SANDBOX = "SANDBOX", "Sandbox (testing)"
        PRODUCTION = "PRODUCTION", "Production (real money)"

    enabled = models.BooleanField(default=False)
    environment = models.CharField(max_length=12, choices=Environment.choices, default=Environment.SANDBOX)

    sandbox_merchant_id = models.CharField(max_length=64, blank=True, default="")
    sandbox_merchant_secret_enc = models.TextField(blank=True, default="")
    sandbox_private_key_enc = models.TextField(blank=True, default="")
    sandbox_platform_public_key = models.TextField(blank=True, default="")
    production_merchant_id = models.CharField(max_length=64, blank=True, default="")
    production_merchant_secret_enc = models.TextField(blank=True, default="")
    production_private_key_enc = models.TextField(blank=True, default="")
    production_platform_public_key = models.TextField(blank=True, default="")
    display_name = models.CharField(max_length=80, default="India UPI")
    # How many rupees make one US dollar. A deposit locks the rate in force when it is created.
    inr_per_usd = models.DecimalField(max_digits=12, decimal_places=4, default=Decimal("0"))
    min_amount_inr = models.DecimalField(max_digits=14, decimal_places=2, default=Decimal("500"))
    max_amount_inr = models.DecimalField(max_digits=14, decimal_places=2, default=Decimal("0"))  # 0 = no maximum
    payment_method = models.CharField(max_length=40, default="CASHIER_IN")
    expiry_minutes = models.PositiveIntegerField(default=30)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        verbose_name = "SmilePayz settings"

    @classmethod
    def get_solo(cls) -> "SmilePayzSettings":
        obj, _ = cls.objects.get_or_create(pk=1)
        return obj


class SmilePayzDeposit(models.Model):
    class Status(models.TextChoices):
        CREATED = "CREATED", "Created"  # saved, request to SmilePayz not answered yet
        PENDING = "PENDING", "Pending payment"  # SmilePayz gave a payment page
        SUCCESS = "SUCCESS", "Successful"  # callback verified and amount credited
        FAILED = "FAILED", "Failed"
        EXPIRED = "EXPIRED", "Expired"
        ERROR = "ERROR", "Error"  # SmilePayz refused the order / could not be reached

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="smilepayz_deposits")
    environment = models.CharField(max_length=12)  # SANDBOX / PRODUCTION, from the server environment
    order_no = models.CharField(max_length=32, unique=True)
    trade_no = models.CharField(max_length=64, blank=True, default="", db_index=True)
    utr = models.CharField(max_length=64, blank=True, default="", db_index=True)
    status = models.CharField(max_length=10, choices=Status.choices, default=Status.CREATED, db_index=True)
    currency = models.CharField(max_length=3, default="INR")
    requested_amount_inr = models.DecimalField(max_digits=14, decimal_places=2)
    # What SmilePayz says was paid (callback money.amount) and what that came to in dollars.
    credited_amount_inr = models.DecimalField(max_digits=14, decimal_places=2, null=True, blank=True)
    credited_amount_usd = models.DecimalField(max_digits=14, decimal_places=2, null=True, blank=True)
    inr_per_usd = models.DecimalField(max_digits=12, decimal_places=4)
    trading_account = models.CharField(max_length=40, blank=True, default="")  # "" = wallet
    payment_method = models.CharField(max_length=40, blank=True, default="")
    payment_url = models.URLField(max_length=1000, blank=True, default="")
    error_message = models.CharField(max_length=500, blank=True, default="")
    create_response = models.JSONField(default=dict, blank=True)
    last_inquiry_status = models.CharField(max_length=40, blank=True, default="")
    last_inquiry_response = models.JSONField(default=dict, blank=True)
    last_inquiry_at = models.DateTimeField(null=True, blank=True)
    transaction = models.OneToOneField(
        "transactions.Transaction", null=True, blank=True, on_delete=models.PROTECT, related_name="smilepayz_deposit"
    )
    created_at = models.DateTimeField(default=timezone.now, db_index=True)
    updated_at = models.DateTimeField(auto_now=True)
    credited_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self) -> str:
        return f"{self.order_no} {self.requested_amount_inr} INR ({self.status})"

    @property
    def is_open(self) -> bool:
        return self.status in (self.Status.CREATED, self.Status.PENDING)


class SmilePayzCallbackLog(models.Model):
    """Every callback, valid or not, kept for reconciliation and disputes."""

    deposit = models.ForeignKey(SmilePayzDeposit, null=True, blank=True, on_delete=models.SET_NULL, related_name="callbacks")
    received_at = models.DateTimeField(default=timezone.now, db_index=True)
    remote_ip = models.CharField(max_length=64, blank=True, default="")
    order_no = models.CharField(max_length=64, blank=True, default="", db_index=True)
    trade_no = models.CharField(max_length=64, blank=True, default="")
    status = models.CharField(max_length=40, blank=True, default="")
    amount = models.CharField(max_length=40, blank=True, default="")
    timestamp_header = models.CharField(max_length=64, blank=True, default="")
    signature_valid = models.BooleanField(default=False)
    result = models.CharField(max_length=60, blank=True, default="")
    http_status = models.PositiveSmallIntegerField(default=200)
    raw_body = models.TextField(blank=True, default="")

    class Meta:
        ordering = ["-received_at"]

    def __str__(self) -> str:
        return f"{self.order_no} {self.status} {self.result}"
