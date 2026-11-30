# Pending features: what they are and how to merge them into `main`

LOCAL NOTE - do not commit. The GitHub repo is public, and this file describes features that are not released yet.

Written 2026-11-14. Live `main` at that time: `c76949f` (web build 26111303, APK 26111303, AAB 26111304). Updated later on 2026-11-14: `main` = `8541b70` (web 26111305, AAB 26111305), and Force Update was added to the pending work.

## Where the pending work is

- Branch `local/pending-features` (`4fc6679`), checked out in `C:\Burjex-complete-project`. It has 12 commits on top of `078e3e0` (updated 2026-11-25).
- Pushing this branch is blocked on purpose: `branch.local/pending-features.pushRemote=no_push`.
- Backups (all on this PC):
  - `D:\bx-build\backups\pending-features-20261109.bundle`
  - `D:\bx-build\check-wt` (detached at `c4a3662`, before Force Update)
  - Force Update on its own, as a patch made against `main` `8541b70`: `D:\bx-build\backups\force-update-20261114.patch`
  - Whole branch on 2026-11-24 (with Support): `D:\bx-build\backups\pending-features-20261124.bundle`
  - Support Chat & Tickets on its own: `D:\bx-build\backups\support-chat-tickets-20261124.patch`

## The pending features

| Commit | Feature | Parts | Platforms |
|---|---|---|---|
| `745cdda` | Sign-up Partner Code check (limited to 30 a minute) and Forgot PIN by emailed single-use code | **CRM** (Django): `client_otp.py`, `throttles.py`, `urls.py`, `views/auth.py` + CRM tests | backend |
| `fce99ac` | Sign-up form checks the Partner Code while it is typed ("Valid Partner Code" / "not valid") | app: `register_screen.dart`, `providers.dart` | Android, iOS, web |
| `45e8286` | App lock: Auto-lock time per account (5 choices, 1 minute by default); Forgot PIN on the lock screen without signing out; file picker, share sheet, camera and permission dialogs no longer lock the app | app: `security_screens.dart`, `app_lock.dart`, `deposit/funding/kyc_screen.dart`, `push_service.dart` | Android, iOS, web |
| `566023d` | Withdraw: Verify & Proceed - PIN or Face Lock before Submit Withdrawal appears; any change to the form asks again | app: `withdraw_screen.dart` | Android, web (iOS has no withdraw) |
| `366693e` | IB: Share buttons for Partner Code and referral link (copied where sharing is unavailable) | app: `ib_screens.dart`, new `widgets/ib_share.dart`, **new package** in `pubspec.yaml` / `pubspec.lock` | Android, iOS, web |
| `1baeff3` | MT5 feed add-on: a server error is one short log line instead of the whole web page | `bridges/mt5-ea-feed/BTraderFeed.mq5` | MT5 on Forexten |
| `d7787bf` | Tests only (market-data, time axis, IB commission, fees, pending orders) | tests only | **never push** |
| `c4a3662` | Trader app: code check skips generated folders | `apps/trader/analysis_options.yaml` | dev only |
| `309c137` | **Force Update**: the admin sets a mandatory / recommended app update in the CRM (see item 10 below) | **CRM**: model, migration `0097`, API, admin page. App: `security/update_gate.dart`, `main.dart` | Android, iOS (not web) |
| `21f82af` | **Leverage sync**: one leverage in the CRM and B-Trader (engine); app / CRM admin change goes to B-Trader first, Trading Admin change comes back to the app (see item 12 and the "Leverage sync" section at the end) | **CRM only**: `btrader_integration/client.py`, `services.py`, `api/views/portal_extra.py`, `admin_panel/views.py`, `user_management_views.py`. No migration, no engine / gateway / app change | backend (all platforms see it) |
| `44c97f5` | **Support Tickets & Live Chat**: Need Help in the app opens tickets and live chat; CRM admin gets a **Support** menu (Support Tickets, Live Chat inbox, Live Chat Settings, Customer Support Integrations) (see item 13 and the "Support Chat & Tickets" section at the end) | **CRM**: new `live_chat/support.py`, `api/views/support_chat.py`, `templates/admin_panel/live_chat_inbox.html`, migration `accounts/0042`; changed `api/views/support.py`, `api/urls.py`, `live_chat/views.py`, `admin_panel/urls.py`, `accounts/models.py`, `accounts/push.py`, `base.html`, `chat_tickets_dashboard.html`. **App**: new `screens/support_screens.dart`; `router.dart`, `portal_drawer.dart`, `crm_pages.dart` | Android, iOS, web, CRM admin |
| `4fc6679` | **Web Trading Terminal** (MT5 Web style, desktop browser only): Terminal menu item, chart with MT5 toolbar, Market Watch, Toolbox (Trade / History / Journal), full screen chart; web landing page without the image slider (see item 14 and the "Web Trading Terminal" section at the end) | **App only**: new `screens/terminal_screen.dart`; `nav.dart`, `router.dart`, `shell.dart`, `charts_screen.dart`, `candle_chart.dart`, `onboarding_screen.dart` | web (desktop) |

