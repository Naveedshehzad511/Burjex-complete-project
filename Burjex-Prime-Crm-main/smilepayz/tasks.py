"""Background status checks for open SmilePayz orders. They record what SmilePayz says and close failed or
expired orders; they never credit money (that happens only on a signed SUCCESS callback)."""

from __future__ import annotations

import logging
from datetime import timedelta

from celery import shared_task
from django.utils import timezone

logger = logging.getLogger(__name__)

BATCH = 30


@shared_task(name="smilepayz.inquire_pending_deposits")
def inquire_pending_deposits() -> dict:
    from . import config, services
    from .models import SmilePayzDeposit

    now = timezone.now()
    rows = list(
        SmilePayzDeposit.objects.filter(
            status=SmilePayzDeposit.Status.PENDING,
            environment=config.environment(),
            created_at__lte=now - timedelta(minutes=2),
            created_at__gte=now - timedelta(days=2),
        )
        .exclude(last_inquiry_at__gte=now - timedelta(minutes=5))
        .order_by("last_inquiry_at", "created_at")[:BATCH]
    )
    if not rows or not config.credentials().complete:
        return {"checked": 0}
    attention = 0
    for dep in rows:
        try:
            row = services.inquire(dep)
        except Exception:
            logger.exception("SmilePayz inquiry failed order=%s", dep.order_no)
            continue
        if services.needs_attention(row):
            attention += 1
            logger.warning("SmilePayz order %s is paid per inquiry but has no valid callback", row.order_no)
    return {"checked": len(rows), "needs_attention": attention}
