# Cashback: implementation plan (for approval, not built yet)

Requirements and client answers: `13-support-chat-tickets-cashback.md` section 9.
Mockups: `D:\bx-build\mockups\cashback-admin.png` (CRM admin), `D:\bx-build\mockups\cashback-withdraw.png` (app and website; OK'd 2026-11-29).
Decided 2026-11-29: the spread is the **actual spread when the trade opened** (client answer (a)). The client approved the admin design and the user approved implementation the same day.

## 1. What exists and what is missing

| Part | Exists | Missing |
|---|---|---|
| Trade close event to the CRM | `position.closed` webhook (HMAC), `dealId`, symbol, `clientSymbol`, lots, `partial` | spread cost, commission, open/close time, group |
| Spread paid per trade | nothing stored | engine records it at open |
| Commission per trade | `positions.commission` in the engine | sent in the close event |
| Demo skip and one credit per deal | IB rebate (`ib/btrader_rebates.py`, `ProcessedBTraderDeal`) | same pattern for cashback |
| Groups and symbols for admin pickers | `fetch_btrader_groups`, `list_btrader_engine_symbols` in the CRM | per-group symbol list with spread / commission for the preview |
| Wallet, withdrawal approval, internal transfer | yes | "Cashback" as a source |
| Cashback tables, pages, API | nothing | all new |

## 2. How the amount is worked out

For each closed part of a real-account trade, held at least the minimum time (counted from open):

- **Spread cost** = spread at open (points) × point value × lots closed. The engine saves the spread per lot at open, so the cost does not change later.
- **Commission** = the commission actually charged on the lots closed.
- **Cost** = Pro: spread + commission; std: spread; ECN: commission. In general it is whatever the trade really paid, so a group that charges both pays on both. Nothing is hardcoded by group name.
- **Rule**: the active rule for the account's group. A rule for that exact symbol wins over "All symbols". The rule in force at close time is used.
- **Cashback** = cost × rule %. It is kept to 4 decimals in the ledger and shown to 2.

Examples: std EURUSD, 1 lot, spread $20, 8% gives $1.60. Pro, 0.10 lot, cost $2.50, 3% gives $0.075. ECN, commission $12, 5% gives $0.60.

## 3. Changes per part

**Engine (`trading-core-rs`):**
- New `positions."spreadPoints"`: the spread at open, from the group's own quote.
- The close event adds `spreadCost`, `commission`, `openedAt`, `closedAt`, `groupId` and the group name.
- A Prisma migration for the column. Spread at open stays as it is now (the full spread shows on equity at once).

**CRM (new `cashback` app):**
- `CashbackSettings`: enabled, minimum transfer ($1), minimum hold (60 s).
- `CashbackRule`: group, all symbols or a symbol list, %, active, updated by and when.
- `CashbackLedger`: one row per event. Types: EARN, TO_WALLET, TO_ACCOUNT, WITHDRAW, REVERSAL. Each row stores amount, status, account, symbol, ticket, lots, cost, %, the rule used and a unique reference.
- `CashbackProcessedDeal`: `deal_id` is unique, so a repeated webhook never pays twice.
- **Earning:** in the `position.closed` webhook, next to the IB step, and independent of it:
  1. skip when cashback is off, the account is demo, the hold is too short or no rule applies;
  2. otherwise write the processed deal and the EARN row in one atomic transaction.
- **Balance** = EARN rows minus outflows that are COMPLETED or PENDING. It is always calculated from the ledger and never stored as a separate number.
- **Transfers:**
  - To wallet: one transaction that writes the ledger row, increases `wallet_balance` and writes a `Transaction` row.
  - To a trading account: a PENDING row, then the B-Trader balance operation with `externalRef`. The row becomes COMPLETED on success; on failure it becomes FAILED and the amount comes back.
  - Every transfer respects the user's existing restriction flags.
- **Withdraw:** a normal withdrawal request with source Cashback. Admin approve pays it; reject returns the amount.
- **Safety net:** a nightly job checks the engine's closed deals against `CashbackProcessedDeal` and pays any that were missed.
- **Admin pages:** Settings, Rules (with preview) and History (with summary figures and filters), as in the mockup.
- **API:** `GET /api/cashback/summary/`, `GET /api/cashback/history/`, `POST /api/cashback/transfer/`. Withdrawal goes through the existing withdraw API with `source=cashback`.

**App and website (Flutter portal):**
- Menu > Cashback: balance, To Wallet, To Account and Withdraw buttons, recent items, and the full history with tabs (mockup `D:\bx-build\mockups\cashback-app.png`). The app does **not** show the cashback rules or percentages ("How you earn" was removed at the user's request).
- The Withdraw screen gets "Cashback" in "Withdraw from".
- iPhone: balance and history only (no transfer or withdraw buttons, and no Cashback source).

## 4. Release

- Needs a CRM migration and a Prisma migration.
- Engine and gateway restart: about 30 s of no trading, at a quiet time.
- New AAB / iOS / web builds.
- Cashback starts **off**: the admin turns it on after adding rules.

## 5. Tests (local stack, demo data, phone through `adb reverse`)

1. Each group type gives the right amount (Pro spread + commission, std spread, ECN commission), for 1 lot and 0.10 lot.
2. Symbol rule beats All symbols; a paused rule pays nothing; a changed % applies only to later closes.
3. A trade closed in under 1 minute pays nothing; a trade closed after 1 minute or more pays; an open trade pays nothing.
4. A partial close pays for its own lots; SL / TP / stop-out closes pay the same way.
5. A demo account pays nothing, enforced on the server.
6. Cashback off: nothing is paid and nothing is paid later; turning it back on works only for new closes.
7. The same webhook sent twice gives one credit; a missed webhook is caught by the nightly job.
8. IB commission is still paid on the same trade.
9. Transfers: below $1 is refused; to wallet; to a trading account; a failed account transfer returns the money; restriction flags are respected.
10. Withdraw from Cashback: approve and reject flows; the balance and history are correct.
11. iPhone shows view only; Android and website show everything.
12. Admin history shows the calculation for each row.

Rough effort: engine 1 day, CRM 4–5 days, app and website 2–3 days, testing 3 days.
