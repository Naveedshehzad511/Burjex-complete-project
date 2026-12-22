import { Injectable, UnauthorizedException, BadRequestException, HttpException, HttpStatus } from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import * as bcrypt from 'bcryptjs';
import * as crypto from 'crypto';
import Redis from 'ioredis';
import { prisma } from '@btrader/db';
import { ttlWrap } from '../../common/ttl-cache';

const ACCOUNT_DISABLED = 'Your account has been disabled. Please contact our support team or message us on live chat.';

const redis = new Redis(process.env.REDIS_URL ?? 'redis://localhost:6380');

/**
 * Staff (every role but TRADER, e.g. the Trading Admin) is locked for an hour after 3 wrong passwords in a row: no
 * sign-in at all in that hour, not even with the right password, from any IP. A successful sign-in clears the count.
 * Kept in Redis so every gateway instance sees it. Traders keep only the per-IP throttle.
 */
export const STAFF_MAX_FAILS = 3;
export const STAFF_LOCK_SEC = 3600;

async function staffLockLeftSec(userId: string): Promise<number> {
  const ttl = await redis.ttl(`stafflock:${userId}`).catch(() => -2);
  return ttl > 0 ? ttl : 0;
}

async function staffWrongPassword(userId: string): Promise<void> {
  const key = `stafffail:${userId}`;
  const n = await redis.incr(key).catch(() => 0);
  if (n === 1) await redis.expire(key, STAFF_LOCK_SEC).catch(() => undefined);
  if (n >= STAFF_MAX_FAILS) {
    await redis.set(`stafflock:${userId}`, '1', 'EX', STAFF_LOCK_SEC).catch(() => undefined);
    await redis.del(key).catch(() => undefined);
  }
}

function staffLockedError(sec: number): HttpException {
  const min = Math.max(1, Math.ceil(sec / 60));
  return new HttpException(
    `This account is locked after ${STAFF_MAX_FAILS} wrong passwords. Try again in ${min} minute${min === 1 ? '' : 's'}.`,
    HttpStatus.TOO_MANY_REQUESTS,
  );
}
const OWNED_ACCTS_TTL_SEC = 86400;

async function publishOwnedAccounts(userId: string, ids: string[]) {
  try {
    await redis.set(`jwtaccts:${userId}`, JSON.stringify(ids), 'EX', OWNED_ACCTS_TTL_SEC);
  } catch {
    // WS can still authorize from a leftover Redis key or a scoped `acct` claim.
  }
}

function genDemoPassword(): string {
  return crypto.randomBytes(9).toString('base64').replace(/[^a-zA-Z0-9]/g, '').slice(0, 8) + '9x';
}

/** bcrypt only for bcrypt hashes — never burn CPU comparing a sha256 hex as $2a$. */
async function passwordMatches(hash: string | null | undefined, password: string): Promise<boolean> {
  if (!hash) return false;
  if (hash.startsWith('$2a$') || hash.startsWith('$2b$') || hash.startsWith('$2y$')) {
    return bcrypt.compare(password, hash).catch(() => false);
  }
  return crypto.createHash('sha256').update(password).digest('hex') === hash;
}

@Injectable()
export class AuthService {
  constructor(private readonly jwt: JwtService) {}

  /** One UPDATE per user per minute — 500 concurrent logins must not serialize on one row. */
  private lastLoginTouch = new Map<string, number>();

  private touchLastLogin(userId: string) {
    const now = Date.now();
    const prev = this.lastLoginTouch.get(userId) ?? 0;
    if (now - prev < 60_000) return;
    this.lastLoginTouch.set(userId, now);
    void prisma.user
      .update({ where: { id: userId }, data: { lastLoginAt: new Date() } })
      .catch(() => undefined);
  }

  /**
   * Self-serve demo signup (lead generation). Captures the prospect's full
   * contact details (name, email, phone), creates — or reuses, for a returning
   * email — the lead user, opens a virtual DEMO account, and auto-logs-in scoped
   * to that account. All details are stored on the user/account and surface in
   * the admin Demo Accounts page.
   */
  async registerDemo(tenantId: string | null, body: any, ip?: string, ua?: string) {
    if (!tenantId) throw new BadRequestException('unknown broker');
    const email = String(body.email ?? '').trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) throw new BadRequestException('a valid email is required');
    const firstName = String(body.firstName ?? '').trim() || null;
    const lastName = String(body.lastName ?? '').trim() || null;
    const phone = String(body.phone ?? '').trim() || null;
    const password = body.password && String(body.password).length >= 6 ? String(body.password) : genDemoPassword();
    const passwordHash = await bcrypt.hash(password, 10);

    // Find-or-create the lead user (email is unique per tenant).
    let user = await prisma.user.findFirst({ where: { email, tenantId } });
    if (!user) {
      user = await prisma.user.create({
        data: { tenantId, email, role: 'TRADER', firstName, lastName, phone, passwordHash, isActive: true },
      });
    } else {
      // Returning lead: backfill any contact details we didn't have. Keep their
      // existing password (don't overwrite an established login).
      await prisma.user.update({
        where: { id: user.id },
        data: { firstName: user.firstName ?? firstName, lastName: user.lastName ?? lastName, phone: user.phone ?? phone },
      });
      if (!user.isActive) throw new UnauthorizedException(ACCOUNT_DISABLED);
    }

