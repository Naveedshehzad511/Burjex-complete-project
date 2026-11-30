"""A withdrawal request that came from cashback follows the normal approval flow; when an administrator decides it
(from any admin screen), the cashback row is settled to match - approved: done; rejected: back in cashback."""

from __future__ import annotations

import logging

from django.db import transaction
from django.db.models.signals import post_save
from django.dispatch import receiver

from transactions.models import Transaction

logger = logging.getLogger(__name__)


@receiver(post_save, sender=Transaction)
def _withdrawal_decided(sender, instance: Transaction, created: bool, **kwargs):
    if created or instance.status == Transaction.Status.PENDING:
        return
    from cashback.models import CashbackLedger

    if not CashbackLedger.objects.filter(
        transaction_id=instance.id, kind=CashbackLedger.Kind.WITHDRAW, status=CashbackLedger.Status.PENDING
    ).exists():
        return
    tx_id = instance.id

    def settle():
        try:
            from cashback.services import settle_withdrawal

            settle_withdrawal(Transaction.objects.get(id=tx_id))
        except Exception:
            logger.exception("Cashback settle failed for withdrawal #%s", tx_id)

    transaction.on_commit(settle)
