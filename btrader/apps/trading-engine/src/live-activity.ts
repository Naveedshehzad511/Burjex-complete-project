// ============================================================================
//  iPhone Live Activity sweep: every few seconds, for each phone that showed a
//  Live Activity (registered through the gateway, POST /v1/live-activity), read
//  the account's open positions and push the P/L to Apple (APNs). When the
//  account has no open position left, the activity is ended.
//
//  Read only: it never changes a balance, position or order. Off until the APNs
//  key is set:
//    APNS_KEY_P8_BASE64   the .p8 key from Apple Developer > Keys, base64-encoded
//    APNS_KEY_ID          its Key ID (10 characters)
//    APNS_TEAM_ID         default 549WP6843N (Burjex Prime Ltd)
//    APNS_BUNDLE_ID       default com.burjexprime.mobile
//    APNS_HOST            default api.push.apple.com (TestFlight and App Store builds)
//    LIVE_ACTIVITY_INTERVAL_MS  default 3000 (lowest 2000)
// ============================================================================

import * as crypto from 'crypto';
import * as http2 from 'http2';
import type Redis from 'ioredis';
import { prisma } from '@btrader/db';
import { buildLaState, laApnsBody, laPriority, laShouldSend, LA_PREFIX, parseLaKey, type LaPosition } from './live-activity.logic';

const KEY_B64 = process.env.APNS_KEY_P8_BASE64 ?? '';
const KEY_ID = (process.env.APNS_KEY_ID ?? '').trim();
const TEAM_ID = (process.env.APNS_TEAM_ID ?? '549WP6843N').trim();
const BUNDLE_ID = (process.env.APNS_BUNDLE_ID ?? 'com.burjexprime.mobile').trim();
const APNS_HOST = (process.env.APNS_HOST ?? 'api.push.apple.com').trim();
export const LA_INTERVAL_MS = Math.max(2000, Number(process.env.LIVE_ACTIVITY_INTERVAL_MS ?? 3000) || 3000);

export function liveActivityEnabled(): boolean {
  return KEY_B64.trim().length > 0 && KEY_ID.length > 0;
}

// ---- APNs authentication (ES256 JWT, renewed every 50 minutes; Apple accepts one up to an hour old) -------------
let jwt: { token: string; at: number } | null = null;

function apnsJwt(): string {
  const now = Date.now();
  if (jwt && now - jwt.at < 50 * 60_000) return jwt.token;
  const pem = Buffer.from(KEY_B64.trim(), 'base64').toString('utf8');
  const b64url = (o: object) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const unsigned = `${b64url({ alg: 'ES256', kid: KEY_ID })}.${b64url({ iss: TEAM_ID, iat: Math.floor(now / 1000) })}`;
  const sig = crypto.sign('sha256', Buffer.from(unsigned), { key: pem, dsaEncoding: 'ieee-p1363' });
  jwt = { token: `${unsigned}.${sig.toString('base64url')}`, at: now };
  return jwt.token;
}

// ---- One HTTP/2 connection to APNs, opened again when it drops ---------------------------------------------------
let session: http2.ClientHttp2Session | null = null;

function apnsSession(): http2.ClientHttp2Session {
  if (session && !session.closed && !session.destroyed) return session;
  const s = http2.connect(`https://${APNS_HOST}`);
  s.on('error', (e) => console.error('[live-activity] APNs connection', e?.message));
  s.on('close', () => {
    if (session === s) session = null;
  });
  s.on('goaway', () => {
    if (session === s) session = null;
  });
  session = s;
  return s;
}

/** POSTs one push; answers Apple's status and reason ("BadDeviceToken", ...). */
function apnsSend(token: string, body: object, priority: 5 | 10): Promise<{ status: number; reason: string }> {
  return new Promise((resolve) => {
    let req: http2.ClientHttp2Stream;
    try {
      req = apnsSession().request({
        ':method': 'POST',
        ':path': `/3/device/${token}`,
        authorization: `bearer ${apnsJwt()}`,
        'apns-topic': `${BUNDLE_ID}.push-type.liveactivity`,
        'apns-push-type': 'liveactivity',
        'apns-priority': String(priority),
        'content-type': 'application/json',
      });
    } catch (e: any) {
      resolve({ status: 0, reason: String(e?.message ?? e) });
      return;
    }
    let status = 0;
    let data = '';
    const timer = setTimeout(() => {
      req.close(http2.constants.NGHTTP2_CANCEL);
      resolve({ status: 0, reason: 'timeout' });
    }, 10_000);
    req.on('response', (h) => {
      status = Number(h[':status'] ?? 0);
    });
    req.setEncoding('utf8');
    req.on('data', (c) => (data += c));
    req.on('end', () => {
      clearTimeout(timer);
      let reason = '';
      try {
        reason = data ? String(JSON.parse(data)?.reason ?? '') : '';
      } catch {}
      resolve({ status, reason });
    });
    req.on('error', (e) => {
      clearTimeout(timer);
      resolve({ status: 0, reason: String(e?.message ?? e) });
    });
    req.end(JSON.stringify(body));
  });
}