    // Open the virtual demo account (B-book, real prices).
    const currency = String(body.currency ?? 'USD').toUpperCase().slice(0, 8) || 'USD';
    const leverage = Math.min(Math.max(parseInt(String(body.leverage ?? 100), 10) || 100, 1), 3000);
    const balance = Math.min(Math.max(Number(body.balance) || 0, 0), 1e12);
    const last = await prisma.account.findFirst({ where: { tenantId }, orderBy: { login: 'desc' } });
    const login = String(last ? parseInt(last.login, 10) + 1 : 500001);
    const account = await prisma.account.create({
      data: { tenantId, userId: user.id, login, type: 'DEMO', isDemo: true, book: 'B', currency, leverage, balance, passwordHash },
    });
    if (balance > 0) {
      await prisma.balanceAdjustment.create({
        data: { tenantId, accountId: account.id, type: 'DEPOSIT', amount: balance, currency, comment: 'Demo funding', performedBy: user.id },
      }).catch(() => undefined);
    }

    const tokens = await this.issue(user, ip, ua, account.id);
    return { ...tokens, accountId: account.id, login: account.login, password };
  }

  private async accessToken(
    user: { id: string; role: string; tenantId: string | null },
    acctScope?: string | null,
    readonly = false,
  ) {
    // Do not embed the full account-id list in the JWT. Hundreds of accounts
    // made Authorization ~50KB and Node returned HTTP 431 on Quotes.
    // Scoped account-number/investor logins still carry `acct`. WS authorizes
    // unscoped traders from Redis `jwtaccts:{userId}` (and old `accts` claims).
    const accts = acctScope
      ? [acctScope]
      : (
          await ttlWrap(`accts:${user.id}`, 5_000, () =>
            prisma.account.findMany({ where: { userId: user.id }, select: { id: true } }),
          )
        ).map((a) => a.id);
    await publishOwnedAccounts(user.id, accts);
    return this.jwt.sign(
      {
        sub: user.id,
        role: user.role,
        tenantId: user.tenantId,
        ...(acctScope ? { acct: acctScope } : {}),
        ...(readonly ? { ro: true } : {}),
      },
      { secret: process.env.JWT_SECRET, expiresIn: process.env.JWT_EXPIRES_IN ?? '15m' },
    );
  }

  private refreshToken(user: { id: string }, acctScope?: string | null, readonly = false) {
    return this.jwt.sign(
      {
        sub: user.id,
        typ: 'refresh',
        jti: crypto.randomUUID(),
        ...(acctScope ? { acct: acctScope } : {}),
        // Carry read-only across refreshes so a re-issued access token stays read-only.
        ...(readonly ? { ro: true } : {}),
      },
      // Sessions are persistent by design: a signed-in client/admin stays logged
      // in until they sign out, or the account is disabled/deleted by an admin
      // (enforced in refresh()). Default the refresh token to ~10 years so time
      // alone never logs anyone out. Override via JWT_REFRESH_EXPIRES_IN.
      { secret: process.env.JWT_REFRESH_SECRET, expiresIn: process.env.JWT_REFRESH_EXPIRES_IN ?? '3650d' },
    );
  }

  /** Far-future session expiry (~10y). Sessions end via logout/revoke, not time. */
  private sessionExpiry() {
    return new Date(Date.now() + 3650 * 24 * 3600 * 1000);
  }

  async login(tenantId: string | null, email: string, password: string, ip?: string, ua?: string) {
    const normalizedEmail = String(email ?? '').trim().toLowerCase();
    let user = await prisma.user.findFirst({
      where: {
        tenantId: tenantId ?? null,
        email: { equals: normalizedEmail, mode: 'insensitive' },
      },
    });
    // Global super-admins aren't bound to a tenant. The admin app pins a tenant
    // header (X-BT-Tenant), so a tenant-scoped lookup never finds them — fall
    // back to a tenant-less SUPER_ADMIN with this email so they can sign in
    // through any tenant's admin console.
    if (!user && tenantId) {
      user = await prisma.user.findFirst({
        where: { email: normalizedEmail, tenantId: null, role: 'SUPER_ADMIN' },
      });
    }
    if (!user || !user.passwordHash) throw new UnauthorizedException('invalid credentials');

    const staff = user.role !== 'TRADER';
    if (staff) {
      const left = await staffLockLeftSec(user.id);
      if (left > 0) throw staffLockedError(left);
    }
    const ok = await passwordMatches(user.passwordHash, password);
    if (!ok) {
      if (staff) await staffWrongPassword(user.id);
      throw new UnauthorizedException('invalid credentials');
    }
    if (!user.isActive) throw new UnauthorizedException(ACCOUNT_DISABLED);
    if (staff) await redis.del(`stafffail:${user.id}`).catch(() => undefined);

    return this.issue(user, ip, ua);
  }

  /**
   * MT5-style login by trading account NUMBER + password. Resolves the account,
   * verifies its MAIN password, issues tokens for the account's user, and
   * returns the accountId so the app sets it active.
   */
  async loginByAccount(tenantId: string | null, login: string, password: string, ip?: string, ua?: string) {
    const account = await prisma.account.findFirst({
      where: { login, tenantId: tenantId ?? undefined },
      include: { user: true },
    });
    if (!account) throw new UnauthorizedException('invalid credentials');
    // Prefer the per-account password; fall back to the user password for
    // accounts provisioned before per-account passwords existed.
    const mainHash = account.passwordHash ?? account.user.passwordHash;
    // #3B: the investor password grants a READ-ONLY session. Check the main
    // password first (so an account where investor == main stays full-access,
    // the legacy default), then the investor password. Only a distinct investor
    // password that matches yields a read-only session.
    const matches = (h: string | null | undefined) => passwordMatches(h, password);
    let readonly = false;
    if (await matches(mainHash)) {
      readonly = false;
    } else if (await matches(account.investorPasswordHash)) {
      readonly = true;
    } else {
      throw new UnauthorizedException('invalid credentials');
    }
    if (account.status === 'ARCHIVED' || !account.user.isActive) throw new UnauthorizedException(ACCOUNT_DISABLED);

    const tokens = await this.issue(account.user, ip, ua, account.id, readonly);
    // Summary for the app's saved "managed accounts" list (name, number, balance, investor flag).
    // Tokens, not the password, are what the app persists to re-open the account later.
    const holderName = [account.user.firstName, account.user.lastName].filter(Boolean).join(' ').trim();
    return {
      ...tokens,
      accountId: account.id,
      login: account.login,
      holderName: holderName || account.user.email,
      balance: Number(account.balance),
      isDemo: account.isDemo,
    };
  }

  private async issue(
    user: { id: string; role: string; tenantId: string | null },
    ip?: string,
    ua?: string,
    acctScope?: string | null,
    readonly = false,
  ) {
    const access = await this.accessToken(user, acctScope, readonly);
    const refresh = this.refreshToken(user, acctScope, readonly);
    const refreshHash = crypto.createHash('sha256').update(refresh).digest('hex');
    const expiresAt = this.sessionExpiry();
    await prisma.session.create({
      data: { userId: user.id, tenantId: user.tenantId, refreshHash, ip, userAgent: ua, expiresAt },
    });
    this.touchLastLogin(user.id);
    // `readonly` lets the client hide trade controls for an investor session;
    // the server enforces it regardless (JwtAuthGuard + @ForbidReadOnly).
    return { accessToken: access, refreshToken: refresh, role: user.role, readonly };
  }

  async refresh(refreshToken: string) {
    let claims: any;
    try {
      claims = this.jwt.verify(refreshToken, { secret: process.env.JWT_REFRESH_SECRET });
    } catch {
      throw new UnauthorizedException('invalid refresh token');
    }
    const hash = crypto.createHash('sha256').update(refreshToken).digest('hex');
    const session = await prisma.session.findFirst({
      where: { refreshHash: hash, userId: claims.sub, revokedAt: null },
    });
    if (!session || session.expiresAt < new Date()) throw new UnauthorizedException('session expired');

    // The session only ends via explicit sign-out, admin revoke, or the account
    // being disabled/deleted — enforce the last two here so they take effect on
    // the next refresh. A deleted user cascades its sessions away (so `session`
    // would already be null), but guard anyway and return 401 (not 500).
    const user = await prisma.user.findUnique({ where: { id: claims.sub } });
    if (!user) throw new UnauthorizedException('account removed');
    if (!user.isActive) {
      await prisma.session.update({ where: { id: session.id }, data: { revokedAt: new Date() } });
      throw new UnauthorizedException(ACCOUNT_DISABLED);
    }
    // Non-rotating: issue a fresh access token but KEEP the same refresh token /
    // session. Rotating here stranded apps that refreshed in memory then were
    // killed before persisting the new refresh token. The session is persistent
    // (~10y) and ends only via logout/force-logout/disable/delete.
    // Preserve the account scope from the refresh token so a by-account session
    // stays pinned to its one account across refreshes.
    return {
      accessToken: await this.accessToken(user, claims.acct ?? null, claims.ro === true),
      refreshToken,
      role: user.role,
      readonly: claims.ro === true,
    };
  }

  /** Force-logout: revoke all of a user's sessions (admin action). */
  async forceLogout(userId: string) {
    await prisma.session.updateMany({
      where: { userId, revokedAt: null },
      data: { revokedAt: new Date() },
    });
    return { ok: true };
  }

  async logout(refreshToken: string) {
    const hash = crypto.createHash('sha256').update(refreshToken).digest('hex');
    await prisma.session.updateMany({ where: { refreshHash: hash }, data: { revokedAt: new Date() } });
    return { ok: true };
  }
}
