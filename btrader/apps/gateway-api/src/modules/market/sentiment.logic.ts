/**
 * Client sentiment: of the open volume in a symbol across the broker's live (non-demo) accounts, the share that is
 * long. Only a percentage per symbol leaves the server, and only once at least [SENTIMENT_MIN_ACCOUNTS] different
 * accounts hold the symbol, so no single client's position can be read from it.
 */
export const SENTIMENT_MIN_ACCOUNTS = 5;

export type SentimentRow = { symbol: string; side: string; accountId: string; volume: number };
export type SymbolSentiment = { symbol: string; buyPct: number; sellPct: number };

export function sentimentFrom(rows: SentimentRow[], minAccounts = SENTIMENT_MIN_ACCOUNTS): SymbolSentiment[] {
  const by = new Map<string, { buy: number; sell: number; accounts: Set<string> }>();
  for (const r of rows) {
    const v = Number(r.volume);
    if (!Number.isFinite(v) || v <= 0) continue;
    const e = by.get(r.symbol) ?? { buy: 0, sell: 0, accounts: new Set<string>() };
    if (r.side.toUpperCase() === 'BUY') e.buy += v;
    else if (r.side.toUpperCase() === 'SELL') e.sell += v;
    else continue;
    e.accounts.add(r.accountId);
    by.set(r.symbol, e);
  }
  const out: SymbolSentiment[] = [];
  for (const [symbol, e] of by) {
    const total = e.buy + e.sell;
    if (total <= 0 || e.accounts.size < minAccounts) continue;
    const buyPct = Math.round((e.buy / total) * 100);
    out.push({ symbol, buyPct, sellPct: 100 - buyPct });
  }
  return out.sort((a, b) => a.symbol.localeCompare(b.symbol));
}
