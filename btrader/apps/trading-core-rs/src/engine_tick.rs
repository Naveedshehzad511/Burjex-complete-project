use crate::books::{BookRow, Claim, PendingRow};
use crate::calc::{compute_aggregates, pending_type_to_apply_kind, position_profit, worst_position};
use crate::engine::{spec_of, Engine, PlaceReq};
use crate::error::BtResult;
use crate::models::{now_ms, Snapshot};
use crate::policy::create_plan;
use crate::trigger::{is_limit_fill_type, pending_fires, protective_hit, PendingAction};
use chrono::Utc;
use serde_json::json;
use sqlx::Row;
use std::collections::HashSet;
use std::sync::Arc;
use std::time::Instant;

impl Engine {
    pub async fn hydrate(&self) -> BtResult<usize> {
        let pos = sqlx::query(
            r#"SELECT p.id, p."tenantId", p."accountId", p."symbolId", p.side::text AS side,
                      p.volume::float8 AS volume, p."openPrice"::float8 AS "openPrice",
                      p."slPrice"::float8 AS "slPrice", p."tpPrice"::float8 AS "tpPrice",
                      p."marginUsed"::float8 AS "marginUsed", p.swap::float8 AS swap,
                      p.commission::float8 AS commission, p."coveredVolume"::float8 AS "coveredVolume",
                      p."openedAt", p."execClaimKind", p."execDelayMs", p."execDeadlineAt",
                      p."execTriggerBid"::float8 AS "execTriggerBid",
                      p."execTriggerAsk"::float8 AS "execTriggerAsk",
                      a.currency, a."groupId"
               FROM positions p JOIN accounts a ON a.id=p."accountId" WHERE p.status='OPEN'"#,
        )
        .fetch_all(&self.pool)
        .await?;
        let mut restore_claims: Vec<(String, Claim)> = Vec::new();
        let rows: Vec<BookRow> = pos
            .into_iter()
            .map(|r| {
                let id: String = r.try_get("id").unwrap_or_default();
                let kind: Option<String> = r.try_get("execClaimKind").ok();
                if let Some(ref k) = kind {
                    if k == "sl" || k == "tp" {
                        let delay_ms: i32 = r.try_get("execDelayMs").unwrap_or(0);
                        let deadline = if let Ok(Some(at)) = r.try_get::<Option<chrono::DateTime<Utc>>, _>("execDeadlineAt") {
                            let left_ms = (at - Utc::now()).num_milliseconds().max(0) as u64;
                            Instant::now() + std::time::Duration::from_millis(left_ms)
                        } else {
                            Instant::now()
                        };
                        restore_claims.push((
                            id.clone(),
                            Claim {
                                kind: k.clone(),
                                level: None,
                                bid: r.try_get("execTriggerBid").unwrap_or(0.0),
                                ask: r.try_get("execTriggerAsk").unwrap_or(0.0),
                                trigger_wall: now_ms(),
                                deadline,
                                delay_ms,
                            },
                        ));
                    }
                }
                BookRow {
                id,
                tenant_id: r.try_get("tenantId").unwrap_or_default(),
                account_id: r.try_get("accountId").unwrap_or_default(),
                symbol_id: r.try_get("symbolId").unwrap_or_default(),
                side: r.try_get("side").unwrap_or_default(),
                volume: r.try_get("volume").unwrap_or(0.0),
                open_price: r.try_get("openPrice").unwrap_or(0.0),
                sl_price: r.try_get("slPrice").ok(),
                tp_price: r.try_get("tpPrice").ok(),
                margin_used: r.try_get("marginUsed").unwrap_or(0.0),
                swap: r.try_get("swap").unwrap_or(0.0),
                commission: r.try_get("commission").unwrap_or(0.0),
                covered_volume: r.try_get("coveredVolume").unwrap_or(0.0),
                opened_at: r.try_get("openedAt").unwrap_or_else(|_| Utc::now()),
                account_currency: r.try_get("currency").unwrap_or_else(|_| "USD".into()),
                group_id: r.try_get("groupId").ok(),
                exec_claim_kind: kind,
            }
            })
            .collect();
        let n = rows.len();
        self.book.load(rows);
        for (id, claim) in restore_claims {
            let _ = self.claims.claim(&id, claim);
        }

        let pend = sqlx::query(
            r#"SELECT id, "tenantId", "accountId", "symbolId", side::text AS side, type::text AS type,
                      status::text AS status, volume::float8 AS volume, price::float8 AS price,
                      "stopPrice"::float8 AS "stopPrice", "slPrice"::float8 AS "slPrice",
                      "tpPrice"::float8 AS "tpPrice", "expiresAt", "updatedAt", "stopTriggered"
               FROM orders WHERE status='PENDING' OR (status='PARTIAL' AND "positionId" IS NULL AND "filledVolume"=0)"#,
        )
        .fetch_all(&self.pool)
        .await?;
        self.pendings.load(
            pend.into_iter()
                .map(|r| PendingRow {
                    id: r.try_get("id").unwrap_or_default(),
                    tenant_id: r.try_get("tenantId").unwrap_or_default(),
                    account_id: r.try_get("accountId").unwrap_or_default(),
                    symbol_id: r.try_get("symbolId").unwrap_or_default(),
                    side: r.try_get("side").unwrap_or_default(),
                    order_type: r.try_get("type").unwrap_or_default(),
                    status: r.try_get("status").unwrap_or_default(),
                    volume: r.try_get("volume").unwrap_or(0.0),
                    price: r.try_get("price").ok(),
                    stop_price: r.try_get("stopPrice").ok(),
                    sl_price: r.try_get("slPrice").ok(),
                    tp_price: r.try_get("tpPrice").ok(),
                    expires_at: r.try_get("expiresAt").ok(),
                    updated_at: r.try_get("updatedAt").unwrap_or_else(|_| Utc::now()),
                    stop_triggered: r.try_get("stopTriggered").unwrap_or(false),
                })
                .collect(),
        );
        Ok(n)
    }

