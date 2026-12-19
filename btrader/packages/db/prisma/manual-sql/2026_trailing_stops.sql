-- Trailing stop and break-even for open positions, both in points; NULL = off.
--
-- "trailingPoints"  : once the position is this many points in profit, its SL follows the price at this distance.
-- "breakEvenPoints" : once the position is this many points in profit, its SL moves to the open price.
-- The matching engine applies them on every tick and only ever moves the SL in the client's favour.
--
-- Additive and idempotent (same result as `prisma db push`). The engine reads these columns in a separate,
-- tolerant query: an engine started before this is applied simply runs with the feature off. Apply it before
-- clients can use the feature (the gateway route writes the columns through the engine).
ALTER TABLE positions ADD COLUMN IF NOT EXISTS "trailingPoints" INTEGER;
ALTER TABLE positions ADD COLUMN IF NOT EXISTS "breakEvenPoints" INTEGER;
