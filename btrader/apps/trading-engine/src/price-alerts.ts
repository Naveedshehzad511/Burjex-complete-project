import { prisma } from '@btrader/db';
import type Redis from 'ioredis';
import { alertHit, clientTick, parseLastTick, watchedPrice, type GroupPricing } from './price-alerts.logic';

/**
 * Price-alert sweep: compares every ACTIVE alert with the last tick of its symbol and, on a hit,
 * marks it TRIGGERED and queues one "price.alert" CRM event (the CRM sends the push). Read-only
 * on trading data: it never touches balances, orders or positions.
 *
 * The TRIGGERED update is conditional on status ACTIVE and runs in the same transaction as the
 * outbox insert, so an alert fires at most once even if two workers run, and never without its event.
 */
export async function priceAlertSweep(redis: Redis, nowMs = Date.now()): Promise<number> {
  const alerts = await prisma.priceAlert.findMany({
    where: { status: 'ACTIVE' },
    select: {
      id: true,
      tenantId: true,
      accountId: true,
      symbol: true,
      field: true,
      op: true,
      price: true,
      note: true,
      pricing: true,
      account: { select: { login: true } },
    },
    take: 5000,
  });
  if (!alerts.length) return 0;

  const ticksByTenant = new Map<string, Record<string, string>>();
  for (const tenantId of new Set(alerts.map((a) => a.tenantId))) {
    ticksByTenant.set(tenantId, await redis.hgetall(`bt:${tenantId}:lastticks`).catch(() => ({})));
  }

  let fired = 0;
  for (const a of alerts) {
    const raw = parseLastTick(ticksByTenant.get(a.tenantId)?.[a.symbol]);
    if (!raw) continue;
    // The Bid / Ask the client sees (group pricing applied), as in the app.
    const tick = clientTick(raw, (a.pricing ?? null) as GroupPricing | null);
    const rule = { field: a.field, op: a.op, price: Number(a.price) };
    if (!alertHit(rule, tick, nowMs)) continue;
    const hitPrice = watchedPrice(rule, tick);
    const ok = await prisma
      .$transaction(async (tx) => {
        const r = await tx.priceAlert.updateMany({
          where: { id: a.id, status: 'ACTIVE' },
          data: { status: 'TRIGGERED', triggeredAt: new Date(nowMs), triggeredPrice: hitPrice },
        });
        if (r.count !== 1) return false;
        await tx.crmSyncOutbox.create({
          data: {
            tenantId: a.tenantId,
            eventType: 'price.alert',
            payload: {
              alertId: a.id,
              accountId: a.accountId,
              login: a.account?.login ?? '',
              symbol: a.symbol,
              field: a.field,
              op: a.op,
              price: rule.price,
              hitPrice,
              note: a.note ?? '',
            },
          },
        });
        return true;
      })
      .catch((e) => {
        console.error('[alerts] trigger failed', a.id, e?.message);
        return false;
      });
    if (ok) fired++;
  }
  return fired;
}