Linked commits (cannot be released apart without splitting):

- Auto-lock, Forgot PIN and the false-lock fix are all in `45e8286`.
- The Partner Code check and Forgot PIN share CRM commit `745cdda`.

## Things to take care of

1. **No test files on GitHub.** Most commits include test files ("; tests"), and `d7787bf` is only tests. Release the code without them: leave `d7787bf` out, and remove any `*_test.dart`, `*.test.ts`, `test_*.py` and `tests/` files from the commit before pushing. Check with `git diff --name-only origin/main HEAD | grep -i test`, which must print nothing.
2. **Overlapping files.** `deposit_screen.dart` and `withdraw_screen.dart` were changed on both sides: `main` has the deposit/withdraw calculator and `portalMoney`, the branch has Verify & Proceed and the auto-lock change.
   - A dry-run merge on 2026-11-14 (`git merge-tree origin/main local/pending-features`) showed **no conflicts**.
   - After the merge, still check that both the calculator ("You will receive …") and Verify & Proceed work.
3. **Uncommitted copies in C:.** C: shows `deposit_screen.dart` and `withdraw_screen.dart` as modified (main's calculator copied in by hand). Run `git checkout -- <file>` on both before the rebase; `main` brings the calculator.
4. **Local-only tests in C:.** Move them aside before the rebase, or leave them untracked, and never commit them:
   - `drawing_actions_test.dart`, `ios_glass_test.dart`, `ios_glass_shot_test.dart`, `radial_settings_test.dart`, `history_totals_test.dart`, `trade-ip.test.ts` (untracked)
   - `edit_card_dismiss_sound_test.dart`, `radial_menu_test.dart` (modified)
   - Force Update (untracked): `update_gate_test.dart`, `update_ios_shot_test.dart`, `Burjex-Prime-Crm-main/api/tests_app_update.py`
5. **CRM must be rebuilt** for the Partner Code check and Forgot PIN (`745cdda`).
   - Without it, the app's sign-up check and Forgot PIN call endpoints that do not exist yet.
   - Forgot PIN sends email, so the CRM mail (SMTP) settings must work on the server.
6. **New Flutter package** (IB share).
   - Run `flutter pub get`.
   - The iOS developer needs `pod install` (`build-ios.sh` normally does it).
   - Android and iOS need a new store build.
7. **MT5 feed EA** (`1baeff3`).
   - Recompile `BTraderFeed.mq5` in MetaEditor on Forexten and reattach it to the chart.
   - While it reattaches, prices stop for a few seconds.
8. **iOS has no funding** (App Store 3.2.2): Verify & Proceed does not reach iPhone users; they see it on the website only.
   - IB payout is hidden on iOS, but the Partner Code / referral **share** is fine.
   - Still check the IB screen on iOS.
9. **App lock affects every platform.** Test it carefully on Android, iOS and web before release:
   - Auto-lock times.
   - Forgot PIN.
   - No false lock when picking a file for KYC or deposit proof, using the camera, or answering a permission dialog.
10. **Force Update (`309c137`).**
    - **CRM rebuild and `migrate`.** Migration `0097_app_update_policy` makes a new table.
      - Without it, the app's check gets a 404 and never blocks anyone, so it is safe. But the admin page will not exist.
      - `0097` depends on `0096_mobile_app_access_policy`, which is already on `main`. If `main` gets its own `0097` before the merge, rename this one to the next number and fix its dependency.
    - **Only new app builds have the check.** Users on older builds cannot be forced; tell them by email or push notification.
    - **Everything is OFF after deploy**, on both platforms. Nobody sees anything until the admin turns it on.
    - **Admin page:** Settings > **App Update (Android / iPhone)**. It is also in the Compliance menu and on the Application Features page.
      - Set separately for Android and iPhone: on/off, Minimum build, Recommended build, store link.
      - Minimum build: the full-screen "Update required" page, with no Later.
      - Recommended build: a popup with Later. After Later it stays hidden for 24 hours (fixed in the app).
      - Title and message for each kind are edited on the same page.
    - **Raise a number only after that build is live in the store for everyone.** Not "In review", and not a staged rollout.
      - iPhone: when the link field is empty, the server finds the App Store page by the bundle id `com.burjexprime.mobile` (`https://apps.apple.com/pk/app/burjex-prime/id6802927763`). If the app is not found, nobody is asked to update.
      - On 2026-11-14 the Pakistan App Store showed version **1.0.2** live, so the 1.0.3 iOS builds were still TestFlight only.
    - **Safety:**
      - Server down, offline, or a bad answer never blocks anyone.
      - An update page already on screen stays if a re-check fails.
      - The app only opens the store page. It does not download or install anything itself, so it follows Apple's rules.
      - The website is never checked.
    - **Tested 2026-11-14:**
      - Flutter tests 14/14 (Android and iOS) and CRM tests 9/9.
      - On the Android phone: the mandatory page showed; Update now opened Google Play; back from the store kept the page; the recommended popup and Later worked; with the server down the app opened normally.
      - iPhone was checked only in Flutter's iOS mode (screenshots), not on a real iPhone. Check it on TestFlight.
    - **Server (Forexten), only after Force Update is on `main` and the user approves.** The gateway, engine and market data do not change, so trading is not affected. During the CRM restart (about 30 to 60 seconds), login, sign-up and the CRM admin are down.
      ```
      cd ~/Burjex-Git2/Burjex-complete-project && git pull origin main && docker compose -f deploy/docker-compose.live.yml --env-file deploy/.env.live -p burjex_live build crm-web crm-worker crm-beat && docker compose -f deploy/docker-compose.live.yml --env-file deploy/.env.live -p burjex_live up -d --no-deps crm-web crm-worker crm-beat && docker logs --tail 30 bxnet_crm_web
      ```
      - `crm-web` runs `python manage.py migrate --noinput` itself when it starts, so migration `0097` is applied automatically. Check the logs for `Applying admin_panel.0097_app_update_policy... OK`.
      - Check the service names first with `docker compose ... config --services`. In the compose file they are `crm-web`, `crm-worker` and `crm-beat`.
      - After the restart, open Admin > Settings > App Update. Everything is off. Turn a platform on only when that store build is live.
      - Then build the new AAB and iOS build (they carry the check). Users on older builds are never asked.
    - **Local-only tests (never push):** `apps/portal/test/update_gate_test.dart`, `apps/portal/test/update_ios_shot_test.dart`, `Burjex-Prime-Crm-main/api/tests_app_update.py`. Copies and the iPhone screenshots are in `D:\bx-build\local-tests\force-update\`.
11. **Build numbers** must be higher than the last ones: Android above **26111310**, iOS above **26111310**, web the same as Android.
12. **Leverage sync (`21f82af`).** Needs the client's decision on the 13 mismatched accounts BEFORE deploy (after deploy the sync copies the engine value into the CRM). Run the mismatch report again just before. Only a CRM rebuild/restart; can be released alone by cherry-picking `21f82af`. Full steps in the "Leverage sync" section at the end.
13. **Support Chat & Tickets (`44c97f5`).** Needs a CRM rebuild + `migrate` (`accounts.0042`, choices only) and new app builds. Can be released alone by cherry-picking `44c97f5`. Full steps in the "Support Chat & Tickets" section at the end.
14. **Web Trading Terminal (`4fc6679`).** App only, website build. Use the main-based version from branch `local/web-terminal` (`ead0f46`) when merging to main - see the section at the end.

## Step-by-step merge (only after the user's OK)

1. **Clean C:.**
   ```
   cd C:\Burjex-complete-project
   git checkout -- btrader/flutter/apps/portal/lib/screens/deposit_screen.dart btrader/flutter/apps/portal/lib/screens/withdraw_screen.dart
   ```
   Move the local-only test files to `D:\bx-build\local-tests\` (keep the same folders).
2. **Back up** (in case anything goes wrong):
   ```
   git bundle create D:\bx-build\backups\pending-features-<date>.bundle local/pending-features
   ```
3. **Bring the branch onto the newest `main`:**
   ```
   git fetch origin
   git rebase origin/main
   ```
   If a conflict appears, keep both sides (calculator + Verify & Proceed), then `git rebase --continue`.
4. **Test locally:**
   - `flutter analyze`.
   - Run the Flutter tests (put the local tests back for this), the CRM tests, and the gateway tests (see the local test tooling note).
   - Check each feature on Android, the website, and iOS (simulator / TestFlight).
5. **Release only the approved features** from a clean worktree under `D:\bx-build` (never push from C:):
   ```
   cd D:\bx-build
   git worktree add release-wt origin/main --detach
   cd release-wt
   git cherry-pick <approved commits, NOT d7787bf>
   git rm --cached <any test files>   (or edit the commit so no test file is in it)
   git diff --name-only origin/main HEAD | grep -i test    -> must print nothing
   ```
6. **Web build** (version above the last one):
   ```
   cd btrader/flutter/apps/portal
   flutter build web --release --dart-define-from-file=config/burjexprime.json --dart-define=APP_COMMIT=<commit> --build-name=1.0.3 --build-number=<new>
   ```
   Copy it into `web/portal`, keeping `app-release.apk` and `delete-account.html`, and restore `index.html` and `manifest.json` with `git checkout web/portal/index.html web/portal/manifest.json`. Commit "web build".
7. **Push** `git push origin HEAD:main` (author sp, no Claude / Co-Authored-By lines).
8. **Server** (Forexten):
   ```
   cd ~/Burjex-Git2/Burjex-complete-project && git pull origin main
   ```
   This publishes the website. Then **rebuild and restart the CRM** for `745cdda`, Force Update `309c137`, Leverage sync `21f82af` and Support `44c97f5`, and run `migrate`. This needs the user's approval: login / sign-up are down for a short time while it restarts. Trading is not affected.
9. **MT5:** recompile `BTraderFeed.mq5` in MetaEditor and reattach it (if `1baeff3` is released).
10. **Apps:**
    - Production APK / AAB with a higher build number. Check that it has no localhost / 127.0.0.1 / 10.0.2.2, the production address `portal.burjexprime.net`, the commit, and the release key SHA-256 `a2d0aff8…`.
    - iOS developer: `git pull` then `./build-ios.sh 1.0.3 <new>`.
11. **After the release:** delete `local/pending-features`, or reset it onto the new `main`, so nothing is pending twice. Put the local tests back.

## Leverage sync - `21f82af` (added 2026-11-19, CRM only)

**What:** one leverage value in the CRM and B-Trader. A change from the app / CRM admin pages goes to B-Trader (the engine) first through the gateway's existing `PATCH /crm/accounts/:login`, then to the CRM; if B-Trader refuses, nothing changes and the user sees "Could not change the leverage right now". Trading Admin changes come back to the CRM on sync and when the app's leverage screen opens. Live and Demo. No engine / gateway / app / website change.

**Files:** `btrader_integration/client.py`, `btrader_integration/services.py`, `api/views/portal_extra.py`, `admin_panel/views.py`, `admin_panel/user_management_views.py`. Patch backup: `D:\bx-build\backups\leverage-sync-20261119.patch`. Local tests (never push): `D:\bx-build\local-tests\leverage\` (CRM 10/10, gateway DB 3/3).

**Release alone (without Force Update):** cherry-pick only `21f82af` onto `origin/main` in a clean worktree. It applies cleanly; no migration.

**Before deploying:**
1. Client decision on the 13 mismatched accounts (report 2026-11-18: 500018, 500079, 500111, 500126, 500133, 500197, 500232, 500128, 500002, 500089, 500149, 500146 Demo, 500216 Demo). After deploy the sync copies the ENGINE value into the CRM. If the client wants the users' CRM value instead, set those engine values first (separate approval; changes margin at once).
2. Run the read-only mismatch report again on the server (same command as 2026-11-18) - new mismatches may exist.

**Deploy (user approval; ~30-60 s login / sign-up down, trading not affected):**
```
cd ~/Burjex-Git2/Burjex-complete-project && git pull origin main
docker compose -f deploy/docker-compose.live.yml --env-file deploy/.env.live -p burjex_live up -d --build crm-web crm-worker crm-beat
```
(Check the service names in the compose file on the day.)

**After deploy, on a Demo account:** change leverage in the app -> Trading Admin shows it; change in Trading Admin -> app shows it; place a small order and check the margin; run the mismatch report -> only accounts the client chose to keep different.

## Support Chat & Tickets - `44c97f5` (added 2026-11-24)

**What:**
- **App (Android, iOS, web):** the drawer's "Need Help?" opens `/support`: a Live Chat tile (unread dot), "New ticket", and the user's tickets.
  - New ticket: subject, category and priority (both lists come from the CRM), description, optional attachment.
  - Ticket page: replies with attachments, Close ticket. A closed ticket cannot be replied to; a reply on a Resolved ticket reopens it.
  - Live Chat: start, send text / attachment (if the admin allows), agent replies arrive every 3 s, End chat, offline message outside business hours, link to open a ticket instead.
- **CRM admin:** new sidebar section **Support** (moved out of Compliance): Support Tickets, Live Chat, Live Chat Settings, Customer Support Integrations.
  - Support Tickets: status tabs, search (number, subject, name, email), priority filter, sort by priority, change status / priority from the ticket header.
  - Live Chat inbox (`/admin/live-chat/`): Waiting / My chats / All open / Closed, Take chat, reply with attachment, Convert to ticket (transcript), End chat. Refreshes every 3 s.
- **Notifications:** new `ClientNotification` type `support` (push through the existing `PUSH_TYPES`). Staff get a deduplicated notification for new chat messages.
- **Polling, not WebSocket**, so no Redis channel layer or proxy change is needed.
- Everything comes from the database (statuses, priorities, categories, chat settings, business hours). The existing WhatsApp / Tawk.to / Zoho page is unchanged and still works only on the web portal.

**Not changed:** trading engine, gateway, market data. No funding in these screens (fine for iOS).

**Tested (2026-11-21 to 24):**
- CRM: new tests 19/19; existing api, accounts, live_chat and admin_panel tests pass. Re-run on this branch after the cherry-pick: OK.
- Flutter: new widget tests 3/3; no new analyzer issues.
- Android phone with a test build pointing Support at a local CRM (USB `adb reverse`).
- Local-only tests (never push): `D:\bx-build\local-tests\support\` (`tests_support_chat_tickets.py`, `support_screens_test.dart`).

**Deploy (only after the user's OK; about 30-60 s login / sign-up / CRM admin down, trading not affected):**
```
cd ~/Burjex-Git2/Burjex-complete-project && git pull origin main
docker compose -f deploy/docker-compose.live.yml --env-file deploy/.env.live -p burjex_live build crm-web crm-worker crm-beat && docker compose -f deploy/docker-compose.live.yml --env-file deploy/.env.live -p burjex_live up -d --no-deps crm-web crm-worker crm-beat && docker logs --tail 30 bxnet_crm_web
```
Check the logs for `Applying accounts.0042_clientnotification_support_type... OK`. `makemigrations` also shows an old, unrelated index rename (it would be 0043). It was NOT created; do not create it in this release.

**After deploy:**
1. CRM admin > Support > Live Chat Settings: turn chat on; set the welcome and offline messages, business hours and time zone; attachments on or off.
2. New AAB / iOS / web build (the screens are in the app). Older app builds keep the old "Need Help" CRM page.
3. On a real account: create a ticket, reply from the admin, see it in the app; start a chat, reply from Live Chat, see it in the app within a few seconds; Convert to ticket.

**Related production fix (not in this branch):** on 2026-11-23 `POSTGRES_CONN_MAX_AGE=0` was added to the server's `deploy/.env.live` (intermittent 500 "too many clients"). Keep it; chat polling adds requests.

## Web Trading Terminal - `4fc6679` (added 2026-11-25, website only)

**What:** on a desktop browser (window 1100 px or wider) the side menu gets **Terminal**. It opens an MT5 Web Terminal layout:
- Chart (same chart as the Chart tab) with an MT5 toolbar spread over the width: Bars / Candles / Line, every timeframe, New Order (F9), zoom in / out (also mouse wheel), crosshair, indicators, objects (drawings), One-Click Trading, chart settings, **Full screen chart** (client request; Esc or the button again returns).
- Market Watch on the right: search, Bid / Ask / Daily, tap = chart, double-click = new order, right-click menu.
- Toolbox at the bottom: **Trade** (positions with close X, right-click Close / Partial Close / Modify SL-TP, account line Balance / Equity / Margin / Free margin / Level, pending orders with delete), **History** (deals + totals), **Journal** (this session's events).
- Shortcuts: F9 new order, Ctrl+M Market Watch, Ctrl+T Toolbox, Esc exit full screen.
- Website landing page: no image slider on web (Google, Apple, Register, Sign In only). Phone apps unchanged.

**Files:** new `screens/terminal_screen.dart`; `nav.dart` (`TerminalNav`, `terminalMaximizedProvider`), `router.dart` (`/terminal`), `shell.dart`, `charts_screen.dart` (desktop toolbar), `candle_chart.dart` (`requestChartZoom`), `onboarding_screen.dart`.

**Two versions - important when merging:**
- `ead0f46` on branch `local/web-terminal` (worktree `D:x-build\webterm-wt`) is built on current main (`b4c8b1e`) and uses main's `Mt5OrderIcon`, `Mt5TradePanelIcon` and `historyBalanceTypes`. **Use this one when merging to main.**
- `4fc6679` here is the same work adapted to this older branch (plain icons, a local balance-types list, no iPhone glass toolbar). If this branch is merged instead, the conflict in `charts_screen.dart` must keep main's iPhone `iosHeader` and use `final header = inTerminal ? desktopHeader : iosGlass ? iosHeader : SizedBox(`.

**Release:** website rebuild only (no CRM / engine / gateway change, no migration, no phone app build needed). Tested locally against the live servers (login, positions, account line, full screen).

**Later ideas (not done):** left drawing toolbar like MT5, drag SL / TP lines on the chart, remember the layout, multi-chart (+12 h in the estimate).

## Uncommitted work and testing still to do (status 2026-11-29)

**Uncommitted in the C: tree on this branch (not in any commit yet):**
- Top Stories / Events saved picture (`news_feed_view_io.dart`, `market_news.dart`, `economic_calendar.dart`, `main.dart`, `pubspec.yaml` + `path_provider`): last picture shows at once, live widget loads hidden underneath and replaces it. Offline: picture stays, quiet retry every minute.
- Account 500299 fixes: admin header shows the trading group name (`admin/.../account_detail_screen.dart`); `BTCUSD.p` style names in Active Trades / Terminal / History (`symbolNameProvider` in `account_panel.dart`); engine values open trades at the close price so the full spread shows as soon as a trade opens (`calc.rs valuation_px`, `engine_ops.rs`, `engine.rs`, `engine_tick.rs`; Rust tests 89/89).

**Tested on the phone (live server, 2026-11-29):**
- PASS: Top Stories / Events show without a loader on reopen; offline shows the saved picture cleanly (first build showed the web page's offline text through the picture - fixed by keeping the live view hidden until it has drawn).

**Still to test - all together on the local stack (Docker CRM + engine, phone via `adb reverse`, demo data), after Cashback is built:**
1. `.p` names in Active Trades and History (needs a trade).
2. Full spread at open: open a demo BTCUSD trade, floating P/L = close P/L at once.
3. Admin account header shows the group (pro / ECN / std).
4. App lock: auto-lock time, Forgot PIN, file picker / camera / share do not lock (needs a PIN).
5. Withdraw Verify & Proceed (needs a PIN or Face Lock; without them it submits directly - correct).
6. IB Partner Code / link Share buttons (needs an IB user).
7. Sign-up Partner Code check; Force Update; Leverage sync; Support Tickets and Live Chat.
8. Cashback (new) - full test list from its plan.
9. Website and iPhone checks for the same features.

## Cashback (built 2026-11-29, uncommitted until tested)

**What:** clients earn a % of what each closed trade paid (spread at open and / or commission), set per B-Trader group and symbol in CRM Admin > Cashback. Plan and client decisions: `14-cashback-plan.md`, `13-support-chat-tickets-cashback.md` section 9.

**Files:**
- Engine: `calc.rs` (`client_spread_px`, `spread_cost_per_lot` + test), `engine.rs` (records `openSpreadPoints`, `spreadCostPerLot`, `commissionPerLot` at open), `engine_trade.rs` (close event adds `spreadPoints`, `spreadCost`, `commission`, `openedAt`, `closedAt`, `groupId`, `groupName`, `side`, `currency`).
- DB: `packages/db/prisma/schema.prisma` (3 nullable `positions` columns) + `prisma/manual-sql/2026_positions_cashback_cost.sql`.
- Gateway: `crm.controller.ts` / `crm.service.ts` `GET /crm/groups/:name/symbols`.
- CRM: new app `cashback/` (models, services, signals, api_views, admin_views, migration `0001_initial`), templates `admin_panel/cashback/*`, sidebar section in `admin_panel/base.html`, urls in `admin_panel/urls.py` and `api/urls.py`, `config/settings.py` (INSTALLED_APPS), `btrader_integration/webhook.py` (calls `credit_close` after the IB step), `btrader_integration/client.py` (`list_group_symbols`), `api/services/treasury_service.py` (`withdraw_from=cashback`).
- App / website: `screens/cashback_screen.dart` (new), `router.dart`, `widgets/portal_drawer.dart`, `screens/withdraw_screen.dart`.
- Local tests only (never push): `cashback/tests.py`.

**Release order:** DB columns (gateway `prisma db push` on boot, or the manual SQL) -> engine + gateway (engine restart ~30 s no trading, quiet time) -> CRM (`migrate cashback`, restart crm-web) -> app builds. Cashback starts OFF; the admin adds rules, then turns it on. Positions opened before the engine release have no cost data and earn nothing (by design).

## Top movers when the market is closed (gateway only, added 2026-11-30)

**What:** `movers.service.ts`. At night, weekends and holidays the Home "Top Gainers / movers" list was empty. Now each symbol shows its last trading day's move (its last real price against the close before that day, e.g. Friday's move on Saturday). A symbol with no real price in the last 10 days is left out. New field `live` on each mover (true = today's price); the apps ignore it, so old builds keep working.
**Tests (local only, never push):** `movers.fallback.test.ts` 4/4; gateway typecheck clean.
**Release:** gateway rebuild only (no engine, CRM or app change).
