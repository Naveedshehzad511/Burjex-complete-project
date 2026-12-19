import {
  Body,
  Controller,
  Delete,
  ForbiddenException,
  Get,
  Param,
  Patch,
  Post,
  Query,
  Req,
  UseGuards,
} from '@nestjs/common';
import { ApiTags, ApiBearerAuth, ApiOperation } from '@nestjs/swagger';
import { prisma } from '@btrader/db';
import { latency } from '@btrader/shared';
import { JwtAuthGuard } from '../../common/jwt.guard';
import { CurrentTenant, CurrentUser, Roles, ForbidReadOnly } from '../../common/decorators';
import { EngineProvider } from './engine.provider';
import { AuditService } from '../audit/audit.service';
import { PlaceOrderDto, AbandonOrderDto, ModifyPositionDto, ModifyOrderDto, ClosePositionDto, CloseScopedDto, PositionTrailingDto } from './dto';
import { PORTAL_READ_CACHE_MS, ttlDelPrefix, ttlWrap } from '../../common/ttl-cache';
import { withTotalCommission } from '../../common/position-commission';
import { clientIp } from '../../common/client-ip';

const STAFF_ROLES = new Set(['SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF', 'SERVICE']);

/** A private / Docker / loopback address: the proxy's, never a client's public IP. */
export function isPrivateIp(ip: string): boolean {
  return /^(10\.|127\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|::1$|f[cd][0-9a-f]{2}:|fe80:)/i.test(ip);
}

/**
 * The client's public IP for the trade record. Production sits behind Cloudflare, which puts the
 * visitor's address in CF-Connecting-IP; the socket and X-Real-IP there are only the Docker
 * gateway. Falls back to the usual headers off Cloudflare. A private address is not recorded.
 */
export function tradeClientIp(req: any): string | null {
  const h = req?.headers ?? {};
  const cf = typeof h['cf-connecting-ip'] === 'string' ? h['cf-connecting-ip'].trim() : '';
  const ip = (cf || clientIp(req)).replace(/^::ffff:/, '');
  return ip && ip !== 'anonymous' && !isPrivateIp(ip) ? ip : null;
}

/** Writes the client's IP for a trade open / close. Never blocks or fails the trade itself. */
function recordTradeIp(rows: { tenantId: string; accountId: string; kind: 'OPEN' | 'CLOSE'; orderId?: string | null; positionId?: string | null }[], req: any) {
  const ip = tradeClientIp(req);
  if (!rows.length || !ip) return;
  void prisma.tradeIp
    .createMany({ data: rows.map((r) => ({ ...r, orderId: r.orderId ?? null, positionId: r.positionId ?? null, ip })) })
    .catch(() => undefined);
}

/** Open positions of an account, so a Close All can tell which ones it closed. */
async function openIds(tenantId: string, accountId: string): Promise<Set<string>> {
  const rows = await prisma.position.findMany({ where: { tenantId, accountId, status: 'OPEN' }, select: { id: true } });
  return new Set(rows.map((r) => r.id));
}

@ApiTags('trading')
@ApiBearerAuth()
@UseGuards(JwtAuthGuard)
@Controller()
export class TradingController {
  constructor(
    private readonly eng: EngineProvider,
    private readonly audit: AuditService,
  ) {}

  /** Traders may only mutate their own accounts; staff/CRM service keep tenant scope. */
  private async assertAccountAccess(tenantId: string, u: any, accountId: string): Promise<void> {
    if (!accountId) throw new ForbiddenException('account required');
    if (STAFF_ROLES.has(u?.role)) return;
    // Account-number login already bound the JWT to this account — skip a DB round-trip.
    if (u.acct) {
      if (u.acct !== accountId) throw new ForbiddenException('account access denied');
      return;
    }
    const acct = await prisma.account.findFirst({
      where: { id: accountId, tenantId },
      select: { userId: true },
    });
    if (!acct || acct.userId !== u.id) throw new ForbiddenException('account access denied');
  }

  private async assertPositionAccess(tenantId: string, u: any, positionId: string): Promise<string> {
    const pos = await prisma.position.findFirst({
      where: { id: positionId, tenantId },
      select: { accountId: true },
    });
    if (!pos) throw new ForbiddenException('position access denied');
    await this.assertAccountAccess(tenantId, u, pos.accountId);
    return pos.accountId;
  }

