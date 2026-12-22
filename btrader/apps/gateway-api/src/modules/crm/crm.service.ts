import { Injectable, Logger } from '@nestjs/common';
import * as bcrypt from 'bcryptjs';
import { prisma } from '@btrader/db';
import { BtError, BtErrorCode, CrmAccountInfo, CrmPosition, CrmDeal, CrmTradingStats } from '@btrader/shared';
import { positionProfit, resolveFxFactor } from '@btrader/engine-core';
import { FinancialService } from '../financial/financial.service';
import { EngineProvider } from '../trading/engine.provider';
import { totalCommission } from '../../common/position-commission';

const num = (v: any) => (v == null ? 0 : Number(v));

/**
 * Implements the B-Trader → CRM contract (superset of the CRM's mt5.service).
 * All methods are tenant-scoped by the CrmKeyGuard.
 */
@Injectable()
export class CrmService {
  constructor(
    private readonly fin: FinancialService,
    private readonly engineProvider: EngineProvider,
  ) {}

  /** Groups the CRM maps in Group Management → account types (`group` on createAccount). */
  async listGroups(tenantId: string): Promise<Array<{ id: string; name: string; enabled: boolean; defaultLeverage: number; defaultBook: string }>> {
    const groups = await prisma.tradingGroup.findMany({
      where: { tenantId },
      select: { id: true, name: true, enabled: true, defaultLeverage: true, defaultBook: true },
      orderBy: { name: 'asc' },
    });
    return groups.map((g) => ({
      id: g.id,
      name: g.name,
      enabled: g.enabled,
      defaultLeverage: g.defaultLeverage,
      defaultBook: g.defaultBook,
    }));
  }

  /**
   * One trading group's symbols as its clients see them, with what a trade pays: the spread band (points), the
   * commission and the instrument's digits / contract size. The CRM uses it to list symbols for a cashback rule and
   * to show an estimate; the real cashback always uses the cost each trade recorded at open.
   * The group's own mappings come first; without any, the Symbols Group pack assigned to the group.
   */
  async listGroupSymbols(
    tenantId: string,
    groupName: string,
  ): Promise<{
    group: string;
    commissionType: string;
    commissionValue: number;
    symbols: Array<{
      symbol: string;
      lpSymbol: string;
      pricingMethod: string;
      minSpreadPoints: number;
      maxSpreadPoints: number;
      commissionType: string;
      commissionValue: number;
      digits: number;
      contractSize: number;
      quoteCurrency: string;
    }>;
  }> {
    const group = await prisma.tradingGroup.findFirst({
      where: { tenantId, name: { equals: groupName, mode: 'insensitive' } },
      select: { id: true, name: true, commissionType: true, commissionValue: true, clientSymbolGroupId: true },
    });
    if (!group) throw new BtError(BtErrorCode.VALIDATION, 'trading group not found');
    const symbolSel = { select: { digits: true, contractSize: true, quoteCurrency: true } };
    const mappings = await prisma.tradingGroupSymbolMapping.findMany({
      where: { tradingGroupId: group.id, enabled: true },
      include: { symbol: symbolSel },
      orderBy: [{ sortOrder: 'asc' }, { clientSymbol: 'asc' }],
    });
    const rows = mappings.length
      ? mappings
      : group.clientSymbolGroupId
        ? await prisma.clientSymbolGroupItem.findMany({
            where: { groupId: group.clientSymbolGroupId, enabled: true },
            include: { symbol: symbolSel },
            orderBy: [{ sortOrder: 'asc' }, { clientSymbol: 'asc' }],
          })
        : [];
    return {
      group: group.name,
      commissionType: String(group.commissionType),
      commissionValue: Number(group.commissionValue),
      symbols: rows.map((r) => ({
        symbol: r.clientSymbol,
        lpSymbol: r.lpSymbol,
        pricingMethod: String(r.pricingMethod),
        minSpreadPoints: r.minSpreadPoints,
        maxSpreadPoints: r.maxSpreadPoints,
        commissionType: String(r.commissionType),
        commissionValue: Number(r.commissionValue),
        digits: r.symbol?.digits ?? 5,
        contractSize: Number(r.symbol?.contractSize ?? 100000),
        quoteCurrency: r.symbol?.quoteCurrency ?? 'USD',
      })),
    };
  }

