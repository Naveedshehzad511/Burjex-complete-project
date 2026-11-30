"""Cashback: a share of the trading cost (spread and / or commission) of a client's closed BTrader trades.

Every amount lives in [CashbackLedger]; the balance is always worked out from it, never stored on its own.
"""

from __future__ import annotations

from decimal import Decimal

from django.conf import settings
from django.db import models


class CashbackSettings(models.Model):
    """Global switch and limits (one row)."""

    enabled = models.BooleanField(
        default=False,
        help_text="Off: no new cashback is earned. Balances, history, transfers and withdrawals keep working.",
    )
    min_transfer = models.DecimalField(max_digits=12, decimal_places=2, default=Decimal("1.00"))
    min_hold_seconds = models.PositiveIntegerField(default=60)
    updated_at = models.DateTimeField(auto_now=True)
    updated_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    class Meta:
        verbose_name = "Cashback settings"

    @classmethod
    def get_solo(cls) -> "CashbackSettings":
        obj, _ = cls.objects.get_or_create(pk=1)
        return obj


class CashbackRule(models.Model):
    """A percentage of the trading cost, for one BTrader trading group and all or some of its symbols.

    A rule naming the trade's symbol wins over an "all symbols" rule of the same group. The rule in force when a trade
    closes is the one used.
    """

    group_name = models.CharField(max_length=120, db_index=True, help_text="BTrader trading group name (live list).")
    all_symbols = models.BooleanField(default=True)
    symbols = models.JSONField(default=list, blank=True, help_text="Client symbol names, e.g. XAUUSD.p")
    percent = models.DecimalField(max_digits=7, decimal_places=4)
    is_active = models.BooleanField(default=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    updated_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    class Meta:
        ordering = ["group_name", "all_symbols", "-updated_at"]

    def __str__(self) -> str:
        return f"{self.group_name} {'all symbols' if self.all_symbols else ', '.join(self.symbols or [])} {self.percent}%"

    @property
    def symbols_label(self) -> str:
        return "All symbols" if self.all_symbols else ", ".join(self.symbols or []) or "-"


class CashbackLedger(models.Model):
    """One movement of cashback. `amount` is signed: earnings are positive, money moved out is negative.

    Available balance = completed credits + (pending or completed) debits. A failed or rejected debit no longer
    counts, so its amount is back in the balance without another row.
    """

    class Kind(models.TextChoices):
        EARN = "EARN", "Earned"
        TO_WALLET = "TO_WALLET", "Transfer to wallet"
        TO_ACCOUNT = "TO_ACCOUNT", "Transfer to trading account"
        WITHDRAW = "WITHDRAW", "Withdrawal"
        ADJUST = "ADJUST", "Adjustment"

    class Status(models.TextChoices):
        COMPLETED = "COMPLETED", "Completed"
        PENDING = "PENDING", "Pending"
        FAILED = "FAILED", "Failed"
        REJECTED = "REJECTED", "Rejected"

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="cashback_entries")
    kind = models.CharField(max_length=16, choices=Kind.choices, db_index=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.COMPLETED, db_index=True)
    amount = models.DecimalField(max_digits=20, decimal_places=4)
    currency = models.CharField(max_length=10, default="USD")
    reference = models.CharField(max_length=120, unique=True)

    # Earnings: the trade and how the amount was worked out.
    login = models.CharField(max_length=64, blank=True, db_index=True)
    group_name = models.CharField(max_length=120, blank=True)
    symbol = models.CharField(max_length=64, blank=True)
    deal_id = models.CharField(max_length=64, blank=True)
    position_id = models.CharField(max_length=64, blank=True)
    side = models.CharField(max_length=8, blank=True)
    lots = models.DecimalField(max_digits=12, decimal_places=4, null=True, blank=True)
    spread_points = models.FloatField(null=True, blank=True)
    spread_cost = models.DecimalField(max_digits=20, decimal_places=4, null=True, blank=True)
    commission = models.DecimalField(max_digits=20, decimal_places=4, null=True, blank=True)
    percent = models.DecimalField(max_digits=7, decimal_places=4, null=True, blank=True)
    rule = models.ForeignKey(CashbackRule, null=True, blank=True, on_delete=models.SET_NULL, related_name="entries")
    opened_at = models.DateTimeField(null=True, blank=True)
    closed_at = models.DateTimeField(null=True, blank=True)

    # Transfers and withdrawals.
    transaction = models.ForeignKey(
        "transactions.Transaction", null=True, blank=True, on_delete=models.SET_NULL, related_name="cashback_entries"
    )
    note = models.CharField(max_length=255, blank=True)
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at", "-id"]
        indexes = [models.Index(fields=["user", "-created_at"])]

    @property
    def cost(self) -> Decimal:
        return (self.spread_cost or Decimal("0")) + (self.commission or Decimal("0"))


class CashbackProcessedDeal(models.Model):
    """Every BTrader close the CRM looked at, with what happened, so a repeated event is never counted twice and an
    administrator can see why a trade earned nothing."""

    deal_id = models.CharField(max_length=64, unique=True)
    login = models.CharField(max_length=64, blank=True, db_index=True)
    symbol = models.CharField(max_length=64, blank=True)
    outcome = models.CharField(max_length=32)
    entry = models.ForeignKey(CashbackLedger, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
