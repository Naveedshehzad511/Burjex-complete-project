-- Cashback: the trading cost of each position is recorded when it opens, so the CRM can pay cashback on it at close.
--
-- "openSpreadPoints" = the client's spread (Ask - Bid of the group's quote) at the fill, in points.
-- "spreadCostPerLot" = that spread for one lot, in the account currency.
-- "commissionPerLot" = the commission charged at open for one lot, in the account currency.
--
-- All three are NULL on positions opened before this change (no cashback is paid on those). Nullable and
-- without defaults, so it is safe to run before the new engine is deployed. `prisma db push` adds them too.
ALTER TABLE positions
  ADD COLUMN IF NOT EXISTS "openSpreadPoints" DOUBLE PRECISION,
  ADD COLUMN IF NOT EXISTS "spreadCostPerLot" DECIMAL(28, 8),
  ADD COLUMN IF NOT EXISTS "commissionPerLot" DECIMAL(28, 8);
