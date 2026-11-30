# Support Chat, Support Tickets and Cashback: requirement analysis and handoff

Status (2026-11-19): **investigation done, nothing implemented.** The client must answer the questions in section 6, and the user must approve, before any code is written. Shared review copy: https://claude.ai/artifact/3FSTcoGPwa6jhQnZKLkhKt

This file is for a Claude session that picks this work up. Read all of it before touching code.

## 0. Rules for this work

- **Do not implement until the user approves the final requirements.** Investigation and planning only until then.
- **No commit, push, build, deploy, restart, production-data change or config change without the user's explicit OK.** Explain the impact first.
- **Keep everything dynamic.** Do not hardcode account types (Pro, ECN, std.n), symbols, amounts, thresholds, priorities or statuses. Read them from the database or API.
- **Reuse existing modules.** Extend `live_chat`, `transactions`, the IB rebate pipeline and the existing wallet/transfer flows. Do not build duplicates.
- **All platforms:** build for the Android app, the iOS app and the website portal together, unless the user names one platform.
- **iOS has no funding** (App Store rule 3.2.2). No deposit, withdrawal, wallet or transfer UI on iPhone. Use `hideFunding` / `fundingRedirect` / `isFundingField` in `btrader/flutter/apps/portal/lib/state/crypto_policy.dart`.
- **The GitHub repo is public.** Unreleased work stays on the local branch `local/pending-features` and is never pushed without the user's OK. Test files are never pushed to `main`. No Claude / Co-Authored-By lines in commits.
- **Preserve the user's uncommitted and untracked work** in `C:\Burjex-complete-project`. Commit only from a clean worktree under `D:\bx-build`, as described in memory.
- The user writes Hinglish. Reply in simple Hinglish, and write client-facing text in English.

## 1. System layout (what lives where)

- **CRM (Django):** `Burjex-Prime-Crm-main/`. Users, wallet, transactions, IB, KYC, support, chat, admin panel (server-rendered templates under `templates/admin_panel/`), user portal web pages (`templates/user_portal/`), REST API for the app (`api/`). All three features belong here.
- **Trading platform:** `btrader/`.
  - Rust engine: `apps/trading-core-rs`.
  - NestJS gateway: `apps/gateway-api`.
  - market-data and ws services.
  - Postgres tables include `accounts`, `positions`, `orders`, `deals`, `trading_groups`, `client_symbol_groups`, `client_symbol_group_items`, `trading_group_symbol_mappings`, `symbols`.
  - The platform tells the CRM about trades through a signed webhook.
- **App:** Flutter, `btrader/flutter/apps/portal` (the Android/iOS app; also builds the web portal under `web/portal`). Shared code is in `btrader/flutter/packages/btrader_core`. CRM calls use `crmDioProvider` / `crm_http.dart`.
- **Production:** the Forexten server, docker compose project `burjex_live`. Containers include `bxnet_crm_web`, `bxnet_bt_postgres`, `bxnet_bt_gateway`, `bxnet_bt_matching` and `bxnet_caddy`.

## 2. Support Tickets: what already exists

The feature is mostly built.

**Models** (`Burjex-Prime-Crm-main/live_chat/models.py`):
- `SupportTicket` fields:
  - `user` (FK)
  - `subject`
  - `description`
  - `category`
  - `priority`
  - `status`
  - `ticket_number` (unique)
  - `read_by_admin`
  - `created_at`, `updated_at`, `resolved_at`, `closed_at`
- Choice lists are fixed in code:
  - **Status:** PENDING, OPEN, IN_PROGRESS, RESOLVED, CLOSED. Default PENDING.
  - **Priority:** LOW, MEDIUM, HIGH, URGENT. Default MEDIUM.
  - **Category:** ACCOUNT_RELATED, BILLING_RELATED, GENERAL_INQUIRY, PAYMENT_RELATED, TECHNICAL_SUPPORT.
- `SupportTicketReply` fields: `ticket`, `sender`, `is_admin`, `message`, `attachment` (stored in `ticket_attachments/`), `created_at`.

