import { Injectable } from '@nestjs/common';
import { prisma } from '@btrader/db';
import { ttlWrap } from '../../common/ttl-cache';
import { sentimentFrom, SymbolSentiment } from './sentiment.logic';

/** One read per tenant per minute, however many clients ask: a read-only aggregate of open positions. */
const SENTIMENT_TTL_MS = 60_000;

@Injectable()
export class SentimentService {
  async forTenant(tenantId: string): Promise<{ asOf: number; items: SymbolSentiment[] }> {
    // Switched off by the owner: the apps show no "Clients x% buy" line. SENTIMENT_ENABLED=true turns it back on.
    if (process.env.SENTIMENT_ENABLED !== 'true') return { asOf: Date.now(), items: [] };
    return ttlWrap(`sentiment:${tenantId}`, SENTIMENT_TTL_MS, async () => {
      const grouped = await prisma.position.groupBy({
        by: ['symbolId', 'side', 'accountId'],
        where: { tenantId, status: 'OPEN', account: { isDemo: false } },
        _sum: { volume: true },
      });
      if (grouped.length === 0) return { asOf: Date.now(), items: [] };
      const symbols = await prisma.symbol.findMany({
        where: { tenantId, id: { in: [...new Set(grouped.map((g) => g.symbolId))] } },
        select: { id: true, symbol: true },
      });
      const nameById = new Map(symbols.map((s) => [s.id, s.symbol]));
      const items = sentimentFrom(
        grouped.map((g) => ({
          symbol: nameById.get(g.symbolId) ?? g.symbolId,
          side: String(g.side),
          accountId: g.accountId,
          volume: Number(g._sum.volume ?? 0),
        })),
      );
      return { asOf: Date.now(), items };
    });
  }
}