// ---- The sweep ----------------------------------------------------------------------------------------------------
const lastSent = new Map<string, { pl: number; at: number }>();
/** When each activity last got a priority-10 push (see laPriority). */
const lastHigh = new Map<string, number>();

async function registeredKeys(redis: Redis): Promise<string[]> {
  const out: string[] = [];
  let cursor = '0';
  do {
    const [next, keys] = await redis.scan(cursor, 'MATCH', `${LA_PREFIX}*`, 'COUNT', 500);
    cursor = next;
    out.push(...keys);
  } while (cursor !== '0' && out.length < 20_000);
  return out;
}

const num = (v: unknown) => {
  const n = Number(v ?? 0);
  return Number.isFinite(n) ? n : 0;
};

export async function liveActivitySweep(redis: Redis): Promise<void> {
  if (!liveActivityEnabled()) return;
  const regs = (await registeredKeys(redis))
    .map((key) => ({ key, ...parseLaKey(key)! }))
    .filter((r) => r.token);
  const live = new Set(regs.map((r) => r.key));
  for (const k of lastSent.keys()) if (!live.has(k)) lastSent.delete(k);
  for (const k of lastHigh.keys()) if (!live.has(k)) lastHigh.delete(k);
  if (regs.length === 0) return;

  const accountIds = [...new Set(regs.map((r) => r.accountId))];
  const [accounts, positions] = await Promise.all([
    prisma.account.findMany({
      where: { id: { in: accountIds } },
      select: { id: true, tenantId: true, balance: true, credit: true, currency: true },
    }),
    prisma.position.findMany({
      where: { accountId: { in: accountIds }, status: 'OPEN' },
      select: { accountId: true, side: true, volume: true, profit: true, symbol: { select: { symbol: true } } },
    }),
  ]);
  const accById = new Map(accounts.map((a) => [a.id, a]));
  const posByAcc = new Map<string, LaPosition[]>();
  for (const p of positions) {
    const list = posByAcc.get(p.accountId) ?? [];
    list.push({ symbol: p.symbol?.symbol ?? '', side: String(p.side), volume: num(p.volume), profit: num(p.profit) });
    posByAcc.set(p.accountId, list);
  }

  const now = Date.now();
  const nowSec = Math.floor(now / 1000);
  await Promise.all(
    regs.map(async (r) => {
      const acc = accById.get(r.accountId);
      if (!acc || acc.tenantId !== r.tenantId) {
        await redis.del(r.key);
        return;
      }
      const open = posByAcc.get(r.accountId) ?? [];
      const state = buildLaState(num(acc.balance), num(acc.credit), acc.currency, open);
      const ending = open.length === 0;
      // A little under the sweep's own interval: the timer and the DB reads jitter, and with exactly the interval every
      // other sweep was skipped (an update every 6 s instead of 3).
      if (!ending && !laShouldSend(lastSent.get(r.key), state.pl, now, LA_INTERVAL_MS - 500)) return;
      const priority = laPriority(lastHigh.get(r.key), now, ending);
      const res = await apnsSend(r.token, laApnsBody(state, ending ? 'end' : 'update', nowSec), priority);
      if (res.status === 200) {
        lastSent.set(r.key, { pl: state.pl, at: now });
        if (priority === 10) lastHigh.set(r.key, now);
        if (ending) await redis.del(r.key);
        return;
      }
      // The phone ended the activity, or the token is not valid any more: forget it.
      if (res.status === 410 || (res.status === 400 && /BadDeviceToken|DeviceTokenNotForTopic/.test(res.reason))) {
        await redis.del(r.key);
        lastSent.delete(r.key);
        lastHigh.delete(r.key);
        return;
      }
      if (res.status === 403 && /ExpiredProviderToken/.test(res.reason)) jwt = null;
      console.warn(`[live-activity] APNs ${res.status} ${res.reason} (account ${r.accountId})`);
    }),
  );
}