**User API** (`api/views/support.py`, routed in `api/urls.py` at about line 179, permission `IsAuthenticatedClient`):
- `GET /api/support/tickets/`: the user's own tickets, plus the category and priority choice lists. The app can build its form from these lists, so nothing is hardcoded.
- `POST /api/support/tickets/`: create a ticket. Takes subject, description, category and priority (the **user picks the priority today**). Rejects a duplicate created within a short window. Notifies admin with a link to `admin-tickets`.
- `GET /api/support/tickets/<ticket_number>/`: ticket detail and replies. Owner only.
- `POST /api/support/tickets/<ticket_number>/`: the user adds a reply.

**Website portal:** `templates/user_portal/support.html` and `ticket_detail.html`.

**CRM admin** (`live_chat/views.py`, routes in `admin_panel/urls.py` at about lines 561–571):
- `tickets/` → `admin_tickets_dashboard`. One tab per status, with counts. Template `chat_tickets_dashboard.html`.
- `tickets/<id>/send/` → `admin_send_message`. Creates a `SupportTicketReply` with `is_admin=True`, with an optional attachment. Despite its URL name `admin-chat-send-message`, it writes **ticket** replies.
- `tickets/<id>/status/` → `admin_ticket_update_status`. Only steps PENDING → OPEN → IN_PROGRESS. It cannot set an arbitrary status.

**App:** the drawer's "Need Help?" (`portal_drawer.dart` about line 234, route `/p/support`) opens a generic read-only CRM list page. The definition is `'support': CrmPageDef('Need Help?', '/support/tickets/')` in `btrader/flutter/apps/portal/lib/screens/crm_pages.dart:35`. There is **no create form, detail or reply screen** in the app.

### Ticket gaps (what to build)