  private async assertOrderAccess(tenantId: string, u: any, orderId: string): Promise<string> {
    const order = await prisma.order.findFirst({
      where: { id: orderId, tenantId },
      select: { accountId: true },
    });
    if (!order) throw new ForbiddenException('order access denied');
    await this.assertAccountAccess(tenantId, u, order.accountId);
    return order.accountId;
  }

  // ── Orders ────────────────────────────────────────────────────────────────
  @Post('orders')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Place an order (market or pending). One-click supported.' })
  async place(@CurrentTenant() t: any, @CurrentUser() u: any, @Body() dto: PlaceOrderDto, @Req() req: any) {
    await this.assertAccountAccess(t.id, u, (dto as any).accountId);
    // Per-group client symbol suffix is display-only — strip it back to the
    // canonical symbol if the app ever sends the suffixed name (e.g. "EURUSD.s").
    const symbol = await this.stripGroupSuffix(t.id, (dto as any).accountId, dto.symbol);
    const res = await latency.time('order.place.total', () =>
      this.eng.engine.placeOrder(t.id, { ...dto, symbol, source: 'mobile' } as any, STAFF_ROLES.has(u?.role)),
    );
    ttlDelPrefix(`orders:${t.id}:${(dto as any).accountId}`);
    ttlDelPrefix(`pos:${t.id}:${(dto as any).accountId}`);
    void this.audit.log(t.id, u.id, 'ORDER_PLACE', 'order', res.orderId, { after: res, ip: tradeClientIp(req) ?? clientIp(req) });
    if (res?.accepted && res.orderId) {
      recordTradeIp([{ tenantId: t.id, accountId: (dto as any).accountId, kind: 'OPEN', orderId: res.orderId, positionId: res.positionId }], req);
    }
    return res;
  }

  /**
   * The app got no answer to an order in time. Settles it for good, under the engine's account lock:
   * already placed → that order is returned (the app shows it as placed); not placed → it is recorded as
   * rejected under the same clientOrderId, so the original request can never execute later.
   */
  @Post('orders/abandon')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Settle an order the app stopped waiting for (by clientOrderId).' })
  async abandon(@CurrentTenant() t: any, @CurrentUser() u: any, @Body() dto: AbandonOrderDto) {
    await this.assertAccountAccess(t.id, u, dto.accountId);
    const symbol = await this.stripGroupSuffix(t.id, dto.accountId, dto.symbol);
    const res = await this.eng.engine.abandonOrder(t.id, { ...dto, symbol });
    if (res?.found === false) {
      ttlDelPrefix(`orders:${t.id}:${dto.accountId}`);
      void this.audit.log(t.id, u.id, 'ORDER_ABANDON', 'order', dto.clientOrderId, { after: res });
    }
    return res;
  }

  @Get('metrics/latency')
  @Roles('SUPER_ADMIN', 'TENANT_ADMIN')
  @ApiOperation({ summary: 'Latency profile of hot paths (order execution phases). Admin-only.' })
  latency() {
    return latency.snapshot();
  }

  /** Strip the account's group client-symbol-suffix from an incoming symbol. */
  private async stripGroupSuffix(tenantId: string, accountId: string | undefined, symbol: string): Promise<string> {
    if (!accountId || !symbol) return symbol;
    // Canonical names (XAUUSD) have no group suffix — skip a per-account DB hit.
    if (!symbol.includes('.')) return symbol;
    const sfx = await ttlWrap(`sfx:${tenantId}:${accountId}`, 30_000, async () => {
      const a = await prisma.account.findFirst({
        where: { tenantId, id: accountId },
        select: { group: { select: { clientSymbolSuffix: true } } },
      });
      return a?.group?.clientSymbolSuffix ?? '';
    });
    return sfx && symbol.endsWith(sfx) ? symbol.slice(0, symbol.length - sfx.length) : symbol;
  }

  @Get('orders')
  @ApiOperation({ summary: 'List orders for an account (optionally by status)' })
  orders(
    @CurrentTenant() t: any,
    @Query('accountId') accountId: string,
    @Query('status') status?: string,
    @Query('fresh') fresh?: string,
  ) {
    // `fresh=1`: the client is reacting to a change it just made or was told about,
    // so it must not be served the 2s read cache.
    return ttlWrap(`orders:${t.id}:${accountId}:${status || ''}`, fresh ? 0 : PORTAL_READ_CACHE_MS, () =>
      prisma.order.findMany({
        where: { tenantId: t.id, accountId, ...(status ? { status: status as any } : {}) },
        include: { symbol: { select: { symbol: true, digits: true } } },
        orderBy: { createdAt: 'desc' },
        take: 200,
      }),
    );
  }