    pub async fn on_tick_fast(self: &Arc<Self>, tenant_id: &str, symbol: &str) {
        if let Err(e) = self.trigger_pending(tenant_id, symbol).await {
            tracing::debug!(error=%e.message, "pending tick");
        }
        if let Err(e) = self.check_protective(tenant_id, symbol).await {
            tracing::debug!(error=%e.message, "protective tick");
        }
        // Accounts close to stop-out: on every tick, so equity touching 0 for a moment is caught.
        if let Err(e) = self.check_stop_out_near(tenant_id, symbol).await {
            tracing::debug!(error=%e.message, "stopout near tick");
        }
    }

    pub async fn on_tick_slow(self: &Arc<Self>, tenant_id: &str, symbol: &str) {
        if let Err(e) = self.check_stop_out(tenant_id, symbol).await {
            tracing::debug!(error=%e.message, "stopout tick");
        }
        self.emit_live(tenant_id, symbol).await;
    }

    async fn trigger_pending(self: &Arc<Self>, tenant_id: &str, symbol: &str) -> BtResult<()> {
        let Some(sym) = self.load_symbol(tenant_id, symbol).await? else {
            return Ok(());
        };
        let Some(raw_bid) = self.prices.sell_price(tenant_id, symbol) else {
            return Ok(());
        };
        let Some(raw_ask) = self.prices.buy_price(tenant_id, symbol) else {
            return Ok(());
        };
        let working = self.pendings.for_symbol(tenant_id, &sym.id);
        if working.is_empty() {
            return Ok(());
        }
        let now = Utc::now();
        for o in working {
            if o.expires_at.is_some_and(|e| e < now) {
                let _ = sqlx::query(r#"UPDATE orders SET status='EXPIRED'::"OrderStatus" WHERE id=$1"#)
                    .bind(&o.id)
                    .execute(&self.pool)
                    .await;
                self.pendings.remove(&o.id);
                self.emit_order(tenant_id, &o.id).await;
                continue;
            }
            if o.status == "PARTIAL" {
                // Already triggered: (re)start its fill; a no-op while one is in flight.
                self.start_pending_fill(tenant_id, &o.id);
                continue;
            }
            let Some(trigger) = o.stop_price.or(o.price) else {
                continue;
            };
            let gid = self.acct_group.get(&o.account_id).and_then(|g| g.clone());
            if gid.is_none() && !self.acct_group.contains_key(&o.account_id) {
                if let Ok(Some(row)) = sqlx::query(r#"SELECT "groupId" FROM accounts WHERE id=$1"#)
                    .bind(&o.account_id)
                    .fetch_optional(&self.pool)
                    .await
                {
                    let g: Option<String> = row.try_get("groupId").ok();
                    self.acct_group.insert(o.account_id.clone(), g.clone());
                }
            }
            let gid = self.acct_group.get(&o.account_id).and_then(|g| g.clone());
            let _pricing = self.group_pricing(gid.as_deref(), &sym, tenant_id).await?;
            // Redis/client tick only — market-data already applied group markup.
            let (bid, ask) = (raw_bid, raw_ask);
            let action = pending_fires(
                &o.order_type,
                &o.side,
                bid,
                ask,
                trigger,
                o.stop_price,
                o.price,
                o.stop_triggered,
            );
            if action == PendingAction::ArmStopLimit {
                let n = sqlx::query(
                    r#"UPDATE orders SET "stopTriggered"=true, "triggeredAt"=NOW()
                       WHERE id=$1 AND status='PENDING' AND "stopTriggered"=false"#,
                )
                .bind(&o.id)
                .execute(&self.pool)
                .await?
                .rows_affected();
                if n > 0 {
                    self.pendings.patch(&o.id, None, Some(true));
                }
                continue;
            }
            if action != PendingAction::Fill {
                continue;
            }
            let n = sqlx::query(
                r#"UPDATE orders SET status='PARTIAL'::"OrderStatus", "triggeredAt"=NOW()
                   WHERE id=$1 AND status IN ('PENDING','PARTIAL')"#,
            )
            .bind(&o.id)
            .execute(&self.pool)
            .await?
            .rows_affected();
            if n == 0 {
                continue;
            }
            self.pendings.patch(&o.id, Some("PARTIAL"), None);
            self.start_pending_fill(tenant_id, &o.id);
        }
        Ok(())
    }

    /// Schedule the fill of a triggered pending order on its own task. The group delay is
    /// timed from THIS instant on a monotonic clock, independent of later ticks, and the
    /// in-flight set guarantees one fill per order.
    pub(crate) fn start_pending_fill(self: &Arc<Self>, tenant_id: &str, order_id: &str) {
        if !self.pending_inflight.insert(order_id.to_string()) {
            return;
        }
        let trigger_mono = Instant::now();
        let eng = Arc::clone(self);
        let tenant = tenant_id.to_string();
        let id = order_id.to_string();
        tokio::spawn(async move {
            if let Err(e) = eng.fill_pending(&tenant, &id, trigger_mono).await {
                tracing::error!(error=%e.message, order=%id, "pending fill failed");
            }
            eng.pending_inflight.remove(&id);
        });
    }

    pub(crate) async fn fill_pending(&self, tenant_id: &str, order_id: &str, trigger_mono: Instant) -> BtResult<()> {
        let row = sqlx::query(
            r#"SELECT o.id, o."accountId", o.status::text AS status, o.type::text AS type, o.side::text AS side,
                      o.volume::float8 AS volume, o.price::float8 AS price, o."stopPrice"::float8 AS "stopPrice",
                      o."slPrice"::float8 AS "slPrice", o."tpPrice"::float8 AS "tpPrice",
                      s.symbol, s.digits
               FROM orders o JOIN symbols s ON s.id=o."symbolId" WHERE o.id=$1"#,
        )
        .bind(order_id)
        .fetch_optional(&self.pool)
        .await?;
        let Some(o) = row else {
            self.pendings.remove(order_id);
            return Ok(());
        };
        let status: String = o.try_get("status").unwrap_or_default();
        if status != "PARTIAL" && status != "PENDING" {
            self.pendings.remove(order_id);
            return Ok(());
        }
        let account_id: String = o.try_get("accountId").unwrap_or_default();
        let Some(acct) = self.load_account(tenant_id, &account_id).await? else {
            let _ = sqlx::query(r#"UPDATE orders SET status='REJECTED'::"OrderStatus" WHERE id=$1"#)
                .bind(order_id)
                .execute(&self.pool)
                .await;
            self.pendings.remove(order_id);
            return Ok(());
        };
        let Some(sym) = self.load_symbol(tenant_id, &o.try_get::<String, _>("symbol").unwrap_or_default()).await? else {
            return Ok(());
        };
        let ot: String = o.try_get("type").unwrap_or_default();
        let side: String = o.try_get("side").unwrap_or_default();
        let apply_kind = pending_type_to_apply_kind(&ot, &side);
        // Wait out the group's CURRENT delay, measured from the trigger instant. The rule is
        // re-read after every wait, so an admin change made while waiting is honoured.
        let mut pricing;
        loop {
            pricing = self.group_pricing(acct.group_id.as_deref(), &sym, tenant_id).await?;
            let d = crate::calc::market_execution_delay_ms(&pricing, apply_kind);
            let deadline = trigger_mono + std::time::Duration::from_millis(d.max(0) as u64);
            if d <= 0 || Instant::now() >= deadline {
                break;
            }
            crate::policy::wait_until_instant(deadline, d).await;
        }
        // The order may have been cancelled/filled while it waited.
        let still: Option<String> = sqlx::query_scalar(r#"SELECT status::text FROM orders WHERE id=$1"#)
            .bind(order_id)
            .fetch_optional(&self.pool)
            .await?;
        if !matches!(still.as_deref(), Some("PARTIAL") | Some("PENDING")) {
            self.pendings.remove(order_id);
            return Ok(());
        }
        let delay_ms = crate::calc::market_execution_delay_ms(&pricing, apply_kind);
        let plan = create_plan(&pricing, apply_kind, trigger_mono, now_ms());
        let honour = if apply_kind == "buyStop" || apply_kind == "sellStop" {
            o.try_get::<Option<f64>, _>("stopPrice").ok().flatten().or_else(|| o.try_get("price").ok())
        } else {
            o.try_get::<Option<f64>, _>("price").ok().flatten().or_else(|| o.try_get("stopPrice").ok())
        };
        let clamp = if is_limit_fill_type(&ot) {
            o.try_get::<Option<f64>, _>("price").ok().flatten()
        } else {
            None
        };
        let req = PlaceReq {
            account_id: account_id.clone(),
            symbol: sym.symbol.clone(),
            side,
            order_type: ot.clone(),
            volume: o.try_get("volume").unwrap_or(0.0),
            price: honour,
            stop_price: None,
            sl_price: o.try_get("slPrice").ok(),
            tp_price: o.try_get("tpPrice").ok(),
            time_in_force: None,
            expires_at: None,
            comment: None,
            one_click: None,
            client_order_id: None,
            source: Some("api".into()),
        };
        match self
            .execute_market(tenant_id, &acct, &sym, &req, req.volume, clamp, Some(plan.clone()), true)
            .await
        {
            Ok(fill) => {
                let _ = sqlx::query(
                    r#"UPDATE orders SET status='FILLED'::"OrderStatus", "filledAt"=NOW(), "triggeredAt"=NOW(),
                       "filledVolume"=volume, "avgFillPrice"=$1, "positionId"=$2 WHERE id=$3"#,
                )
                .bind(fill.fill_price)
                .bind(&fill.position_id)
                .bind(order_id)
                .execute(&self.pool)
                .await;
                self.pendings.remove(order_id);
                tracing::info!(
                    target: "exec_audit",
                    "[EXEC] kind={} mode={} cfg_ms={} measured_ms={} order={} fill={:?}",
                    apply_kind, plan.mode, delay_ms, trigger_mono.elapsed().as_millis(), order_id, fill.fill_price
                );
                // FILLED + positionId + avgFillPrice, with the account id the gateway routes by.
                self.emit_order(tenant_id, order_id).await;
            }
            Err(e) if matches!(e.code, crate::error::INSUFFICIENT_MARGIN | crate::error::TRADING_DISABLED | crate::error::INVALID_VOLUME) => {
                let _ = sqlx::query(r#"UPDATE orders SET status='REJECTED'::"OrderStatus", "rejectReason"=$1 WHERE id=$2"#)
                    .bind(&e.message)
                    .bind(order_id)
                    .execute(&self.pool)
                    .await;
                self.pendings.remove(order_id);
                self.emit_order(tenant_id, order_id).await;
            }
            Err(e) => return Err(e),
        }
        Ok(())
    }

    async fn check_protective(self: &Arc<Self>, tenant_id: &str, symbol: &str) -> BtResult<()> {
        let Some(sym) = self.load_symbol(tenant_id, symbol).await? else {
            return Ok(());
        };
        let Some(raw_bid) = self.prices.sell_price(tenant_id, symbol) else {
            return Ok(());
        };
        let Some(raw_ask) = self.prices.buy_price(tenant_id, symbol) else {
            return Ok(());
        };
        let open = self.book.for_symbol(tenant_id, &sym.id);
        for p in open {
            // Already claimed: never sleep on the tick loop. Close only once the
            // original deadline has passed (MARKET ms applied once).
            if p.exec_claim_kind.is_some() || self.claims.has(&p.id) {
                if p.exec_claim_kind.as_deref() == Some("sl")
                    || p.exec_claim_kind.as_deref() == Some("tp")
                    || self.claims.has(&p.id)
                {
                    let rec = self.claims.get(&p.id);
                    let kind = rec
                        .as_ref()
                        .map(|c| c.kind.as_str())
                        .or(p.exec_claim_kind.as_deref())
                        .unwrap_or("sl");
                    if let Some(c) = rec.as_ref() {
                        if Instant::now() < c.deadline {
                            continue;
                        }
                    }
                    let _ = self
                        .close_position(
                            tenant_id,
                            &p.id,
                            None,
                            None,
                            rec.as_ref().and_then(|c| c.level),
                            Some(kind),
                            true,
                            None,
                            false,
                            false,
                            Some(p.account_id.clone()),
                        )
                        .await;
                }
                continue;
            }
            let pricing = self.group_pricing(p.group_id.as_deref(), &sym, tenant_id).await?;
            // Same bid/ask the portal chart sees (Redis tick). Do NOT apply
            // group markup again — that closed BUY SL before the chart line.
            let (bid, ask) = (raw_bid, raw_ask);
            // Trailing stop / break-even first: it can only move the SL in the client's favour, and the
            // SL check below then runs on the SL as it is now.
            let mut p = p;
            if let Some(sl) = self.apply_trailing(&p, bid, ask, sym.digits) {
                p.sl_price = Some(sl);
            }
            let (hit, level) = protective_hit(&p.side, bid, ask, p.sl_price, p.tp_price);
            let Some(hit) = hit else { continue };
            let kind = if hit == "SL" { "sl" } else { "tp" };
            let sl_lvl = p.sl_price.unwrap_or(0.0);
            let tp_lvl = p.tp_price.unwrap_or(0.0);
            let check_ok = if kind == "sl" {
                if p.side.eq_ignore_ascii_case("BUY") {
                    bid <= sl_lvl
                } else {
                    ask >= sl_lvl
                }
            } else if p.side.eq_ignore_ascii_case("BUY") {
                ask >= tp_lvl
            } else {
                bid <= tp_lvl
            };
            tracing::info!(
                target: "sl_exec",
                "[TICK] symbol={} bid={:.5} ask={:.5} raw_bid={:.5} raw_ask={:.5}",
                symbol, bid, ask, raw_bid, raw_ask
            );
            tracing::info!(
                target: "sl_exec",
                "[POSITION] position_id={} side={} sl={:?} tp={:?} status=OPEN",
                p.id, p.side, p.sl_price, p.tp_price
            );
            tracing::info!(
                target: "sl_exec",
                "[SL CHECK] kind={} bid={:.5} ask={:.5} level={:?} result={}",
                kind, bid, ask, level, if check_ok { "TRUE" } else { "FALSE" }
            );
            let trigger_mono = Instant::now();
            let trigger_wall = now_ms();
            let plan = create_plan(&pricing, kind, trigger_mono, trigger_wall);
            let claimed = self.claims.claim(
                &p.id,
                Claim {
                    kind: kind.into(),
                    level,
                    bid,
                    ask,
                    trigger_wall,
                    deadline: plan.deadline,
                    delay_ms: plan.delay_ms,
                },
            );
            if !claimed {
                tracing::warn!(target: "sl_exec", "[SL TRIGGER] position_id={} SKIPPED claim_race", p.id);
                continue;
            }
            tracing::info!(
                target: "sl_exec",
                "[SL TRIGGER] position_id={} kind={} delay_ms={} trigger_wall={}",
                p.id, kind, plan.delay_ms, trigger_wall
            );
            self.book.patch_claim(&p.id, kind);
            let deadline_wall = chrono::Utc::now() + chrono::Duration::milliseconds(i64::from(plan.delay_ms.max(0)));
            let n = sqlx::query(
                r#"UPDATE positions SET "execClaimKind"=$1, "execClaimedAt"=NOW(), "execClaimedBy"=$2,
                   "execTriggerAt"=NOW(), "execDeadlineAt"=$3, "execDelayMs"=$4,
                   "execTriggerBid"=$5, "execTriggerAsk"=$6
                   WHERE id=$7 AND status='OPEN' AND "execClaimedAt" IS NULL"#,
            )
            .bind(kind)
            .bind(crate::engine_id())
            .bind(deadline_wall)
            .bind(plan.delay_ms)
            .bind(bid)
            .bind(ask)
            .bind(&p.id)
            .execute(&self.pool)
            .await?
            .rows_affected();
            if n == 0 {
                self.claims.mark_closed(&p.id);
                tracing::warn!(target: "sl_exec", "[SL TRIGGER] position_id={} DB claim lost", p.id);
                continue;
            }

            // Push closing state immediately so the portal stops painting an OPEN
            // position while bid/ask has already crossed the SL/TP line.
            self.emit(
                tenant_id,
                json!({
                    "kind":"POSITION_UPDATE","tenantId":tenant_id,
                    "position":{
                        "id":p.id,"accountId":p.account_id,"symbolId":p.symbol_id,
                        "side":p.side,"status":"OPEN","closing":true,
                        "execClaimKind":kind,"execDelayMs":plan.delay_ms,
                        "slPrice":p.sl_price,"tpPrice":p.tp_price,
                        "volume":p.volume,"openPrice":p.open_price
                    }
                }),
            )
            .await;

            let close_now = async {
                let t_close_req = now_ms();
                tracing::info!(
                    target: "sl_exec",
                    "[CLOSE REQUEST] position_id={} kind={} t0_trigger={} t_close_req={} wait_ms={}",
                    p.id, kind, trigger_wall, t_close_req, t_close_req.saturating_sub(trigger_wall)
                );
                let res = self
                    .close_position(
                        tenant_id,
                        &p.id,
                        None,
                        None,
                        level,
                        Some(kind),
                        true,
                        None,
                        false,
                        false,
                        Some(p.account_id.clone()),
                    )
                    .await;
                let t_done = now_ms();
                match &res {
                    Ok(r) => tracing::info!(
                        target: "sl_exec",
                        "[CLOSE RESPONSE] position_id={} success=true fill={:?} latency_ms={} [POSITION STATUS] OPEN -> CLOSED",
                        p.id, r.fill_price, t_done.saturating_sub(trigger_wall)
                    ),
                    Err(e) => tracing::error!(
                        target: "sl_exec",
                        "[CLOSE RESPONSE] position_id={} success=false code={} msg={}",
                        p.id, e.code, e.message
                    ),
                }
                res
            };

            if plan.delay_ms <= 0 {
                // News / fast path: close on this tick — no spawn lag.
                let _ = close_now.await;
            } else {
                let eng = Arc::clone(self);
                let tenant = tenant_id.to_string();
                let pid = p.id.clone();
                let acct = p.account_id.clone();
                let kind_owned = kind.to_string();
                let deadline = plan.deadline;
                let delay_ms = plan.delay_ms;
                let t0 = trigger_wall;
                let lvl = level;
                tokio::spawn(async move {
                    crate::policy::wait_until_instant(deadline, delay_ms).await;
                    let t_close_req = now_ms();
                    tracing::info!(
                        target: "sl_exec",
                        "[CLOSE REQUEST] position_id={} kind={} t0_trigger={} t_close_req={} wait_ms={}",
                        pid, kind_owned, t0, t_close_req, t_close_req.saturating_sub(t0)
                    );
                    let res = eng
                        .close_position(
                            &tenant,
                            &pid,
                            None,
                            None,
                            lvl,
                            Some(kind_owned.as_str()),
                            true,
                            None,
                            false,
                            false,
                            Some(acct),
                        )
                        .await;
                    let t_done = now_ms();
                    match res {
                        Ok(r) => tracing::info!(
                            target: "sl_exec",
                            "[CLOSE RESPONSE] position_id={} success=true fill={:?} latency_ms={} [POSITION STATUS] OPEN -> CLOSED",
                            pid, r.fill_price, t_done.saturating_sub(t0)
                        ),
                        Err(e) => tracing::error!(
                            target: "sl_exec",
                            "[CLOSE RESPONSE] position_id={} success=false code={} msg={}",
                            pid, e.code, e.message
                        ),
                    }
                });
            }
        }
        Ok(())
    }

    async fn check_stop_out(&self, tenant_id: &str, symbol: &str) -> BtResult<()> {
        let Some(sym) = self.load_symbol(tenant_id, symbol).await? else {
            return Ok(());
        };
        let accounts = self.book.accounts_for_symbol(tenant_id, &sym.id);
        let now = now_ms();
        let due = crate::policy::stop_out_due(
            accounts,
            |a| self.stop_out_checked.get(a).map(|v| *v).unwrap_or(0),
            now,
        );
        for account_id in due {
            self.stop_out_checked.insert(account_id.clone(), now);
            self.enforce_stop_out(tenant_id, &account_id).await;
        }
        Ok(())
    }

    async fn check_stop_out_near(&self, tenant_id: &str, symbol: &str) -> BtResult<()> {
        if self.stop_out_near.is_empty() {
            return Ok(());
        }
        let Some(sym) = self.load_symbol(tenant_id, symbol).await? else {
            return Ok(());
        };
        let accounts = self.book.accounts_for_symbol(tenant_id, &sym.id);
        let due = crate::policy::stop_out_due_near(accounts, |a| self.stop_out_near.contains(a));
        let now = now_ms();
        for account_id in due {
            self.stop_out_checked.insert(account_id.clone(), now);
            self.enforce_stop_out(tenant_id, &account_id).await;
        }
        Ok(())
    }

    /// Checks one account and, when it is stopped out, closes EVERY open position (the worst first). Once started
    /// it does not stop half way when the price comes back: equity that touched 0 closes them all.
    async fn enforce_stop_out(&self, tenant_id: &str, account_id: &str) {
        // One close-all per account at a time (the per-tick and the once-a-second checks can meet).
        if !self.stop_out_running.insert(account_id.to_string()) {
            return;
        }
        self.enforce_stop_out_inner(tenant_id, account_id).await;
        self.stop_out_running.remove(account_id);
    }

    async fn enforce_stop_out_inner(&self, tenant_id: &str, account_id: &str) {
        let mut skip = HashSet::new();
        let mut triggered = false;
        for _ in 0..64 {
            let Ok(Some(acct)) = self.load_account(tenant_id, account_id).await else {
                return;
            };
            let Ok(views) = self.open_views(tenant_id, account_id, &acct.currency).await else {
                return;
            };
            let agg = compute_aggregates(acct.balance, acct.credit, &views);
            if views.is_empty() {
                self.stop_out_near.remove(account_id);
                return;
            }
            let level = f64::from(acct.stop_out_level);
            if crate::policy::stop_out_near(agg.equity, agg.margin, agg.margin_level, level) {
                self.stop_out_near.insert(account_id.to_string());
            } else {
                self.stop_out_near.remove(account_id);
            }
            if !triggered && !crate::policy::stop_out_needed(agg.equity, agg.margin, agg.margin_level, level) {
                if agg.margin <= 0.0 {
                    return;
                }
                if agg.margin_level <= f64::from(acct.margin_call_level) {
                    self.emit(
                        tenant_id,
                        json!({"kind":"MARGIN_CALL","tenantId":tenant_id,"accountId":account_id,"marginLevel":agg.margin_level}),
                    )
                    .await;
                }
                return;
            }
            triggered = true;
            let Some(worst) = worst_position(&views, &skip) else {
                return;
            };
            self.emit(
                tenant_id,
                json!({"kind":"STOP_OUT","tenantId":tenant_id,"accountId":account_id,"positionId":worst.id}),
            )
            .await;
            if self
                .close_position(tenant_id, &worst.id, None, None, None, None, true, None, false, true, Some(account_id.into()))
                .await
                .is_err()
            {
                skip.insert(worst.id.clone());
            }
        }
    }

    async fn emit_live(&self, tenant_id: &str, symbol: &str) {
        let key = format!("{tenant_id}:{symbol}");
        let now = now_ms();
        if now - self.live_throttle.get(&key).map(|v| *v).unwrap_or(0) < 500 {
            return;
        }
        self.live_throttle.insert(key, now);
        let Ok(Some(sym)) = self.load_symbol(tenant_id, symbol).await else {
            return;
        };
        let mut accounts = Vec::new();
        let mut seen = HashSet::new();
        for listed in self.book.for_symbol(tenant_id, &sym.id) {
            // The list is a copy taken before this loop's awaits: a trade closed (or partly
            // closed) since must not be pushed as OPEN with its old size after its close event.
            let Some(p) = self.book.get(&listed.id) else {
                continue;
            };
            // Already claimed for SL/TP — do not keep pushing OPEN+PnL or the
            // portal will show the trade as active after the stop has fired.
            if p.exec_claim_kind.is_some() || self.claims.has(&p.id) {
                continue;
            }
            // Valued at the client's close price (the group's spread included), like the account figures.
            let gid = self.account_group_id(&p.account_id).await;
            let buy = p.side.eq_ignore_ascii_case("BUY");
            let current = self
                .valuation_pair(tenant_id, gid.as_deref(), symbol)
                .await
                .map(|v| if buy { v.0 } else { v.1 })
                .or_else(|| if buy { self.prices.sell_price(tenant_id, symbol) } else { self.prices.buy_price(tenant_id, symbol) })
                .unwrap_or(p.open_price);
            let spec = spec_of(&sym);
            let conv = self.quote_to_account(tenant_id, &p.account_currency, &spec.quote_currency);
            let profit = position_profit(&p.side, p.volume, p.open_price, current, &spec, conv)
                + p.swap
                + p.commission;
            self.profit_dirty.insert(p.id.clone(), profit);
            self.emit(
                tenant_id,
                json!({
                    "kind":"POSITION_UPDATE","tenantId":tenant_id,
                    "position":{"id":p.id,"accountId":p.account_id,"symbol":symbol,"side":p.side,"status":"OPEN",
                        "volume":p.volume,"openPrice":p.open_price,"currentPrice":current,"profit":profit,
                        "slPrice":p.sl_price,"tpPrice":p.tp_price}
                }),
            )
            .await;
            if seen.insert(p.account_id.clone()) {
                accounts.push((p.account_id.clone(), p.account_currency.clone()));
            }
        }
        self.flush_profits().await;
        let live_ms = std::env::var("ENGINE_ACCOUNT_LIVE_MS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(5000i64)
            .max(1000);
        let mut budget = 2;
        for (account_id, ccy) in accounts {
            if budget <= 0 {
                break;
            }
            let last = self.acct_live_at.get(&account_id).map(|v| *v).unwrap_or(0);
            if now - last < live_ms {
                continue;
            }
            self.acct_live_at.insert(account_id.clone(), now);
            budget -= 1;
            let Ok(Some(acct)) = self.load_account(tenant_id, &account_id).await else {
                continue;
            };
            let Ok(views) = self.open_views(tenant_id, &account_id, &ccy).await else {
                continue;
            };
            let after = compute_aggregates(acct.balance, acct.credit, &views);
            let snap = Snapshot {
                account_id: acct.id.clone(),
                login: acct.login,
                currency: acct.currency,
                leverage: acct.leverage,
                balance: acct.balance,
                credit: acct.credit,
                equity: after.equity,
                margin: after.margin,
                free_margin: after.free_margin,
                margin_level: after.margin_level,
                floating_pl: after.floating_pl,
                reserved_withdraw: acct.reserved_withdraw,
                ts: now,
            };
            self.emit(tenant_id, json!({"kind":"ACCOUNT_UPDATE","tenantId":tenant_id,"account": snap.json()}))
                .await;
        }
    }

    async fn flush_profits(&self) {
        let mut last = self.last_profit_flush.lock().await;
        if last.elapsed().as_millis() < 2000 {
            return;
        }
        *last = Instant::now();
        drop(last);
        let rows: Vec<(String, f64)> = self.profit_dirty.iter().map(|e| (e.key().clone(), *e.value())).collect();
        self.profit_dirty.clear();
        for (id, profit) in rows {
            let _ = sqlx::query(r#"UPDATE positions SET profit=$1 WHERE id=$2 AND status='OPEN'"#)
                .bind(profit)
                .bind(id)
                .execute(&self.pool)
                .await;
        }
    }
}