- **App:**
  - a native Tickets list;
  - a New Ticket form (fields from the API's choice lists, optional attachment);
  - a Ticket detail screen with the reply thread and a reply box.
- **Admin:**
  - set any status directly;
  - set or edit priority;
  - filter and sort by priority;
  - optionally assign a ticket to a staff member (needs a new field, `assigned_to`).
- **Notifications:** tell the user (in-app and email) when admin replies or changes the status.
- **Optional user API:** a close/reopen endpoint (if the client allows it), and an attachment on create.
- **Database:** small additions only, such as `assigned_to`. Move priorities or categories to admin-managed tables only if the client wants them editable.
- Rough effort: 2–3 days development and 1–2 days testing.

## 3. Support Chat: what already exists

**Models** (`live_chat/models.py`):
- `ChatConversation`:
  - `user` (null for guests), `assigned agent` (a `ChatAgent`);
  - `session_key`, `guest_name`, `guest_email`, `page_url`, `source`;
  - `status`: QUEUED, ACTIVE, MISSED or CLOSED;
  - `is_ticket`, `ticket_number`, `unread_for_admin`, `unread_for_client`;
  - `started_at`, `updated_at`, `ended_at`.
- `ChatMessage`:
  - `conversation`, `sender`;
  - `sender_type`: GUEST, CLIENT, AGENT, AI or SYSTEM;
  - `text`, `attachment`, `is_typing`, `created_at`.
- `ChatAgent`: `user` (one-to-one), `is_online`, `max_concurrent_chats`.
- Settings tables:
  - `ChatSettings` (widget look and position, welcome/offline/away/end messages, timeouts, auto-assign, attachments, mobile);
  - `ChatBusinessHours` (per-weekday hours, timezone);
  - `ChatAISettings` (tone, instructions, knowledge base, auto-suggest);
  - `ChatNotificationSettings`;
  - `QuickReply` (slash commands).

**HTTP API** (`live_chat/urls.py`, views in `live_chat/views.py`):
- `widget.js` (embeddable widget script)
- `api/settings/`
- `api/quick-replies/`
- `api/conversations/start/`
- `api/conversations/<id>/messages/`
- `api/conversations/<id>/messages/send/`
- `api/conversations/<id>/close/`

**Real time:**
- Django Channels. `live_chat/routing.py` defines `ws/chat/conversations/<id>/`.
- `live_chat/consumers.py` contains `ConversationConsumer`. It only pushes events to the client; messages are sent over HTTP.
- Who can connect: an Admin or Banker staff user, the conversation's logged-in user, or the same browser `session_key`.

**CRM admin:** a chat settings page (`settings/chat/`, `templates/admin_panel/chat_settings.html`). The "Customer Support Integrations" menu is in `templates/admin_panel/base.html` at about line 179.

### Chat gaps (what to build)

- **No admin live-chat inbox** to see queued and active conversations, accept or assign them, reply in real time, close them or convert one to a ticket. This is the biggest missing piece.
- **No app chat screen.** Add it as a Home button and/or a drawer entry, with an unread badge and a push notification when an agent replies.
- **App authentication:** the chat API and WebSocket rely on a Django session or browser `session_key`. The app uses token login, so the consumer and views need to accept the app's token.
- Add a "my open conversation" endpoint so the app can resume a chat.
- The widget is not embedded on the user portal pages. Only the settings page references `widget.js`. Embed it for signed-in users.
- **Server check needed before starting:** confirm that production `bxnet_crm_web` runs ASGI (daphne or uvicorn) with a Redis channel layer. If it runs WSGI only, WebSockets will not work. This check is read-only.
- Database: no new tables expected.
- Rough effort: 4–6 days development and 2–3 days testing.

## 4. Cashback: what exists and what is new

**Nothing named cashback exists** in the CRM, gateway or app. It must be built new, reusing these pieces:

- **Trade-close webhook** (`Burjex-Prime-Crm-main/btrader_integration/webhook.py`, `btrader_webhook`, signed with HMAC). On `position.closed` it calls `ib.btrader_rebates.credit_btrader_close` with:
  - `login`
  - `dealId`
  - `clientSymbol` (falls back to `symbol`)
  - `volume` (lots)
  - `positionId`
- **IB rebate pattern to copy** (`ib/btrader_rebates.py`, `credit_btrader_close`):
  - skips demo accounts (`MT5Account.AccountType.DEMO`);
  - is idempotent through `ProcessedBTraderDeal` (`ib/models.py` about line 500, `deal_id` unique);
  - writes the ledger row and the `Transaction` row in one `db_transaction.atomic()`, and catches `IntegrityError` for duplicates.
  - Cashback should hook in next to this call, with its own processed-deal ledger.
- **Money tables:**
  - `User.wallet_balance` and `User.pending_withdraw` (`accounts/models.py` about line 101).
  - `transactions/models.py`, `Transaction`:
    - TxType includes CLIENT_DEPOSIT, CLIENT_WITHDRAW, WALLET_DEPOSIT, WALLET_WITHDRAW, IB_WITHDRAW, INTERNAL_TRANSFER, PENDING_*;
    - Status is PENDING, APPROVED, COMPLETED or REJECTED;
    - each row has a `reference`.
  - `InternalTransfer`: WALLET_TO_TRADING, TRADING_TO_WALLET, TRADING_TO_TRADING, IB_TO_TRADING, IB_TO_WALLET.
  - The app uses the internal-transfer API `POST /transfers/internal/` (see `InternalTransferScreen` in `crm_pages.dart`).
- **Per-user restriction flags** (`accounts/models.py` about lines 271–278): `disable_internal_transfer`, `disable_wallet_to_mt5`, `disable_ib_withdraw` and others. Cashback transfers must respect these flags; add a cashback flag if the client wants one.
- **Trading account in the CRM:** `MT5Account` (`login_id`, `account_type` LIVE/DEMO, `user`). Group Management maps CRM groups to platform groups (`crm_group_name`, `platform_group_name` in `accounts/models.py` about lines 287–327).
- **Dynamic account types and symbols:** on the platform side these are the `trading_groups` (currently ECN, pro, std.n). Each group links to a `client_symbol_groups` pack through `clientSymbolGroupId`, and the pack's items hold `lpSymbol` → `clientSymbol` (Pro uses the `.p` suffix, ECN uses `.e`, std has none). The webhook sends `clientSymbol`. A campaign must match either the client symbol or the base symbol consistently; `ib/btrader_rebates.py` has a `_base_symbol` helper.
- **Group lists for the admin form:** read them from the CRM's group management, or from the gateway admin API. **Do not hardcode them.**

### Proposed cashback design (to confirm after the client answers)

- **New tables in the CRM (proposed `cashback` app):**
  - `CashbackCampaign`:
    - name, active, start/end dates;
    - trading groups (many);
    - symbols (list);
    - `lot_threshold`;
    - `reward_amount`;
    - repeat rule (once, or every threshold);
    - scope (per account or per user);
    - symbol counting (combined or per symbol);
    - auto-credit or admin approval.
  - `CashbackProgress`: (campaign, user or account, symbol if per-symbol), lots counted, rewards paid, updated time.
  - `CashbackLedger`, one row per event:
    - type: AWARD, TRANSFER_WALLET, TRANSFER_TRADING, WITHDRAW, REVERSAL, ADJUST;
    - amount, status (PENDING, COMPLETED, FAILED, REJECTED);
    - unique `reference`;
    - source deal, login, symbol, campaign;
    - who acted, and a note.
  - `CashbackProcessedDeal`: unique `deal_id`, so a repeated webhook never counts lots twice.
- **Available balance** = the sum of COMPLETED awards minus the sum of COMPLETED or PENDING outflows. **Never store it as a free-standing number.**
- **Award flow:** in the `position.closed` webhook, after the IB step:
  1. Skip demo accounts.
  2. Find the active campaigns for the account's group and symbol.
  3. Inside `atomic()` with a row lock on the progress row: insert the processed deal, add the lots, create the AWARD ledger rows earned under the repeat rule.
  4. Mark each award COMPLETED (auto) or PENDING (needs admin approval).
- **Transfers:** each transfer runs in one transaction with a lock on the user's ledger.
  - **To wallet:** a ledger row, plus a `wallet_balance` increase and a `Transaction` row.
  - **To trading account:** a ledger row marked PENDING, then a call to the existing balance op on the platform (`btrader_integration.services._client_from_settings().balance_op(login, {type, amount, comment, externalRef})`; `externalRef` makes it idempotent). The row becomes COMPLETED when the call succeeds and FAILED when it fails, and a failed row frees the amount again.
  - **Withdraw:** goes through the existing withdrawal approval flow.
- **User API:**
  - `GET /api/cashback/summary/`: total earned, available, transferred, withdrawn, and progress per campaign.
  - `GET /api/cashback/history/`
  - `POST /api/cashback/transfer/` (destination wallet or trading account login)
  - `POST /api/cashback/withdraw/`
- **CRM admin:**
  - Cashback sidebar entry;
  - a Campaigns page (group and symbol pickers filled from live lists);
  - an awards, transfers and withdrawals report with filters;
  - an approval queue (if approval is chosen);
  - manual adjust or reverse, with a note.
- **App and website:**
  - a Cashback page (earned, available, transferred/withdrawn, progress, history with date, amount, account, symbol, campaign and status);
  - a Transfer sheet (Wallet, Trading account picked from live accounts, Withdraw).
  - **iOS:** view only, plus possibly transfer to a trading account. Hide wallet and withdraw (rule 3.2.2). Ask the client.
- **Safety net:** a nightly reconciliation job that compares the platform's closed deals with `CashbackProcessedDeal`, so a missed webhook does not lose an award.
- Rough effort: 7–10 days development and 3–5 days testing.

## 5. Recommended order

1. **Support Tickets.** Mostly existing; only the priority questions are needed first.
2. **Support Chat.** Needs the server ASGI check, and the agent and hours answers.
3. **Cashback.** Starts only after every calculation question is answered.

## 6. Questions for the client (open)

### Tickets
1. Who sets priority: the user at creation (current behaviour), admin only, or the user suggests and admin overrides?
2. Should priority change the order of the admin list or trigger alerts (for example, Urgent emails staff)?
3. Can the user close or reopen a ticket? Should a Resolved ticket auto-close after N days?
4. Are tickets assigned to individual staff, or is there one shared queue?
5. Keep the 5 fixed categories, or make them admin-managed?

### Chat
1. Live human agents, AI first then a human, or both? AI settings already exist.
2. What are the support hours? Outside them: an offline message only, or convert the chat to a ticket?
3. Who answers: all Admin/Banker staff, or named agents with a limit on chats at once?
4. Are attachments allowed in the app chat?
5. Can guests (not logged in) chat on the public website?

### Cashback
1. Repeat rule: one reward per campaign, or one per completed threshold (2 lots = $5, so 4 lots = $10)?
2. Scope: lots per trading account, or across all of the user's accounts in that group?
3. Symbols: one combined lot count for all campaign symbols, or a separate count per symbol?
4. Which trades count: closed trades only (recommended; the webhook fires on close), or opened volume?
5. How do partial closes, stop-outs and very short trades (scalping abuse) count?
6. Is there a minimum hold time or a minimum profit/loss per trade?
7. Is credit automatic on reaching the threshold, or approved by admin first?
8. Campaign start and end dates? Do unfinished lots reset at the end?
9. Does the user's IB still earn commission on the same trade?
10. Transfer minimum, fees and daily limits (wallet, trading account, withdrawal)?
11. Withdrawal: directly to a payout method with admin approval, or wallet first and then the normal withdrawal?
12. Does unused cashback expire?
13. Are demo accounts excluded? (Recommended: yes.)
14. iPhone: is view-only (plus possibly transfer to a trading account) acceptable, given App Store rule 3.2.2?

## 7. Blockers and dependencies

- The cashback calculation is unconfirmed. Do not write award logic before the answers.
- App chat needs ASGI plus a Redis channel layer on the production CRM. Verify this with read-only commands first.
- Cashback depends on the `position.closed` webhook. Add the reconciliation job.
- iOS funding restrictions apply to cashback transfer and withdrawal.
- Paying cashback as money may need a legal or licensing review, alongside the existing licensing questions.
- The repo is public: keep the work on `local/pending-features` until the user approves a release.

## 8. Before you code: verify these first

- Re-read the files listed above. Line numbers drift.
- Check the CRM migrations folder for `live_chat`, `transactions` and `ib` before adding fields. Use new migrations; never edit old ones.
- Run the CRM tests locally with Docker (see memory: local test tooling). Keep any new test files local; do not push them.

## 9. Cashback: client answers (2026-11-29) - these replace the lot-target design in section 4

The client wants cashback as a **percentage of the trading cost of each closed trade**, set per account group (read from `trading_groups`, never hardcoded) and per symbol (all symbols, or chosen ones):
- Pro: % of spread + commission. Std: % of spread. ECN: % of commission.
- Global on/off switch in the CRM admin. Off = no new cashback; balances and history stay; no back-pay for trades closed while off.
- Confirmed: repeats on every qualifying trade; counted per trading account separately; closed trades only; minimum hold 1 minute; credited automatically; IB commission paid independently (unchanged); minimum transfer $1 (setting); withdrawal through the normal withdrawal approval flow; demo accounts excluded (backend check); Android: view, transfer to wallet / trading account, withdraw; iOS: view and transfers, no withdraw.
- Open: symbol lot counting (likely not needed if there is no lot target - see questions sent 2026-11-29).

**Code facts found (2026-11-29):**
- The engine's close event to the CRM (`engine_trade.rs` ~line 835, `publish_after_fill_with`) carries only `dealId`, `symbol`, `clientSymbol`, `volume`, `partial`, plus `login`, `positionId`, `profit`. It has **no spread cost, no commission, no open/close time**.
- The spread a trade pays is **not stored anywhere** today. The engine must record it at open (new column on `positions`, e.g. `spreadCost` in account currency = (ask - bid) x contract size x lots) and send `spreadCost`, `commission`, `openedAt`, `closedAt`, `groupId` / group name in the close event. Engine change = engine restart at release (~30 s no trading).

**Client decisions (2026-11-29, second round):**
- No lot target: cashback on every qualifying closed trade, pro rata to the lots (rule "3% per lot" on a 0.10 lot trade pays 3% of that trade's cost). Symbol lot counting is therefore not needed.
- Spread = the spread the admin set for the group (ignore the Exness / market spread part). To confirm in the plan: base = the group's own spread setting for that symbol at open.
- Partial close: each part earns for its own lots; the 1-minute hold counts from the open time.
- The rule in force at close time applies. A specific-symbol rule beats an "All symbols" rule in the same group.
- No expiry, no fees, no daily limit; only the $1 minimum (a setting).
- Withdrawal: "Cashback" as a source in "Withdraw from" on the existing Withdraw screen, same admin approval; reject returns the amount. Mockup: `D:\bx-build\mockups\cashback-withdraw.png` (awaiting the user's OK).
- iPhone: the current iPhone app has no wallet / transfer / withdraw screens, so cashback on iPhone is **view only** (balance + history); transfers and withdrawal on Android and the website.