  /** Broker alias symbols from Symbols Groups (XAUUSD.s), never raw LP feed names. */
  async listSymbols(tenantId: string): Promise<Array<{ symbol: string; description: string | null; class: string; enabled: boolean }>> {
    const items = await prisma.clientSymbolGroupItem.findMany({
      where: { enabled: true, group: { tenantId, enabled: true } },
      select: {
        clientSymbol: true,
        lpSymbol: true,
        enabled: true,
        symbol: { select: { class: true, description: true } },
      },
      orderBy: { clientSymbol: 'asc' },
    });
    const source = items.length
      ? items.map((r) => ({
          symbol: r.clientSymbol,
          description: r.symbol?.description ?? r.lpSymbol,
          class: r.symbol?.class ?? 'CUSTOM',
          enabled: r.enabled,
        }))
      : (
          await prisma.tradingGroupSymbolMapping.findMany({
            where: { enabled: true, tradingGroup: { tenantId } },
            select: {
              clientSymbol: true,
              lpSymbol: true,
              enabled: true,
              symbol: { select: { class: true, description: true } },
            },
            orderBy: { clientSymbol: 'asc' },
          })
        ).map((r) => ({
          symbol: r.clientSymbol,
          description: r.symbol?.description ?? r.lpSymbol,
          class: r.symbol?.class ?? 'CUSTOM',
          enabled: r.enabled,
        }));

    const seen = new Set<string>();
    const out: Array<{ symbol: string; description: string | null; class: string; enabled: boolean }> = [];
    for (const r of source) {
      const key = r.symbol.toUpperCase();
      if (!r.symbol || seen.has(key)) continue;
      seen.add(key);
      out.push(r);
    }
    return out;
  }

  private readonly log = new Logger(CrmService.name);

  /** Group by name: an exact match wins, otherwise a case-insensitive match (names are trimmed). */
  private async findGroupByName(tenantId: string, name: string) {
    const exact = await prisma.tradingGroup.findUnique({ where: { tenantId_name: { tenantId, name } } });
    if (exact) return exact;
    const matches = await prisma.tradingGroup.findMany({ where: { tenantId, name: { equals: name, mode: 'insensitive' } }, take: 2 });
    if (matches.length === 1) return matches[0];
    if (matches.length > 1) this.log.warn(`createAccount: group name "${name}" matches several groups ignoring case; none assigned`);
    return null;
  }

  async createAccount(tenantId: string, body: any): Promise<{ accountId: string; login: string }> {
    // Find-or-create the trader user mapped to the CRM user id.
    const passwordHash = body.password ? await bcrypt.hash(String(body.password), 10) : null;
    const portalHash = body.portalPassword
      ? await bcrypt.hash(String(body.portalPassword), 10)
      : passwordHash;
    const investorPasswordHash = body.investorPassword
      ? await bcrypt.hash(String(body.investorPassword), 10)
      : null;

    const groupName = (body.group ?? '').toString().trim();
    const group = groupName ? await this.findGroupByName(tenantId, groupName) : null;
    if (!groupName) {
      this.log.warn(`createAccount: CRM sent no group name for ${String(body.email ?? '')}; account is created WITHOUT a group (no group execution delay / markup / slippage)`);
    } else if (!group) {
      // The account is still created (never assigned to an arbitrary group), but say so: without a
      // group it gets no group execution delay, markup or slippage.
      this.log.warn(`createAccount: no trading group named "${groupName}" for tenant ${tenantId}; account is created WITHOUT a group (CRM group name must match a trading group)`);
    }

    const email = String(body.email ?? '').trim().toLowerCase();
    const existing = await prisma.user.findFirst({
      where: { tenantId, email: { equals: email, mode: 'insensitive' } },
    });
    // Never disable or overwrite login for an already-active trader when CRM
    // attaches a new demo account (signup OTP uses isActive:false).
    let user;
    if (existing) {
      const data: { crmUserId?: string; passwordHash?: string; isActive?: boolean } = {
        crmUserId: body.crmUserId,
      };
      if (!existing.isActive) {
        if (body.isActive === false) data.isActive = false;
        if (portalHash) data.passwordHash = portalHash;
      }
      user = await prisma.user.update({ where: { id: existing.id }, data });
    } else {
      user = await prisma.user.create({
        data: {
          tenantId,
          email,
          crmUserId: body.crmUserId,
          role: 'TRADER',
          firstName: body.name?.split(' ')?.[0],
          lastName: body.name?.split(' ')?.slice(1).join(' '),
          phone: body.phone,
          passwordHash: portalHash,
          isActive: body.isActive !== false,
        },
      });
    }

    const login = await this.nextLogin(tenantId);
    const account = await prisma.account.create({
      data: {
        tenantId,
        userId: user.id,
        login,
        passwordHash,
        investorPasswordHash,
        type: body.type ?? 'STANDARD',
        groupId: group?.id ?? null,
        // Explicit CRM value wins; otherwise inherit the group's defaults.
        currency: body.currency ?? 'USD',
        leverage: body.leverage ?? group?.defaultLeverage ?? 100,
        book: group ? group.defaultBook : undefined,
        isDemo: !!body.isDemo,
        crmAccountId: body.crmAccountId,
      },
    });
    return { accountId: account.id, login: account.login };
  }