  @Patch('orders/:id')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Modify a pending order (price / SL / TP)' })
  async modifyOrder(
    @CurrentTenant() t: any,
    @CurrentUser() u: any,
    @Param('id') id: string,
    @Body() dto: ModifyOrderDto,
  ) {
    const accountId = await this.assertOrderAccess(t.id, u, id);
    await this.eng.engine.modifyOrder(t.id, id, dto, STAFF_ROLES.has(u?.role));
    ttlDelPrefix(`orders:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'ORDER_MODIFY', 'order', id, { after: dto });
    return { ok: true };
  }

  @Delete('orders/:id')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Cancel a pending order' })
  async cancel(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string) {
    const accountId = await this.assertOrderAccess(t.id, u, id);
    await this.eng.engine.cancelOrder(t.id, id, STAFF_ROLES.has(u?.role));
    ttlDelPrefix(`orders:${t.id}:${accountId}`);
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'ORDER_CANCEL', 'order', id);
    return { ok: true };
  }

  // ── Positions ───────────────────────────────────────────────────────────
  @Get('positions')
  @ApiOperation({ summary: 'List open positions for an account' })
  positions(
    @CurrentTenant() t: any,
    @Query('accountId') accountId: string,
    @Query('status') status = 'OPEN',
    @Query('fresh') fresh?: string,
  ) {
    return ttlWrap(`pos:${t.id}:${accountId}:${status}`, fresh ? 0 : PORTAL_READ_CACHE_MS, () =>
      prisma.position
        .findMany({
          where: { tenantId: t.id, accountId, status: status as any },
          include: { symbol: { select: { symbol: true, digits: true } } },
          orderBy: { openedAt: 'desc' },
          take: 500,
        })
        .then((rows) => rows.map(withTotalCommission)),
    );
  }

  @Patch('positions/:id')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Modify SL/TP on an open position' })
  async modify(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string, @Body() dto: ModifyPositionDto) {
    const accountId = await this.assertPositionAccess(t.id, u, id);
    const saved = await this.eng.engine.modifyPosition(t.id, id, dto.slPrice, dto.tpPrice, STAFF_ROLES.has(u?.role));
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'POSITION_MODIFY', 'position', id, { after: dto });
    return { ok: true, ...saved };
  }

  @Patch('positions/:id/trailing')
  @ForbidReadOnly()
  @ApiOperation({
    summary:
      'Trailing stop / break-even of an open position, in points (0 or null = off). Run by the matching engine; ' +
      'it only ever moves the SL in the client\'s favour.',
  })
  async trailing(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string, @Body() dto: PositionTrailingDto) {
    const accountId = await this.assertPositionAccess(t.id, u, id);
    const saved = await this.eng.engine.setPositionTrailing(
      t.id,
      id,
      dto.trailingPoints ?? null,
      dto.breakEvenPoints ?? null,
      STAFF_ROLES.has(u?.role),
    );
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'POSITION_MODIFY', 'position', id, { after: { trailing: dto } });
    return { ok: true, ...saved };
  }

  @Patch('positions/:id/open-price')
  @Roles('SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF')
  @ApiOperation({ summary: 'Dealer: edit an open position entry price (slippage compensation, admin-only)' })
  async setOpenPrice(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string, @Body() dto: { openPrice: number }) {
    await this.eng.engine.setPositionOpenPrice(t.id, id, Number(dto.openPrice));
    void this.audit.log(t.id, u.id, 'POSITION_MODIFY', 'position', id, { after: { openPrice: dto.openPrice, dealerEdit: true } });
    return { ok: true };
  }

  @Post('positions/:id/close')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Close a position (full or partial via volume)' })
  async close(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string, @Body() dto: ClosePositionDto, @Req() req: any) {
    let accountId: string;
    if (u.acct) {
      accountId = u.acct;
    } else {
      accountId = await this.assertPositionAccess(t.id, u, id);
    }
    const res = await this.eng.engine.closePosition(t.id, id, dto.volume, {
      accountIdForQueue: accountId,
      requireAccountId: u.acct || undefined,
      byStaff: STAFF_ROLES.has(u?.role),
    });
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    ttlDelPrefix(`orders:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'POSITION_CLOSE', 'position', id, { after: res, ip: tradeClientIp(req) ?? clientIp(req) });
    recordTradeIp([{ tenantId: t.id, accountId, kind: 'CLOSE', positionId: id }], req);
    return res;
  }

