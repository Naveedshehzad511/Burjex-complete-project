import { BadRequestException, Body, Controller, Delete, ForbiddenException, HttpCode, Post, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiOperation, ApiTags } from '@nestjs/swagger';
import Redis from 'ioredis';
import { prisma } from '@btrader/db';
import { JwtAuthGuard } from '../../common/jwt.guard';
import { CurrentTenant, CurrentUser } from '../../common/decorators';

const STAFF_ROLES = new Set(['SUPER_ADMIN', 'TENANT_ADMIN', 'TENANT_STAFF', 'SERVICE']);

/** Same key and lifetime as the trading-engine sweep (apps/trading-engine/src/live-activity.logic.ts): keep in step. */
const LA_TTL_SEC = 8 * 3600;
const laKey = (tenantId: string, accountId: string, token: string) => `bt:la:${tenantId}:${accountId}:${token}`;
const validToken = (t: unknown): t is string => typeof t === 'string' && /^[0-9a-fA-F]{32,256}$/.test(t);

/**
 * iPhone Live Activity (P/L in the Dynamic Island and on the Lock Screen). The app registers the activity's push
 * token while trades are open; the trading-engine worker then pushes the P/L to it every few seconds and ends it when
 * no trade is left. Read only: nothing here touches a balance, position or order. A read-only (investor) session may
 * use it too, it only shows figures.
 */
@ApiTags('live-activity')
@ApiBearerAuth()
@UseGuards(JwtAuthGuard)
@Controller('live-activity')
export class LiveActivityController {
  private readonly redis = new Redis(process.env.REDIS_URL ?? 'redis://localhost:6380');

  /** A trader only reaches their own account; staff keep tenant scope (as for trading and alerts). */
  private async assertAccountAccess(tenantId: string, u: any, accountId: string): Promise<void> {
    if (!accountId || typeof accountId !== 'string') throw new ForbiddenException('account required');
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

  @Post()
  @HttpCode(200)
  @ApiOperation({ summary: 'Register a Live Activity push token for an account (lives 8 hours)' })
  async register(@CurrentTenant() t: any, @CurrentUser() u: any, @Body() body: any) {
    const accountId = String(body?.accountId ?? '');
    const token = body?.token;
    if (!validToken(token)) throw new BadRequestException('invalid token');
    await this.assertAccountAccess(t.id, u, accountId);
    await this.redis.set(laKey(t.id, accountId, token.toLowerCase()), '1', 'EX', LA_TTL_SEC);
    return { ok: true };
  }

  @Delete()
  @HttpCode(200)
  @ApiOperation({ summary: 'Forget a Live Activity push token (the app ended the activity)' })
  async remove(@CurrentTenant() t: any, @CurrentUser() u: any, @Body() body: any) {
    const accountId = String(body?.accountId ?? '');
    const token = body?.token;
    if (!validToken(token)) throw new BadRequestException('invalid token');
    await this.assertAccountAccess(t.id, u, accountId);
    await this.redis.del(laKey(t.id, accountId, token.toLowerCase()));
    return { ok: true };
  }
}