  async getAccount(tenantId: string, login: string): Promise<CrmAccountInfo> {
    const a = await prisma.account.findFirst({ where: { tenantId, login }, include: { user: true } });
    if (!a) throw new BtError(BtErrorCode.VALIDATION, 'account not found');
    return this.toInfo(a);
  }

  async batch(tenantId: string, logins: string[]): Promise<Record<string, CrmAccountInfo>> {
    const accts = await prisma.account.findMany({ where: { tenantId, login: { in: logins } } });
    const out: Record<string, CrmAccountInfo> = {};
    for (const a of accts) out[a.login] = this.toInfo(a);
    return out;
  }

  async positions(tenantId: string, login: string): Promise<CrmPosition[]> {
    const acct = await prisma.account.findFirst({ where: { tenantId, login } });
    if (!acct) return [];
    const pos = await prisma.position.findMany({
      where: { tenantId, accountId: acct.id, status: 'OPEN' },
      include: { symbol: true },
    });
    // Value at live prices. This used to report currentPrice = openPrice and
    // profit = Position.profit — a column with no writer for open rows — so the
    // CRM showed every open position as breakeven with no price movement, and
    // any statement or risk view built on this endpoint was wrong.
    const prices = this.engineProvider.prices;
    return pos.map((p) => {
      // Closing side: a BUY exits at bid, a SELL at ask.
      const live =
        p.side === 'BUY'
          ? prices.sellPrice(tenantId, p.symbol.symbol)
          : prices.buyPrice(tenantId, p.symbol.symbol);
      const currentPrice = live ?? num(p.openPrice);
      const spec = {
        digits: p.symbol.digits,
        pipSize: num(p.symbol.pipSize),
        contractSize: num(p.symbol.contractSize),
        marginRate: num(p.symbol.marginRate),
        quoteCurrency: p.symbol.quoteCurrency,
        baseCurrency: p.symbol.baseCurrency,
      };
      const conv = resolveFxFactor(acct.currency, p.symbol.quoteCurrency, (s) => {
        const b = prices.buyPrice(tenantId, s);
        const a = prices.sellPrice(tenantId, s);
        if (b != null && a != null) return (b + a) / 2;
        return b ?? a ?? null;
      });
      const profit =
        live == null
          ? // No quote: fall back to the cached column rather than reporting a
            // fabricated zero. It is refreshed by the engine every couple of
            // seconds while ticks flow, so it is the best available answer.
            num(p.profit)
          : positionProfit(
              p.side as 'BUY' | 'SELL',
              num(p.volume),
              num(p.openPrice),
              currentPrice,
              spec,
              conv ?? 1,
            ) +
            num(p.swap) +
            num(p.commission);
      return {
        positionId: p.id,
        login,
        symbol: p.symbol.symbol,
        side: p.side as 'BUY' | 'SELL',
        volume: num(p.volume),
        openPrice: num(p.openPrice),
        currentPrice,
        slPrice: p.slPrice ? num(p.slPrice) : undefined,
        tpPrice: p.tpPrice ? num(p.tpPrice) : undefined,
        swap: num(p.swap),
        // What was debited at open plus anything still to be realized at close. `profit` above uses
        // only the latter: the former is already inside the balance.
        commission: totalCommission(p),
        profit,
        openedAt: p.openedAt.toISOString(),
      };
    });
  }