  @Post('positions/:id/close-at')
  @Roles('SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF')
  @ApiOperation({ summary: 'Dealer: close a position at a manual price (slippage / compensation, admin-only)' })
  async closeAt(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('id') id: string, @Body() dto: { price: number; volume?: number }) {
    const res = await this.eng.engine.closePosition(t.id, id, dto.volume, { closePriceOverride: Number(dto.price) });
    void this.audit.log(t.id, u.id, 'POSITION_CLOSE', 'position', id, { after: { ...res, closePrice: dto.price, dealerClose: true } });
    return res;
  }

  @Post('accounts/:accountId/close-all')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Close all open positions on an account' })
  async closeAll(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('accountId') accountId: string, @Req() req: any) {
    await this.assertAccountAccess(t.id, u, accountId);
    const before = await openIds(t.id, accountId);
    const res = await this.eng.engine.closeAll(t.id, accountId, STAFF_ROLES.has(u?.role));
    void this.recordClosedSince(t.id, accountId, before, req);
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    ttlDelPrefix(`orders:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'POSITION_CLOSE', 'account', accountId, {
      meta: { closed: res.closed, skipped: res.skipped },
    });
    // `closed` keeps its old meaning; `skipped` / `message` report what was not closed and why.
    return res;
  }

  /**
   * MT5's "Close all profitable / losing positions". The very same Close All in the engine (the account's group
   * `closeAll` delay, the market / live-price checks, the closing code); it only covers the positions in the requested
   * category, judged by the engine's live floating P/L. A route of its own, so Close All above is untouched.
   */
  @Post('accounts/:accountId/close-scoped')
  @ForbidReadOnly()
  @ApiOperation({ summary: 'Close all PROFITABLE or all LOSING open positions on an account (body scope)' })
  async closeScoped(@CurrentTenant() t: any, @CurrentUser() u: any, @Param('accountId') accountId: string, @Body() dto: CloseScopedDto, @Req() req: any) {
    await this.assertAccountAccess(t.id, u, accountId);
    const before = await openIds(t.id, accountId);
    const res = await this.eng.engine.closeScoped(t.id, accountId, dto.scope, STAFF_ROLES.has(u?.role));
    void this.recordClosedSince(t.id, accountId, before, req);
    ttlDelPrefix(`pos:${t.id}:${accountId}`);
    ttlDelPrefix(`orders:${t.id}:${accountId}`);
    void this.audit.log(t.id, u.id, 'POSITION_CLOSE', 'account', accountId, {
      meta: { closed: res.closed, skipped: res.skipped, scope: dto.scope },
    });
    return res;
  }

  /** A Close All closes in the engine; the positions open before and not after are the ones it closed. */
  private async recordClosedSince(tenantId: string, accountId: string, before: Set<string>, req: any) {
    try {
      const after = await openIds(tenantId, accountId);
      const closed = [...before].filter((id) => !after.has(id));
      recordTradeIp(closed.map((positionId) => ({ tenantId, accountId, kind: 'CLOSE' as const, positionId })), req);
    } catch {
      /* the IP record never affects the close */
    }
  }

  // ── History ───────────────────────────────────────────────────────────────
  @Get('history/trade-ips')
  @Roles('SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF')
  @ApiOperation({ summary: 'Admin: the client IP recorded at each trade open / close for an account' })
  async tradeIps(@CurrentTenant() t: any, @Query('accountId') accountId: string) {
    const rows = (
      await prisma.tradeIp.findMany({
        where: { tenantId: t.id, accountId },
        orderBy: { createdAt: 'desc' },
        take: 2000,
      })
    ).filter((r) => !isPrivateIp(r.ip)); // proxy addresses saved before the Cloudflare fix are not client IPs
    // A pending order's position appears later: find it through the order.
    const orderIds = rows.filter((r) => r.kind === 'OPEN' && !r.positionId && r.orderId).map((r) => r.orderId as string);
    const orders = orderIds.length
      ? await prisma.order.findMany({ where: { tenantId: t.id, id: { in: orderIds } }, select: { id: true, positionId: true } })
      : [];
    const posOf = new Map(orders.map((o) => [o.id, o.positionId]));
    return rows.map((r) => ({
      kind: r.kind,
      positionId: r.positionId ?? (r.orderId ? posOf.get(r.orderId) ?? null : null),
      orderId: r.orderId,
      ip: r.ip,
      at: r.createdAt,
    }));
  }

  @Get('history/deals')
  @ApiOperation({ summary: 'Trade/deal history for an account (MT5-style, enriched)' })
  async deals(
    @CurrentTenant() t: any,
    @Query('accountId') accountId: string,
    @Query('from') from?: string,
    @Query('to') to?: string,
  ) {
    const deals = await prisma.deal.findMany({
      where: {
        tenantId: t.id,
        accountId,
        ...(from || to
          ? { createdAt: { gte: from ? new Date(from) : undefined, lte: to ? new Date(to) : undefined } }
          : {}),
      },
      orderBy: { createdAt: 'desc' },
      take: 500,
    });

    // Enrich with symbol name/digits (for trade rows) and the position open price
    // (entry → exit), plus the signed balance change per deal.
    const symIds = [...new Set(deals.map((d) => d.symbolId).filter(Boolean) as string[])];
    const posIds = [...new Set(deals.map((d) => d.positionId).filter(Boolean) as string[])];
    const [syms, poss, openDeals] = await Promise.all([
      symIds.length
        ? prisma.symbol.findMany({ where: { id: { in: symIds } }, select: { id: true, symbol: true, digits: true } })
        : Promise.resolve([]),
      posIds.length
        ? prisma.position.findMany({
            where: { id: { in: posIds } },
            // slPrice/tpPrice/openedAt ride along on a join this query already
            // does, so the history detail can show the protection a trade
            // carried, and how long it was held, without a second round trip.
            select: { id: true, openPrice: true, slPrice: true, tpPrice: true, openedAt: true },
          })
        : Promise.resolve([]),
      // Commission is debited when a trade is executed and sits on its OPEN deal. Looked up by
      // position, not by the date window, so a trade closed in the window but opened before it
      // still shows the commission it paid.
      posIds.length
        ? prisma.deal.findMany({
            where: { tenantId: t.id, accountId, positionId: { in: posIds }, type: 'OPEN' },
            select: { positionId: true, commission: true },
          })
        : Promise.resolve([]),
    ]);
    const openCommissionByPos = new Map<string, number>();
    for (const o of openDeals) {
      if (o.positionId) openCommissionByPos.set(o.positionId, (openCommissionByPos.get(o.positionId) ?? 0) + Number(o.commission));
    }
    const symMap = new Map(syms.map((s) => [s.id, s]));
    const posMap = new Map(poss.map((p) => [p.id, p]));

    // Signed amount = change in balanceAfter, computed in chronological order.
    const asc = [...deals].sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime());
    const amountById = new Map<string, number>();
    let prev: number | null = null;
    for (const d of asc) {
      const bal = Number(d.balanceAfter);
      amountById.set(d.id, prev == null ? bal : bal - prev);
      prev = bal;
    }

    return deals.map((d) => ({
      id: d.id,
      type: d.type,
      side: d.side,
      volume: d.volume,
      price: d.price,
      profit: d.profit,
      swap: d.swap,
      commission: d.commission,
      // Charged at execution (0 for positions opened before that change, whose commission is on
      // their close deal). Clients add it to the final CLOSE row only, so it is shown once.
      openCommission: d.positionId ? openCommissionByPos.get(d.positionId) ?? 0 : 0,
      balanceAfter: d.balanceAfter,
      comment: d.comment,
      createdAt: d.createdAt,
      symbol: d.symbolId ? symMap.get(d.symbolId)?.symbol ?? null : null,
      digits: d.symbolId ? symMap.get(d.symbolId)?.digits ?? 5 : 5,
      openPrice: d.positionId ? posMap.get(d.positionId)?.openPrice ?? null : null,
      slPrice: d.positionId ? posMap.get(d.positionId)?.slPrice ?? null : null,
      tpPrice: d.positionId ? posMap.get(d.positionId)?.tpPrice ?? null : null,
      openedAt: d.positionId ? posMap.get(d.positionId)?.openedAt ?? null : null,
      // Same id the open position uses — client shortens to #1234 for IB tracking.
      positionId: d.positionId ?? null,
      ticket: d.positionId ?? null,
      amount: amountById.get(d.id) ?? 0,
    }));
  }
}
