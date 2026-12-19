import { BadRequestException, Body, Controller, Delete, ForbiddenException, Get, NotFoundException, Param, Post, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiOperation, ApiTags } from '@nestjs/swagger';
import Redis from 'ioredis';
import { prisma } from '@btrader/db';
import { JwtAuthGuard } from '../../common/jwt.guard';
import { CurrentTenant, CurrentUser, ForbidReadOnly } from '../../common/decorators';
import { SymbolsService } from '../symbols/symbols.service';
import { clientPrice, groupPricingOf, MAX_ACTIVE_ALERTS_PER_ACCOUNT, validateNewAlert, type GroupPricing } from './alerts.logic';

const STAFF_ROLES = new Set(['SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF', 'SERVICE']);

type AlertRow = {
  id: string;
  symbol: string;
  field: string;
  op: string;
  price: unknown;
  note: string | null;
  status: string;
  createdAt: Date;
  triggeredAt: Date | null;
  triggeredPrice: unknown;
};

function toDto(a: AlertRow) {
  return {
    id: a.id,
    symbol: a.symbol,
    field: a.field,
    op: a.op,
    price: Number(a.price),
    note: a.note,
    status: a.status,
    createdAt: a.createdAt,
    triggeredAt: a.triggeredAt,
    triggeredPrice: a.triggeredPrice == null ? null : Number(a.triggeredPrice),
  };
}

/**
 * Client price alerts ("tell me when EURUSD Bid goes above 1.0900"). The trading-engine worker watches
 * them and the CRM sends the push. Alerts never place or change any trade.
 */
@ApiTags('alerts')
@ApiBearerAuth()
@UseGuards(JwtAuthGuard)
@Controller('alerts')
export class AlertsController {
  private readonly redis = new Redis(process.env.REDIS_URL ?? 'redis://localhost:6380');

  constructor(private readonly symbols: SymbolsService) {}

  /** Same rule as trading: a trader only reaches their own account; staff keep tenant scope. */
  private async assertAccountAccess(tenantId: string, u: any, accountId: string): Promise<void> {
    if (!accountId) throw new ForbiddenException('account required');
    if (STAFF_ROLES.has(u?.role)) {
      const ok = await prisma.account.findFirst({ where: { id: accountId, tenantId }, select: { id: true } });
      if (!ok) throw new ForbiddenException('account access denied');
      return;
    }
    if (u?.acct) {
      if (u.acct !== accountId) throw new ForbiddenException('account access denied');
      return;
    }
    const acct = await prisma.account.findFirst({ where: { id: accountId, tenantId }, select: { userId: true } });
    if (!acct || acct.userId !== u?.id) throw new ForbiddenException('account access denied');
  }

  /** The watched side's price as the client sees it (group pricing applied); null when unknown. */
  private async currentPrice(tenantId: string, symbol: string, field: string, pricing: GroupPricing | null): Promise<number | null> {
    try {
      const raw = await this.redis.hget(`bt:${tenantId}:lastticks`, symbol);
      if (!raw) return null;
      const t = JSON.parse(raw);
      const bid = Number(t?.bid), ask = Number(t?.ask);
      if (!(bid > 0) || !(ask > 0)) return null;
      const c = clientPrice(bid, ask, pricing);
      const p = field === 'ASK' ? c.ask : c.bid;
      return Number.isFinite(p) && p > 0 ? p : null;
    } catch {
      return null;
    }
  }

  @Get()
  @ApiOperation({ summary: "The account's active alerts and its 20 most recent triggered ones." })
  async list(@CurrentTenant() t: any, @CurrentUser() u: any, @Query('accountId') accountId: string) {
    await this.assertAccountAccess(t.id, u, accountId);
    const [active, fired] = await Promise.all([
      prisma.priceAlert.findMany({ where: { tenantId: t.id, accountId, status: 'ACTIVE' }, orderBy: { createdAt: 'desc' } }),
      prisma.priceAlert.findMany({
        where: { tenantId: t.id, accountId, status: 'TRIGGERED' },
        orderBy: { triggeredAt: 'desc' },
        take: 20,
      }),
    ]);
    return [...active, ...fired].map(toDto);
  }

  @Post()
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Create a price alert. ABOVE must be over the current price, BELOW under it.' })
  async create(@CurrentTenant() t: any, @CurrentUser() u: any, @Body() body: any) {
    const first = validateNewAlert(body ?? {});
    if (typeof first === 'string') throw new BadRequestException(first);
    await this.assertAccountAccess(t.id, u, first.accountId);
    // The account's own instrument list: the symbol must be one it can see, and its group pricing is kept
    // with the alert so the alert watches the Bid / Ask shown in the app.
    const list: any[] = await this.symbols.list(t.id, false, first.accountId);
    const row = list.find((r) => r?.symbol === first.symbol);
    if (!row) throw new BadRequestException('unknown symbol');
    const pricing = groupPricingOf(row);
    const v = validateNewAlert(body ?? {}, await this.currentPrice(t.id, first.symbol, first.field, pricing));
    if (typeof v === 'string') throw new BadRequestException(v);
    const count = await prisma.priceAlert.count({ where: { tenantId: t.id, accountId: v.accountId, status: 'ACTIVE' } });
    if (count >= MAX_ACTIVE_ALERTS_PER_ACCOUNT) {
      throw new BadRequestException(`at most ${MAX_ACTIVE_ALERTS_PER_ACCOUNT} active alerts per account`);
    }
    const created = await prisma.priceAlert.create({ data: { tenantId: t.id, ...v, pricing: pricing as any } });
    return toDto(created);
  }

  @Delete(':id')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Remove an alert (it is kept as CANCELLED, never deleted).' })
  async remove(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string) {
    const a = await prisma.priceAlert.findFirst({ where: { id, tenantId: t.id }, select: { accountId: true } });
    if (!a) throw new NotFoundException('alert not found');
    await this.assertAccountAccess(t.id, u, a.accountId);
    await prisma.priceAlert.updateMany({ where: { id, status: 'ACTIVE' }, data: { status: 'CANCELLED' } });
    return { ok: true };
  }
}