  async deals(tenantId: string, login: string, from: string, to: string): Promise<CrmDeal[]> {
    const acct = await prisma.account.findFirst({ where: { tenantId, login } });
    if (!acct) return [];
    const deals = await prisma.deal.findMany({
      where: { tenantId, accountId: acct.id, createdAt: { gte: new Date(from), lte: new Date(to) } },
      orderBy: { createdAt: 'desc' },
      take: 1000,
    });
    return deals.map((d) => ({
      dealId: d.id,
      login,
      positionId: d.positionId ?? undefined,
      type: d.type,
      side: (d.side ?? undefined) as any,
      volume: d.volume ? num(d.volume) : undefined,
      price: d.price ? num(d.price) : undefined,
      profit: num(d.profit),
      swap: num(d.swap),
      commission: num(d.commission),
      balanceAfter: num(d.balanceAfter),
      comment: d.comment ?? undefined,
      externalRef: d.externalRef ?? undefined,
      createdAt: d.createdAt.toISOString(),
    }));
  }

  async balanceOp(tenantId: string, login: string, body: any) {
    return this.fin.adjust({
      tenantId,
      login,
      type: body.type,
      amount: body.amount,
      comment: body.comment,
      externalRef: body.externalRef,
      reservationRef: body.reservationRef,
      performedBy: 'crm:service',
    });
  }

  async reserveWithdrawal(tenantId: string, login: string, body: any) {
    return this.fin.reserveWithdrawal({
      tenantId,
      login,
      amount: Number(body?.amount),
      externalRef: body?.externalRef,
      comment: typeof body?.comment === 'string' ? body.comment : undefined,
    });
  }

  async releaseWithdrawal(tenantId: string, login: string, body: any) {
    return this.fin.releaseWithdrawal({ tenantId, login, externalRef: body?.externalRef });
  }

  async updateAccount(tenantId: string, login: string, body: any) {
    const acct = await prisma.account.findFirst({ where: { tenantId, login } });
    if (!acct) throw new BtError(BtErrorCode.VALIDATION, 'account not found');
    const data: any = {};
    if (body.leverage != null) data.leverage = body.leverage;
    if (body.enableTrading === true) data.status = 'ACTIVE';
    if (body.enableTrading === false) data.status = 'TRADING_DISABLED';
    if (body.status) data.status = body.status;
    await prisma.account.update({ where: { id: acct.id }, data });
    return { ok: true };
  }

  async stats(tenantId: string, login: string): Promise<CrmTradingStats> {
    const acct = await prisma.account.findFirst({ where: { tenantId, login } });
    if (!acct) throw new BtError(BtErrorCode.VALIDATION, 'account not found');
    const [deals, openCount, closedAgg, lastTrade] = await Promise.all([
      prisma.deal.groupBy({ by: ['type'], where: { tenantId, accountId: acct.id }, _sum: { profit: true } }),
      prisma.position.count({ where: { tenantId, accountId: acct.id, status: 'OPEN' } }),
      prisma.position.aggregate({
        where: { tenantId, accountId: acct.id, status: 'CLOSED' },
        _sum: { profit: true, volume: true },
        _count: true,
      }),
      prisma.deal.findFirst({ where: { tenantId, accountId: acct.id, type: { in: ['OPEN', 'CLOSE'] } }, orderBy: { createdAt: 'desc' } }),
    ]);
    const sumBy = (t: string) => num(deals.find((d) => d.type === t)?._sum.profit);
    const wins = await prisma.position.count({ where: { tenantId, accountId: acct.id, status: 'CLOSED', profit: { gt: 0 } } });
    const totalClosed = closedAgg._count || 0;
    return {
      login,
      totalDeposits: Math.abs(sumByDeal(deals, 'DEPOSIT')),
      totalWithdrawals: Math.abs(sumByDeal(deals, 'WITHDRAWAL')),
      totalBonus: Math.abs(sumByDeal(deals, 'BONUS')),
      totalDividend: Math.abs(sumByDeal(deals, 'DIVIDEND')),
      closedPL: num(closedAgg._sum.profit),
      totalTrades: totalClosed,
      openPositions: openCount,
      volumeLots: num(closedAgg._sum.volume),
      winRate: totalClosed ? wins / totalClosed : 0,
      lastTradeAt: lastTrade?.createdAt.toISOString(),
    };
    void sumBy;
  }

