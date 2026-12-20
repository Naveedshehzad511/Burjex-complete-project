"""Client notification (and so a push) when a deposit or withdrawal request is approved or rejected.

Only a status change away from PENDING counts, whatever code path makes it (admin panel, manager panel, API,
auto-reject). Approval screens that already write their own, more detailed notification keep it: the approval note
is written a little later and skipped when one for the same client, kind and amount already exists. This never changes the transaction and
a failure here is only logged, so it can never block or undo an approval or a rejection.
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta
from decimal import Decimal

from celery import shared_task
from django.db import transaction
from django.db.models.signals import post_init, post_save
from django.dispatch import receiver
from django.utils import timezone

from accounts.models import ClientNotification
from transactions.models import Transaction

logger = logging.getLogger(__name__)

T = Transaction.TxType
S = Transaction.Status
DEPOSIT_TYPES = {T.CLIENT_DEPOSIT, T.WALLET_DEPOSIT, T.PENDING_DEPOSIT}
WITHDRAW_TYPES = {T.CLIENT_WITHDRAW, T.WALLET_WITHDRAW, T.IB_WITHDRAW, T.PENDING_WITHDRAW, T.PENDING_IB_WITHDRAW}
DONE = {S.APPROVED, S.COMPLETED}
DEDUP_WINDOW = timedelta(minutes=2)
APPROVAL_DELAY_S = 20


def _amount(tx: Transaction) -> str:
    try:
        amt = Decimal(str(tx.amount or 0)).quantize(Decimal("0.01"))
    except Exception:
        amt = tx.amount
    return f"{amt} {tx.currency or 'USD'}"


def notification_for(tx: Transaction) -> tuple[str, str, str] | None:
    """(type, title, message) for a request that was just approved or rejected, else None."""
    if tx.tx_type in DEPOSIT_TYPES:
        kind, word = ClientNotification.NotificationType.DEPOSIT, "Deposit"
    elif tx.tx_type in WITHDRAW_TYPES:
        kind, word = ClientNotification.NotificationType.WITHDRAWAL, "Withdrawal"
    else:
        return None
    if tx.status in DONE:
        return kind, f"{word} Approved", f"Your {word.lower()} of {_amount(tx)} has been approved."
    if tx.status == S.REJECTED:
        msg = f"Your {word.lower()} of {_amount(tx)} has been rejected."
        reason = (getattr(tx, "reject_reason", "") or "").strip()
        if reason:
            msg += f" Reason: {reason[:300]}"
        return kind, f"{word} Rejected", msg
    return None


@receiver(post_init, sender=Transaction)
def _remember_status(sender, instance: Transaction, **kwargs):
    # __dict__, not instance.status: a row loaded with .only()/.defer() must not cost an extra query here.
    instance._bx_status_was = instance.__dict__.get("status")


def _already_told(user_id: int, kind: str, title: str, tx: Transaction | None, since) -> bool:
    """A note for the same decision on the same amount already exists (usually the approval screen's own)."""
    qs = ClientNotification.objects.filter(
        user_id=user_id, notification_type=kind, created_at__gte=since, title__icontains=title.split()[-1]
    )
    if tx is not None:
        qs = qs.filter(message__icontains=f"{tx.amount}")
    return qs.exists()


def _create(user_id: int, kind: str, title: str, message: str, tx_id: int, since) -> None:
    tx = Transaction.objects.filter(pk=tx_id).only("id", "amount").first()
    if _already_told(user_id, kind, title, tx, since):
        return
    ClientNotification.objects.create(user_id=user_id, title=title, message=message, notification_type=kind)


@shared_task(name="accounts.transaction_notify.notify_decision")
def notify_decision(user_id: int, kind: str, title: str, message: str, tx_id: int, since_iso: str) -> None:
    try:
        _create(user_id, kind, title, message, tx_id, datetime.fromisoformat(since_iso))
    except Exception as exc:
        logger.warning("could not record client notification for tx %s: %s", tx_id, exc)


@receiver(post_save, sender=Transaction)
def _notify_on_decision(sender, instance: Transaction, created: bool, **kwargs):
    was = getattr(instance, "_bx_status_was", None)
    now = instance.__dict__.get("status")
    instance._bx_status_was = now
    if created or was != S.PENDING or now == was:
        return
    try:
        spec = notification_for(instance)
    except Exception as exc:
        logger.warning("transaction notification skipped for tx %s: %s", instance.pk, exc)
        return
    if spec is None or not instance.actor_id:
        return
    kind, title, message = spec
    user_id, tx_id = instance.actor_id, instance.pk
    since = timezone.now() - DEDUP_WINDOW
    args = (user_id, kind, title, message, tx_id, since.isoformat())

    def _go():
        if now == S.REJECTED:
            # No rejection screen writes its own note: tell the client right away.
            notify_decision(*args)
            return
        # Approval screens usually write their own, more detailed note just after saving; look a little later
        # so it is never doubled.
        try:
            notify_decision.apply_async(args=args, countdown=APPROVAL_DELAY_S)
        except Exception as exc:  # broker down: still tell the client, from here
            logger.warning("could not queue approval notification for tx %s (%s); writing it now", tx_id, exc)
            notify_decision(*args)

    transaction.on_commit(_go)
