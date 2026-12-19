-- Price alerts: a client asks to be told when a symbol's Bid or Ask crosses a price.
--
-- One row per alert, ACTIVE -> TRIGGERED (fired once, then done) | CANCELLED (client removed it).
-- The trading-engine worker reads ACTIVE rows, compares them with the last tick of `bt:{tenant}:lastticks`,
-- flips a hit row to TRIGGERED (only one worker can, the update is conditional on status) and writes one
-- "price.alert" event into crm_sync_outbox; the CRM turns that into a push to the client's phone.
--
-- "pricing" is the account group's pricing for the symbol when the alert was made (markup / spread band), so the
-- alert watches the same Bid / Ask the client sees in the app, not the raw platform feed.
--
-- Nothing here touches balances, orders or positions. Additive and idempotent (same result as `prisma db push`).
-- Apply this BEFORE rolling out the gateway and the trading-engine worker that read the table.
CREATE TABLE IF NOT EXISTS price_alerts (
  id               TEXT PRIMARY KEY,
  "tenantId"       TEXT NOT NULL,
  "accountId"      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE ON UPDATE CASCADE,
  symbol           TEXT NOT NULL,
  field            TEXT NOT NULL DEFAULT 'BID',
  op               TEXT NOT NULL,
  price            DECIMAL(28, 10) NOT NULL,
  note             TEXT,
  pricing          JSONB,
  status           TEXT NOT NULL DEFAULT 'ACTIVE',
  "triggeredAt"    TIMESTAMP(3),
  "triggeredPrice" DECIMAL(28, 10),
  "createdAt"      TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS "price_alerts_status_tenantId_idx" ON price_alerts (status, "tenantId");
CREATE INDEX IF NOT EXISTS "price_alerts_accountId_status_idx" ON price_alerts ("accountId", status);