  async changePassword(tenantId: string, login: string, newPassword: string, type: 'MAIN' | 'INVESTOR') {
    const acct = await prisma.account.findFirst({ where: { tenantId, login }, select: { id: true, userId: true } });
    if (!acct) throw new BtError(BtErrorCode.VALIDATION, 'account not found');
    const hash = await bcrypt.hash(newPassword, 10);
    // MAIN password is the trading login password (account-number login).
    // INVESTOR (read-only, spec #3B) grants a view-only session when used.
    if (type === 'MAIN') {
      await prisma.account.update({ where: { id: acct.id }, data: { passwordHash: hash } });
      await prisma.user.update({ where: { id: acct.userId }, data: { passwordHash: hash } });
    } else if (type === 'INVESTOR') {
      await prisma.account.update({ where: { id: acct.id }, data: { investorPasswordHash: hash } });
    }
    return { ok: true };
  }

  async setUserCredentials(tenantId: string, body: any) {
    const email = String(body.email ?? '').trim().toLowerCase();
    if (!email) throw new BtError(BtErrorCode.VALIDATION, 'email is required');
    const findUser = () =>
      prisma.user.findFirst({ where: { tenantId, email: { equals: email, mode: 'insensitive' } } });
    const data: { passwordHash?: string; isActive?: boolean } = {};
    if (body.newPassword) data.passwordHash = await bcrypt.hash(String(body.newPassword), 10);
    if (typeof body.isActive === 'boolean') data.isActive = body.isActive;

    let user = await findUser();
    if (!user) {
      // The email login is the client's trading identity, independent of any trading
      // account: create it when the CRM sets a password (signup verify, password reset).
      if (!data.passwordHash) throw new BtError(BtErrorCode.VALIDATION, 'user not found');
      const name = String(body.name ?? '').trim();
      try {
        await prisma.user.create({
          data: {
            tenantId,
            email,
            crmUserId: body.crmUserId != null ? String(body.crmUserId) : undefined,
            role: 'TRADER',
            firstName: name ? name.split(' ')[0] : undefined,
            lastName: name ? name.split(' ').slice(1).join(' ') || undefined : undefined,
            phone: body.phone || undefined,
            passwordHash: data.passwordHash,
            isActive: data.isActive !== false,
          },
        });
        return { ok: true, created: true };
      } catch (e: any) {
        // Created concurrently (e.g. by createAccount): fall through and update it.
        if (String(e?.code) !== 'P2002') throw e;
        user = await findUser();
        if (!user) throw e;
      }
    }
    if (!Object.keys(data).length) return { ok: true };
    await prisma.user.update({ where: { id: user.id }, data });
    if (data.isActive === false) {
      // Disabled in the CRM: end every live session now, so the apps drop to sign-in on their next
      // refresh instead of keeping a persistent session.
      await prisma.session.updateMany({ where: { userId: user.id, revokedAt: null }, data: { revokedAt: new Date() } });
    }
    return { ok: true };
  }

  private toInfo(a: any): CrmAccountInfo {
    return {
      accountId: a.id,
      login: a.login,
      crmUserId: a.crmUserId ?? undefined,
      currency: a.currency,
      leverage: a.leverage,
      status: a.status,
      enabled: a.status === 'ACTIVE',
      balance: num(a.balance),
      credit: num(a.credit),
      equity: num(a.equity),
      margin: num(a.margin),
      freeMargin: num(a.freeMargin),
      marginLevel: num(a.marginLevel),
      floatingPL: num(a.floatingPL),
      reservedWithdraw: num(a.reservedWithdraw),
      bonus: num(a.credit),
      dividend: 0,
    };
  }

  /** Sequential per-tenant login starting at 500000. */
  private async nextLogin(tenantId: string): Promise<string> {
    const last = await prisma.account.findFirst({
      where: { tenantId },
      orderBy: { login: 'desc' },
      select: { login: true },
    });
    const n = last ? parseInt(last.login, 10) + 1 : 500001;
    return String(n);
  }
}

function sumByDeal(groups: { type: string; _sum: { profit: any } }[], type: string): number {
  return Number(groups.find((g) => g.type === type)?._sum.profit ?? 0);
}
