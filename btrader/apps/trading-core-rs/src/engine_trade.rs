use crate::books::PendingRow;
use crate::calc::{
    apply_markup, compute_aggregates, free_margin_for_new_trades, instant_honours, normalize_volume, point_size, protective_close_price,
    protective_honours_level, required_margin, round_price, snap_volume, split_position_charges,
};
use crate::engine::{Engine, ExecResult, PlaceReq};
use crate::error::{
    BtError, BtResult, INSUFFICIENT_MARGIN, INVALID_PRICE, INVALID_VOLUME, NO_PRICE, ORDER_NOT_FOUND,
    POSITION_NOT_FOUND, RATE_LIMITED, STOPS_TOO_CLOSE,
};
use crate::models::{account_from_row, now_ms, AccountRow, Snapshot, SymbolRow, ACCOUNT_SELECT};
use crate::policy::{audit_comment, close_apply_kind, close_requires_live_quote, create_plan, wait_for_deadline};
use crate::sessions::{parse_sessions, session_closes_at};
use crate::trigger::{pending_fires, PendingAction};
use chrono::{DateTime, Utc};
use serde_json::json;
use sqlx::Row;
use std::sync::Arc;
use std::time::Instant;
use uuid::Uuid;

/// What a client's Close All did: how many positions were closed and which were skipped (blocked
/// symbol or a failed close) with the reason for each.
pub struct CloseAllResult {
    pub closed: i64,
    pub skipped: Vec<(String, BtError)>,
    /// Which positions the request covered (everything, unless the client asked for the profitable / losing ones).
    pub scope: CloseScope,
}

/// Which of an account's open positions a client's Close All covers. [All] is the original behaviour; the other two
/// are MT5's "Close Profitable / Losing Positions" bulk operations. They run through the very same routine: the same
/// group `closeAll` delay (once for the whole action), the same market / live-price checks and the same closing code.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CloseScope {
    All,
    Profitable,
    Losing,
}

impl CloseScope {
    /// `None`, "" and "all" are the original Close All; anything else that is not a known scope is refused.
    pub fn parse(s: Option<&str>) -> BtResult<Self> {
        match s.map(|v| v.trim().to_ascii_lowercase()).as_deref() {
            None | Some("") | Some("all") => Ok(Self::All),
            Some("profitable") => Ok(Self::Profitable),
            Some("losing") => Ok(Self::Losing),
            Some(other) => Err(BtError::new(crate::error::VALIDATION, format!("unknown close scope '{other}'"))),
        }
    }

    /// Whether a position with this live floating profit / loss (account currency, swap and commission included, as
    /// in equity) is covered. It is judged on the cents a client sees, so a position at exactly 0.00 is neither
    /// profitable nor losing.
    pub fn includes(self, floating: f64) -> bool {
        let cents = (floating * 100.0).round();
        match self {
            Self::All => true,
            Self::Profitable => cents > 0.0,
            Self::Losing => cents < 0.0,
        }
    }

    fn word(self) -> &'static str {
        match self {
            Self::All => "open",
            Self::Profitable => "profitable",
            Self::Losing => "losing",
        }
    }
}

impl CloseAllResult {
    /// The exact outcome for the client, e.g.
    /// "3 positions closed, 2 skipped because the market is closed or live pricing is unavailable."
    pub fn message(&self) -> String {
        let n = |v: i64| if v == 1 { "position".to_string() } else { "positions".to_string() };
        let skipped = self.skipped.len() as i64;
        if self.scope != CloseScope::All && self.closed == 0 && skipped == 0 {
            return format!("No {} positions to close.", self.scope.word());
        }
        if skipped == 0 {
            return format!("{} {} closed.", self.closed, n(self.closed));
        }
        let all_blocked = self
            .skipped
            .iter()
            .all(|(_, e)| e.code == crate::error::MARKET_CLOSED || e.code == crate::error::NO_PRICE);
        let why = if all_blocked {
            "because the market is closed or live pricing is unavailable"
        } else {
            "because they could not be closed"
        };
        format!("{} {} closed, {} skipped {}.", self.closed, n(self.closed), skipped, why)
    }

    pub fn json(&self) -> serde_json::Value {
        serde_json::json!({
            "closed": self.closed,
            "skipped": self.skipped.len(),
            "skippedDetails": self.skipped.iter().map(|(sym, e)| serde_json::json!({
                "symbol": sym, "code": e.code, "message": e.message,
            })).collect::<Vec<_>>(),
            "message": self.message(),
            "scope": match self.scope {
                CloseScope::All => "all",
                CloseScope::Profitable => "profitable",
                CloseScope::Losing => "losing",
            },
        })
    }
}

impl Engine {
    /// Publish the FULL current state of an order, read back from the database, so
    /// clients can redraw it without a refetch. It carries `accountId` because the
    /// ws-gateway routes order events to the sockets watching that account; events
    /// without it were silently dropped, which left pending lines stale on screen.
    pub(crate) async fn emit_order(&self, tenant_id: &str, order_id: &str) {
        let row = sqlx::query(
            r#"SELECT o.id, o."accountId" AS "accountId", o.side::text AS side, o.type::text AS type,
                      o.status::text AS status, o.volume::float8 AS volume, o.price::float8 AS price,
                      o."stopPrice"::float8 AS "stopPrice", o."slPrice"::float8 AS "slPrice",
                      o."tpPrice"::float8 AS "tpPrice", o."positionId" AS "positionId",
                      o."avgFillPrice"::float8 AS "avgFillPrice", o."rejectReason" AS "rejectReason", s.symbol
               FROM orders o JOIN symbols s ON s.id = o."symbolId"
               WHERE o.id = $1 AND o."tenantId" = $2"#,
        )
        .bind(order_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await;
        let Ok(Some(r)) = row else { return };
        let order = json!({
            "id": order_id,
            "accountId": r.try_get::<String, _>("accountId").unwrap_or_default(),
            "symbol": r.try_get::<String, _>("symbol").unwrap_or_default(),
            "side": r.try_get::<String, _>("side").unwrap_or_default(),
            "type": r.try_get::<String, _>("type").unwrap_or_default(),
            "status": r.try_get::<String, _>("status").unwrap_or_default(),
            "volume": r.try_get::<Option<f64>, _>("volume").ok().flatten(),
            "price": r.try_get::<Option<f64>, _>("price").ok().flatten(),
            "stopPrice": r.try_get::<Option<f64>, _>("stopPrice").ok().flatten(),
            "slPrice": r.try_get::<Option<f64>, _>("slPrice").ok().flatten(),
            "tpPrice": r.try_get::<Option<f64>, _>("tpPrice").ok().flatten(),
            "positionId": r.try_get::<Option<String>, _>("positionId").ok().flatten(),
            "avgFillPrice": r.try_get::<Option<f64>, _>("avgFillPrice").ok().flatten(),
            "rejectReason": r.try_get::<Option<String>, _>("rejectReason").ok().flatten(),
        });
        self.emit(tenant_id, json!({"kind": "ORDER_UPDATE", "tenantId": tenant_id, "order": order})).await;
    }

    /// SL / TP of a pending order must sit on the protective side of ITS entry price
    /// (buy: SL below, TP above; sell: the reverse).
    fn assert_pending_protective(order_type: &str, side: &str, entry: f64, sl: Option<f64>, tp: Option<f64>) -> BtResult<()> {
        let t = order_type.to_ascii_uppercase();
        let buy = t.starts_with("BUY") || (!t.starts_with("SELL") && side.eq_ignore_ascii_case("BUY"));
        if let Some(sl) = sl {
            if !(sl > 0.0) {
                return Err(BtError::new(INVALID_PRICE, "stop loss must be positive"));
            }
            if buy && !(sl < entry) {
                return Err(BtError::new(INVALID_PRICE, format!("Stop loss must be below the entry price ({entry})")));
            }
            if !buy && !(sl > entry) {
                return Err(BtError::new(INVALID_PRICE, format!("Stop loss must be above the entry price ({entry})")));
            }
        }
        if let Some(tp) = tp {
            if !(tp > 0.0) {
                return Err(BtError::new(INVALID_PRICE, "take profit must be positive"));
            }
            if buy && !(tp > entry) {
                return Err(BtError::new(INVALID_PRICE, format!("Take profit must be above the entry price ({entry})")));
            }
            if !buy && !(tp < entry) {
                return Err(BtError::new(INVALID_PRICE, format!("Take profit must be below the entry price ({entry})")));
            }
        }
        Ok(())
    }

    pub(crate) async fn place_pending(
        self: &Arc<Self>,
        tenant_id: &str,
        account: &AccountRow,
        sym: &SymbolRow,
        req: PlaceReq,
        volume: f64,
    ) -> BtResult<ExecResult> {
        let trigger_price = req.stop_price.or(req.price);
        let Some(trigger_price) = trigger_price else {
            return Err(BtError::new(INVALID_PRICE, "pending order needs price"));
        };
        self.assert_pending_trigger(tenant_id, &req.symbol, &req.order_type, &req.side, trigger_price, sym)?;
        // STOP_LIMIT: limit on the correct side of the stop; SL / TP judged from the limit (the fill price).
        let protective_ref = crate::trigger::pending_reference_price(&req.order_type, &req.side, req.stop_price, req.price)
            .map_err(|m| BtError::new(INVALID_PRICE, m))?
            .unwrap_or(trigger_price);
        Self::assert_pending_protective(&req.order_type, &req.side, protective_ref, req.sl_price, req.tp_price)?;
        let tif = req.time_in_force.clone().unwrap_or_else(|| "GTC".into()).to_ascii_uppercase();
        let mut expires_at = req
            .expires_at
            .as_ref()
            .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
            .map(|d| d.with_timezone(&Utc));
        if tif == "DAY" && expires_at.is_none() {
            let sessions = parse_sessions(sym.trading_sessions.as_ref());
            expires_at = Some(session_closes_at(&sessions, &sym.class, Utc::now()));
        }
        let spec = crate::calc::SymbolCalcSpec {
            digits: sym.digits,
            pip_size: sym.pip_size,
            contract_size: sym.contract_size,
            margin_rate: sym.margin_rate,
            margin_percent: sym.margin_percent,
            quote_currency: sym.quote_currency.clone(),
            base_currency: sym.base_currency.clone(),
        };
        let conv = self.quote_to_account_strict(tenant_id, &account.currency, &spec.quote_currency)?;
        let est = required_margin(volume, &spec, trigger_price, f64::from(account.leverage), conv);
        let views = self.open_views(tenant_id, &account.id, &account.currency).await?;
        let agg = compute_aggregates(account.balance, account.credit, &views);
        let available = free_margin_for_new_trades(agg.free_margin, account.reserved_withdraw);
        if available < est {
            return Err(BtError::new(
                INSUFFICIENT_MARGIN,
                format!("insufficient free margin for pending order: need ~{est}, available {available}"),
            ));
        }
        let order_id = Uuid::new_v4().to_string();
        sqlx::query(
            r#"INSERT INTO orders (
                 id, "tenantId", "accountId", "symbolId", side, type, status, "timeInForce", volume,
                 price, "stopPrice", "requestedPrice", "slPrice", "tpPrice", "expiresAt", "slippagePoints",
                 comment, source, "clientOrderId", "stopTriggered", "updatedAt"
               ) VALUES (
                 $1,$2,$3,$4,$5::"OrderSide",$6::"OrderType",'PENDING'::"OrderStatus",$7::"TimeInForce",
                 $8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,false,NOW()
               )"#,
        )
        .bind(&order_id)
        .bind(tenant_id)
        .bind(&account.id)
        .bind(&sym.id)
        .bind(&req.side)
        .bind(&req.order_type)
        .bind(&tif)
        .bind(volume)
        .bind(req.price)
        .bind(req.stop_price)
        .bind(req.price.or(req.stop_price))
        .bind(req.sl_price)
        .bind(req.tp_price)
        .bind(expires_at)
        .bind(sym.slippage_points)
        .bind(&req.comment)
        .bind(req.source.as_deref().unwrap_or("api"))
        .bind(&req.client_order_id)
        .execute(&self.pool)
        .await?;

        let bid = self.prices.sell_price(tenant_id, &req.symbol);
        let ask = self.prices.buy_price(tenant_id, &req.symbol);
        let action = if let (Some(bid), Some(ask)) = (bid, ask) {
            pending_fires(&req.order_type, &req.side, bid, ask, trigger_price, req.stop_price, req.price, false)
        } else {
            PendingAction::None
        };
        if (tif == "IOC" || tif == "FOK") && action != PendingAction::Fill {
            let st = if tif == "FOK" { "REJECTED" } else { "CANCELLED" };
            sqlx::query(r#"UPDATE orders SET status=$1::"OrderStatus", "rejectReason"=$2 WHERE id=$3"#)
                .bind(st)
                .bind("IOC/FOK not immediately marketable")
                .bind(&order_id)
                .execute(&self.pool)
                .await?;
            return Ok(ExecResult {
                accepted: false,
                order_id: Some(order_id),
                position_id: None,
                status: st.into(),
                fill_price: None,
                filled_volume: None,
                reason: Some("not immediately marketable".into()),
                account: None,
            });
        }
        self.pendings.upsert(PendingRow {
            id: order_id.clone(),
            tenant_id: tenant_id.into(),
            account_id: account.id.clone(),
            symbol_id: sym.id.clone(),
            side: req.side.clone(),
            order_type: req.order_type.clone(),
            status: "PENDING".into(),
            volume,
            price: req.price,
            stop_price: req.stop_price,
            sl_price: req.sl_price,
            tp_price: req.tp_price,
            expires_at,
            updated_at: Utc::now(),
            stop_triggered: false,
        });
        if action == PendingAction::Fill {
            let n = sqlx::query(
                r#"UPDATE orders SET status='PARTIAL'::"OrderStatus", "triggeredAt"=NOW()
                   WHERE id=$1 AND status IN ('PENDING','PARTIAL')"#,
            )
            .bind(&order_id)
            .execute(&self.pool)
            .await?
            .rows_affected();
            if n > 0 {
                self.pendings.patch(&order_id, Some("PARTIAL"), None);
                self.start_pending_fill(tenant_id, &order_id);
            }
        }
        self.emit_order(tenant_id, &order_id).await;
        Ok(ExecResult {
            accepted: true,
            order_id: Some(order_id),
            position_id: None,
            status: "PENDING".into(),
            fill_price: None,
            filled_volume: None,
            reason: None,
            account: None,
        })
    }

    fn assert_pending_trigger(
        &self,
        tenant_id: &str,
        symbol: &str,
        order_type: &str,
        side: &str,
        trigger_price: f64,
        sym: &SymbolRow,
    ) -> BtResult<()> {
        if !(trigger_price > 0.0) {
            return Err(BtError::new(INVALID_PRICE, "entry price must be positive"));
        }
        let bid = self.prices.sell_price(tenant_id, symbol);
        let ask = self.prices.buy_price(tenant_id, symbol);
        let (Some(bid), Some(ask)) = (bid, ask) else {
            return Err(BtError::new(NO_PRICE, "no live price for pending order"));
        };
        let t = order_type.to_ascii_uppercase();
        let s = side.to_ascii_uppercase();
        let is_buy = t == "BUY_LIMIT" || t == "BUY_STOP" || (s == "BUY" && matches!(t.as_str(), "LIMIT" | "STOP" | "STOP_LIMIT"));
        if t == "BUY_LIMIT" || (t == "LIMIT" && is_buy) {
            if !(trigger_price < ask) {
                return Err(BtError::new(INVALID_PRICE, format!("Buy Limit must be below Ask ({ask})")));
            }
        } else if t == "BUY_STOP" || (t == "STOP" && is_buy) || (t == "STOP_LIMIT" && is_buy) {
            if !(trigger_price > ask) {
                return Err(BtError::new(INVALID_PRICE, format!("Buy Stop must be above Ask ({ask})")));
            }
        } else if t == "SELL_LIMIT" || (t == "LIMIT" && !is_buy) {
            if !(trigger_price > bid) {
                return Err(BtError::new(INVALID_PRICE, format!("Sell Limit must be above Bid ({bid})")));
            }
        } else if t == "SELL_STOP" || (t == "STOP" && !is_buy) || (t == "STOP_LIMIT" && !is_buy) {
            if !(trigger_price < bid) {
                return Err(BtError::new(INVALID_PRICE, format!("Sell Stop must be below Bid ({bid})")));
            }
        }
        if sym.stops_level > 0 {
            let market = if is_buy { ask } else { bid };
            let min_dist = f64::from(sym.stops_level) * point_size(sym.digits);
            if (trigger_price - market).abs() < min_dist {
                return Err(BtError::new(
                    STOPS_TOO_CLOSE,
                    format!("entry too close to market (min {} points)", sym.stops_level),
                ));
            }
        }
        Ok(())
    }

    pub async fn close_position(
        &self,
        tenant_id: &str,
        position_id: &str,
        close_volume: Option<f64>,
        close_price_override: Option<f64>,
        protective_level: Option<f64>,
        protective_kind: Option<&str>,
        skip_delay: bool,
        require_account_id: Option<&str>,
        close_all: bool,
        floor_balance: bool,
        account_id_hint: Option<String>,
    ) -> BtResult<ExecResult> {
        let account_id = if let Some(a) = account_id_hint {
            a
        } else {
            let row = sqlx::query(r#"SELECT "accountId" FROM positions WHERE id=$1 AND "tenantId"=$2 AND status='OPEN'"#)
                .bind(position_id)
                .bind(tenant_id)
                .fetch_optional(&self.pool)
                .await?
                .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;
            row.try_get("accountId").unwrap_or_default()
        };
        // A client closing a position needs an open market and a live price. SL / TP triggers (a
        // protective kind), stop-out (floor_balance) and the dealer's manual-price close are not
        // client actions and are not held up by this.
        if protective_kind.is_none() && !floor_balance && close_price_override.is_none() {
            self.assert_client_action_for_position(tenant_id, position_id).await?;
        }
        // Wait the group's CURRENT delay for this close kind before taking the account lock.
        let t0 = Instant::now();
        let mut prewaited = false;
        if !skip_delay && !floor_balance && close_price_override.is_none() {
            if let Some(kind) = close_apply_kind(protective_kind, close_all, floor_balance, false) {
                prewaited = self.pre_wait(tenant_id, &account_id, kind).await?;
            }
        }
        let pid = position_id.to_string();
        let tenant = tenant_id.to_string();
        let req_acct = require_account_id.map(|s| s.to_string());
        let pk = protective_kind.map(|s| s.to_string());
        let res = self.with_account(&account_id, || {
            self.close_exclusive(
                tenant.clone(),
                pid.clone(),
                close_volume,
                close_price_override,
                protective_level,
                pk.clone(),
                skip_delay,
                req_acct.clone(),
                close_all,
                floor_balance,
                prewaited,
            )
        })
        .await;
        if let (Ok(r), true) = (&res, prewaited) {
            tracing::info!(
                target: "exec_audit",
                "[EXEC] kind={} account={} measured_ms={} fill={:?}",
                close_apply_kind(protective_kind, close_all, floor_balance, false).unwrap_or("close"),
                account_id, t0.elapsed().as_millis(), r.fill_price
            );
        }
        res
    }

    async fn close_exclusive(
        &self,
        tenant_id: String,
        position_id: String,
        close_volume: Option<f64>,
        override_px: Option<f64>,
        protective_level: Option<f64>,
        protective_kind: Option<String>,
        skip_delay: bool,
        require_account_id: Option<String>,
        close_all: bool,
        floor_balance: bool,
        prewaited: bool,
    ) -> BtResult<ExecResult> {
        let row = sqlx::query(
            r#"SELECT p.id, p."accountId", p."symbolId", p.side::text AS side, p.volume::float8 AS volume,
                      p."openPrice"::float8 AS "openPrice", p."coveredVolume"::float8 AS "coveredVolume",
                      p.swap::float8 AS swap, p.commission::float8 AS commission,
                      p."slPrice"::float8 AS "slPrice", p."tpPrice"::float8 AS "tpPrice", p."openedAt",
                      to_char(p."openedAt", 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') AS "openedIso",
                      p."openSpreadPoints", p."spreadCostPerLot"::float8 AS "spreadCostPerLot",
                      p."commissionPerLot"::float8 AS "commissionPerLot",
                      (SELECT g.name FROM trading_groups g WHERE g.id = a."groupId") AS "groupName",
                      a.currency, a.leverage, a."groupId", a.balance::float8 AS balance, a.credit::float8 AS credit, a.login,
                      s.symbol, s.digits, s."pipSize"::float8 AS "pipSize", s."contractSize"::float8 AS "contractSize",
                      s."marginRate"::float8 AS "marginRate", s."marginPercent"::float8 AS "marginPercent",
                      s."quoteCurrency", s."baseCurrency", s."minLot"::float8 AS "minLot", s."lotStep"::float8 AS "lotStep",
                      s.id AS sid, s."groupId" AS "symGroupId", s.class::text AS class, s."spreadMarkup", s."newsMode",
                      s."newsSpreadPoints", s."forceBook"::text AS "forceBook", s.enabled, s."slippagePoints",
                      s."stopsLevel", s."newsHaltOpens", s."tenantId",
                      CASE WHEN jsonb_typeof(s."tradingSessions"::jsonb) = 'array' AND jsonb_array_length(s."tradingSessions"::jsonb) > 0
            THEN s."tradingSessions"::jsonb
            WHEN s."brokerSessionsAt" > now() - interval '3 days' THEN s."brokerSessions"::jsonb
       END AS "tradingSessions"
               FROM positions p
               JOIN accounts a ON a.id = p."accountId"
               JOIN symbols s ON s.id = p."symbolId"
               WHERE p.id=$1 AND p."tenantId"=$2 AND p.status='OPEN'"#,
        )
        .bind(&position_id)
        .bind(&tenant_id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;

        let account_id: String = row.try_get("accountId").unwrap_or_default();
        if let Some(req) = require_account_id {
            if req != account_id {
                return Err(BtError::new(crate::error::VALIDATION, "position access denied"));
            }
        }
        if !floor_balance && protective_kind.is_none() && !skip_delay && !close_all && !self.allow_rate(&account_id) {
            return Err(BtError::new(RATE_LIMITED, "order rate limit"));
        }

        let side: String = row.try_get("side").unwrap_or_default();
        let symbol: String = row.try_get("symbol").unwrap_or_default();
        let digits: i32 = row.try_get("digits").unwrap_or(5);
        let group_id: Option<String> = row.try_get("groupId").ok();
        let spec = crate::calc::SymbolCalcSpec {
            digits,
            pip_size: row.try_get("pipSize").unwrap_or(0.0001),
            contract_size: row.try_get("contractSize").unwrap_or(100_000.0),
            margin_rate: row.try_get("marginRate").unwrap_or(1.0),
            margin_percent: row.try_get("marginPercent").ok(),
            quote_currency: row.try_get("quoteCurrency").unwrap_or_else(|_| "USD".into()),
            base_currency: row.try_get("baseCurrency").unwrap_or_else(|_| "USD".into()),
        };
        let dummy_sym = SymbolRow {
            id: row.try_get("sid").unwrap_or_default(),
            tenant_id: tenant_id.clone(),
            symbol: symbol.clone(),
            class: row.try_get("class").unwrap_or_else(|_| "FOREX".into()),
            enabled: true,
            digits,
            pip_size: spec.pip_size,
            contract_size: spec.contract_size,
            min_lot: row.try_get("minLot").unwrap_or(0.01),
            max_lot: 100.0,
            lot_step: row.try_get("lotStep").unwrap_or(0.01),
            margin_rate: spec.margin_rate,
            margin_percent: spec.margin_percent,
            quote_currency: spec.quote_currency.clone(),
            base_currency: spec.base_currency.clone(),
            slippage_points: row.try_get("slippagePoints").unwrap_or(0),
            spread_markup: row.try_get("spreadMarkup").unwrap_or(0),
            stops_level: 0,
            news_mode: row.try_get("newsMode").unwrap_or(false),
            news_spread_points: row.try_get("newsSpreadPoints").unwrap_or(0),
            news_halt_opens: false,
            force_book: row.try_get("forceBook").ok(),
            group_id: row.try_get("symGroupId").ok(),
            trading_sessions: None,
        };

        let pricing = if override_px.is_none() {
            Some(self.group_pricing(group_id.as_deref(), &dummy_sym, &tenant_id).await?)
        } else {
            None
        };
        let apply_kind = close_apply_kind(
            protective_kind.as_deref(),
            close_all,
            floor_balance,
            override_px.is_some(),
        );
        let plan = if let (Some(p), Some(kind)) = (pricing.as_ref(), apply_kind) {
            Some(create_plan(p, kind, Instant::now(), now_ms()))
        } else {
            None
        };
        if pricing.is_some() && !skip_delay && !prewaited && !floor_balance && override_px.is_none() {
            wait_for_deadline(plan.as_ref()).await;
        }

        // A client's close (manual close, Close All) re-checks, after its delay, that the quote is still live - the
        // same rule an open applies. SL / TP, stop-out and a dealer's price are not held up by it.
        if close_requires_live_quote(protective_kind.as_deref(), floor_balance, override_px.is_some(), crate::guard::is_staff_action()) {
            self.live_price_gate(&tenant_id, &symbol, true).into_result()?;
        }
        let px = if let Some(o) = override_px.filter(|v| *v > 0.0) {
            o
        } else if side.eq_ignore_ascii_case("BUY") {
            self.prices.sell_price(&tenant_id, &symbol).ok_or_else(|| BtError::new(NO_PRICE, "no price"))?
        } else {
            self.prices.buy_price(&tenant_id, &symbol).ok_or_else(|| BtError::new(NO_PRICE, "no price"))?
        };
        let mut close_px = px;
        if override_px.is_none() {
            if let Some(pricing) = pricing.as_ref() {
                // Commission only = zero total spread: the close is at the middle of the live quote, as the open was.
                if let Some(mid) = self
                    .prices
                    .get(&tenant_id, &symbol)
                    .and_then(|t| crate::calc::zero_spread_px(pricing, t.bid, t.ask, digits))
                {
                    close_px = mid;
                }
                let base_px = close_px;
                // The group's spread rule applied to the quote as it is now.
                let group_markup = match self.prices.get(&tenant_id, &symbol) {
                    Some(t) => crate::calc::group_markup_for_quote(pricing, t.bid, t.ask, digits),
                    None => pricing.markup_points,
                };
                // Instant + checked kind: exact price, no group slippage (markup stays).
                let slip_points = if apply_kind.is_some_and(|k| instant_honours(pricing, k)) {
                    0.0
                } else {
                    pricing.slippage_points
                };
                // The SL / TP level is the TRIGGER (when the protection fires, decided on the tick). It is the fill
                // price only for Instant execution on a ticked kind. Under Market execution the close is priced
                // after the delay from the live quote: slippage works against the client, but a price that moved
                // back in the client's favour is not paid out (a BUY closes at the lower of live and level).
                let honour_prot = protective_kind
                    .as_ref()
                    .is_some_and(|k| protective_honours_level(pricing, k));
                if let Some(lvl) = protective_level.filter(|v| *v > 0.0) {
                    if honour_prot {
                        close_px = lvl;
                    } else {
                        let close_side = if side.eq_ignore_ascii_case("BUY") { "SELL" } else { "BUY" };
                        let total = group_markup + slip_points;
                        if total != 0.0 {
                            close_px = apply_markup(close_side, base_px, total, digits);
                        }
                        close_px = protective_close_price(
                            &side,
                            protective_kind.as_deref().is_some_and(|k| k.eq_ignore_ascii_case("tp")),
                            close_px,
                            lvl,
                        );
                    }
                } else {
                    let close_side = if side.eq_ignore_ascii_case("BUY") { "SELL" } else { "BUY" };
                    let total = group_markup + slip_points;
                    if total != 0.0 {
                        close_px = apply_markup(close_side, base_px, total, digits);
                    }
                }
            }
        }
        let close_price = round_price(close_px, digits);
        let conv = self.quote_to_account(&tenant_id, &row.try_get::<String, _>("currency").unwrap_or_else(|_| "USD".into()), &spec.quote_currency);
        let _currency: String = row.try_get("currency").unwrap_or_else(|_| "USD".into());
        let leverage: i32 = row.try_get("leverage").unwrap_or(100);
        let login: String = row.try_get("login").unwrap_or_default();
        let _credit: f64 = row.try_get("credit").unwrap_or(0.0);
        let min_lot: f64 = dummy_sym.min_lot;
        let lot_step: f64 = dummy_sym.lot_step;
        let open_price: f64 = row.try_get("openPrice").unwrap_or(0.0);

        let mut tx = self.pool.begin().await?;
        sqlx::query("SELECT id FROM accounts WHERE id = $1 FOR UPDATE")
            .bind(&account_id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("SELECT id FROM positions WHERE id = $1 FOR UPDATE")
            .bind(&position_id)
            .execute(&mut *tx)
            .await?;
        let fresh = sqlx::query(
            r#"SELECT volume::float8 AS volume, "coveredVolume"::float8 AS "coveredVolume",
                      swap::float8 AS swap, commission::float8 AS commission, side::text AS side,
                      "openPrice"::float8 AS "openPrice"
               FROM positions WHERE id=$1 AND status='OPEN'"#,
        )
        .bind(&position_id)
        .fetch_optional(&mut *tx)
        .await?
        .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;
        let acct = sqlx::query(&format!("{ACCOUNT_SELECT} WHERE id=$1"))
            .bind(&account_id)
            .fetch_one(&mut *tx)
            .await?;
        let acct = account_from_row(&acct);
        let open_vol: f64 = fresh.try_get("volume").unwrap_or(0.0);
        let mut vol = close_volume
            .map(|v| normalize_volume(v, min_lot, open_vol, lot_step))
            .unwrap_or(open_vol);
        if vol > open_vol {
            vol = open_vol;
        }
        if !(vol > 0.0) {
            return Err(BtError::new(INVALID_VOLUME, "close volume must be positive"));
        }
        let partial = vol < open_vol;
        let covered_before: f64 = fresh.try_get("coveredVolume").unwrap_or(0.0);
        let cover_to_close = if open_vol > 0.0 {
            covered_before.min(round_lots_local((covered_before * vol) / open_vol, lot_step))
        } else {
            0.0
        };
        let swap: f64 = fresh.try_get("swap").unwrap_or(0.0);
        let commission: f64 = fresh.try_get("commission").unwrap_or(0.0);
        let charges = split_position_charges(swap, commission, vol, open_vol);
        // Cashback: what the lots closed here paid. Null cost data (a position opened before it was recorded) is
        // sent as null, so the CRM can tell "not known" from "paid nothing".
        let cost_spread = row.try_get::<Option<f64>, _>("spreadCostPerLot").ok().flatten().map(|c| c * vol);
        let cost_commission = row
            .try_get::<Option<f64>, _>("commissionPerLot")
            .ok()
            .flatten()
            .map(|c| c * vol + (-charges.1).max(0.0));
        let realized = crate::calc::position_profit(&side, vol, open_price, close_price, &spec, conv)
            + charges.0
            + charges.1;
        let mut new_balance = acct.balance + realized;
        let deal_id = Uuid::new_v4().to_string();
        let comment = audit_comment(plan.as_ref(), json!({"fillPrice": close_price, "result": "closed", "partial": partial}));
        sqlx::query(
            r#"INSERT INTO deals (id, "tenantId", "accountId", "positionId", "symbolId", type, side, volume, price, profit, swap, commission, "balanceAfter", comment)
               VALUES ($1,$2,$3,$4,$5,$6::"DealType",$7::"OrderSide",$8,$9,$10,$11,$12,$13,$14)"#,
        )
        .bind(&deal_id)
        .bind(&tenant_id)
        .bind(&account_id)
        .bind(&position_id)
        .bind(&dummy_sym.id)
        .bind(if partial { "PARTIAL_CLOSE" } else { "CLOSE" })
        .bind(&side)
        .bind(vol)
        .bind(close_price)
        // Record the three parts the way MT5 lists them: price result in `profit`, the
        // realized swap and commission in their own columns. They add up to `realized`,
        // the amount that actually moves the balance.
        .bind(realized - charges.0 - charges.1)
        .bind(charges.0)
        .bind(charges.1)
        .bind(new_balance)
        .bind(&comment)
        .execute(&mut *tx)
        .await?;
        if partial {
            let remaining = open_vol - vol;
            let new_margin = required_margin(remaining, &spec, open_price, f64::from(leverage), conv);
            sqlx::query(
                r#"UPDATE positions SET volume=$1, "marginUsed"=$2, "coveredVolume"=$3, swap=$4, commission=$5 WHERE id=$6"#,
            )
            .bind(remaining)
            .bind(new_margin)
            .bind((covered_before - cover_to_close).max(0.0))
            .bind(charges.2)
            .bind(charges.3)
            .bind(&position_id)
            .execute(&mut *tx)
            .await?;
        } else {
            sqlx::query(
                r#"UPDATE positions SET status='CLOSED'::"PositionStatus", volume=0, "coveredVolume"=0,
                   "closePrice"=$1, profit=$2, "marginUsed"=0, "closedAt"=NOW() WHERE id=$3"#,
            )
            .bind(close_price)
            .bind(realized)
            .bind(&position_id)
            .execute(&mut *tx)
            .await?;
        }
        let views = self.open_views_tx(&mut tx, &tenant_id, &account_id, &acct.currency).await?;
        // Negative balance protection (see [`crate::policy::negative_balance_correction`]): recorded like an admin
        // correction - a BALANCE deal and a CORRECTION adjustment - so statements and reports show it.
        // Only for an account that was not already below zero before this run of trading (the client's existing
        // negative balance is never lifted to 0). Looked up only in the rare case the protection would apply.
        let mut nbp_on = crate::policy::negative_balance_protection_enabled();
        if nbp_on && views.is_empty() && new_balance < -1e-8 {
            let before: Option<f64> = sqlx::query_scalar(crate::policy::BALANCE_BEFORE_TRADING_SQL)
                .bind(&account_id)
                .fetch_one(&mut *tx)
                .await?;
            if !crate::policy::negative_balance_protection_applies(before) {
                tracing::warn!(account = %account_id, ?before, balance = new_balance, "negative balance protection: not applied, already negative before trading");
                nbp_on = false;
            }
        }
        if let Some(fix) = crate::policy::negative_balance_correction(new_balance, !views.is_empty(), nbp_on) {
            let fix_deal = Uuid::new_v4().to_string();
            sqlx::query(
                r#"INSERT INTO deals (id, "tenantId", "accountId", type, profit, "balanceAfter", comment)
                   VALUES ($1,$2,$3,'BALANCE'::"DealType",0,0,$4)"#,
            )
            .bind(&fix_deal)
            .bind(&tenant_id)
            .bind(&account_id)
            .bind("Negative balance protection")
            .execute(&mut *tx)
            .await?;
            sqlx::query(
                r#"INSERT INTO balance_adjustments (id, "tenantId", "accountId", type, amount, currency, comment, "performedBy", "dealId")
                   VALUES ($1,$2,$3,'CORRECTION'::"AdjustmentType",$4,$5,$6,'system:negative-balance-protection',$7)"#,
            )
            .bind(Uuid::new_v4().to_string())
            .bind(&tenant_id)
            .bind(&account_id)
            .bind(fix)
            .bind(&acct.currency)
            .bind(format!("Negative balance protection: {:.2} absorbed after closing position {}", fix, position_id))
            .bind(&fix_deal)
            .execute(&mut *tx)
            .await?;
            tracing::warn!(account = %account_id, amount = fix, "negative balance protection: balance reset to 0");
            new_balance = 0.0;
        }
        let after = compute_aggregates(new_balance, acct.credit, &views);
        sqlx::query(
            r#"UPDATE accounts SET balance=$1, equity=$2, margin=$3, "freeMargin"=$4, "marginLevel"=$5, "floatingPL"=$6 WHERE id=$7"#,
        )
        .bind(new_balance)
        .bind(after.equity)
        .bind(after.margin)
        .bind(after.free_margin)
        .bind(after.margin_level)
        .bind(after.floating_pl)
        .bind(&acct.id)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        self.claims.mark_closed(&position_id);
        if partial {
            let remaining = open_vol - vol;
            let new_margin = required_margin(remaining, &spec, open_price, f64::from(leverage), conv);
            self.book.map(&position_id, |r| {
                r.volume = remaining;
                r.margin_used = new_margin;
                r.covered_volume = (covered_before - cover_to_close).max(0.0);
                r.swap = charges.2;
                r.commission = charges.3;
            });
        } else {
            self.book.remove(&position_id);
            self.trailing.remove(&position_id);
        }
        let acct_currency = acct.currency.clone();
        let snap = Snapshot {
            account_id: account_id.clone(),
            login,
            currency: acct.currency,
            leverage: acct.leverage,
            balance: new_balance,
            credit: acct.credit,
            equity: after.equity,
            margin: after.margin,
            free_margin: after.free_margin,
            margin_level: after.margin_level,
            floating_pl: after.floating_pl,
            reserved_withdraw: acct.reserved_withdraw,
            ts: now_ms(),
        };
        let client_symbol = self.client_symbol_for(group_id.as_deref(), &dummy_sym.id, &symbol).await;
        // A partial close leaves the position open: clients get it as OPEN with the size that is left
        // (and that size's floating P/L at the close price), never as CLOSED. The CRM still gets
        // `position.closed` with the realized profit and the lots closed, exactly as for a full close.
        let position_extra = partial.then(|| {
            let remaining = open_vol - vol;
            let floating = crate::calc::position_profit(&side, remaining, open_price, close_price, &spec, conv)
                + charges.2
                + charges.3;
            json!({
                "partial": true, "symbol": symbol, "side": side, "volume": remaining,
                "closedVolume": vol, "openPrice": open_price, "currentPrice": close_price, "profit": floating,
            })
        });
        self.publish_after_fill_with(
            &tenant_id,
            &account_id,
            &position_id,
            if partial { "partial" } else { "closed" },
            &snap,
            Some(realized),
            position_extra,
            Some(json!({
                "dealId": deal_id, "symbol": symbol, "clientSymbol": client_symbol, "volume": vol, "partial": partial,
                "side": side,
                "openedAt": row.try_get::<Option<String>, _>("openedIso").ok().flatten(),
                "closedAt": chrono::Utc::now().format("%Y-%m-%dT%H:%M:%S%.3fZ").to_string(),
                "groupId": group_id,
                "groupName": row.try_get::<Option<String>, _>("groupName").ok().flatten(),
                "spreadPoints": row.try_get::<Option<f64>, _>("openSpreadPoints").ok().flatten(),
                "spreadCost": cost_spread,
                "commission": cost_commission,
                "currency": acct_currency,
            })),
        )
        .await;
        Ok(ExecResult {
            accepted: true,
            order_id: None,
            position_id: Some(position_id),
            status: "FILLED".into(),
            fill_price: Some(close_price),
            filled_volume: Some(vol),
            reason: None,
            account: Some(snap.json()),
        })
    }

    /// The symbol of an open position, for the client-action guard. A position that does not
    /// exist is left for the close itself to report.
    pub(crate) async fn assert_client_action_for_position(&self, tenant_id: &str, position_id: &str) -> BtResult<()> {
        let row = sqlx::query(
            r#"SELECT s.symbol FROM positions p JOIN symbols s ON s.id=p."symbolId"
               WHERE p.id=$1 AND p."tenantId"=$2 AND p.status='OPEN'"#,
        )
        .bind(position_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?;
        match row {
            Some(r) => self.assert_client_action(tenant_id, &r.try_get::<String, _>("symbol").unwrap_or_default()).await,
            None => Ok(()),
        }
    }

    /// Close All for a client. Positions whose symbol is blocked (market closed / no live price)
    /// or that fail to close are SKIPPED and reported with their reason; the rest are closed. When
    /// nothing at all can be closed the whole request is refused, so a rejected action is never
    /// reported as a success.
    pub async fn close_all(&self, tenant_id: &str, account_id: &str, scope: CloseScope) -> BtResult<CloseAllResult> {
        let mut rows = sqlx::query(
            r#"SELECT p.id, s.symbol FROM positions p JOIN symbols s ON s.id=p."symbolId"
               WHERE p."tenantId"=$1 AND p."accountId"=$2 AND p.status='OPEN'"#,
        )
        .bind(tenant_id)
        .bind(account_id)
        .fetch_all(&self.pool)
        .await?;
        // Profitable / losing: keep only the positions whose live floating P/L (the same figure equity and stop-out use) is
        // in the requested category, decided now, exactly as the market / price check below is.
        if scope != CloseScope::All && !rows.is_empty() {
            let Some(acct) = self.load_account(tenant_id, account_id).await? else {
                return Ok(CloseAllResult { closed: 0, skipped: Vec::new(), scope });
            };
            let pl: std::collections::HashMap<String, f64> = self
                .open_views(tenant_id, account_id, &acct.currency)
                .await?
                .iter()
                .map(|v| (v.id.clone(), crate::calc::position_floating(v)))
                .collect();
            rows.retain(|r| {
                let id: String = r.try_get("id").unwrap_or_default();
                pl.get(&id).map(|f| scope.includes(*f)).unwrap_or(false)
            });
        }
        let mut allowed: Vec<(String, String)> = Vec::new();
        let mut skipped: Vec<(String, BtError)> = Vec::new();
        for r in rows {
            let id: String = r.try_get("id").unwrap_or_default();
            let symbol: String = r.try_get("symbol").unwrap_or_default();
            match self.assert_client_action(tenant_id, &symbol).await {
                Ok(()) => allowed.push((id, symbol)),
                Err(e) => skipped.push((symbol, e)),
            }
        }
        if allowed.is_empty() {
            return match skipped.first() {
                Some((_, first)) => Err(BtError::new(
                    first.code,
                    format!("{} — {} position(s) not closed", first.message, skipped.len()),
                )),
                None => Ok(CloseAllResult { closed: 0, skipped, scope }),
            };
        }
        let aid = account_id.to_string();
        // One delay for the whole action (not per position), waited outside the lock.
        let t0 = Instant::now();
        let waited = self.pre_wait(tenant_id, account_id, "closeAll").await?;
        tracing::info!(target: "exec_audit", "[EXEC] kind=closeAll account={} waited={} wait_ms={}", account_id, waited, t0.elapsed().as_millis());
        let tenant = tenant_id.to_string();
        let (closed, failed) = self
            .with_account(&aid, || self.close_all_exclusive(tenant.clone(), aid.clone(), allowed.clone()))
            .await?;
        skipped.extend(failed);
        Ok(CloseAllResult { closed, skipped, scope })
    }

    /// Closes the given positions; the ones that fail are returned with their error, never hidden.
    async fn close_all_exclusive(
        &self,
        tenant_id: String,
        _account_id: String,
        positions: Vec<(String, String)>,
    ) -> BtResult<(i64, Vec<(String, BtError)>)> {
        let mut closed = 0i64;
        let mut failed: Vec<(String, BtError)> = Vec::new();
        for (id, symbol) in positions {
            match self
                .close_exclusive(tenant_id.clone(), id, None, None, None, None, true, None, true, false, true)
                .await
            {
                Ok(_) => closed += 1,
                Err(e) => failed.push((symbol, e)),
            }
        }
        Ok((closed, failed))
    }

    pub async fn modify_position(&self, tenant_id: &str, position_id: &str, sl: Option<Option<f64>>, tp: Option<Option<f64>>) -> BtResult<serde_json::Value> {
        let row = sqlx::query(
            r#"SELECT p.id, p.side::text AS side, p."slPrice"::float8 AS "slPrice", p."tpPrice"::float8 AS "tpPrice",
                      p."accountId", a."groupId", s.symbol, s.digits, s.id AS sid, s.class::text AS class,
                      s."quoteCurrency", s."baseCurrency", s."pipSize"::float8 AS "pipSize",
                      s."contractSize"::float8 AS "contractSize", s."marginRate"::float8 AS "marginRate",
                      s."spreadMarkup", s."newsMode", s."newsSpreadPoints", s."slippagePoints"
               FROM positions p JOIN accounts a ON a.id=p."accountId" JOIN symbols s ON s.id=p."symbolId"
               WHERE p.id=$1 AND p."tenantId"=$2 AND p.status='OPEN'"#,
        )
        .bind(position_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;
        let is_buy: bool = row.try_get::<String, _>("side").unwrap_or_default().eq_ignore_ascii_case("BUY");
        let symbol: String = row.try_get("symbol").unwrap_or_default();
        // Adding, changing or removing SL / TP is a client action: it needs an open market and a
        // live price (also stops an SL / TP being saved unvalidated when no price is available).
        self.assert_client_action(tenant_id, &symbol).await?;
        let digits: i32 = row.try_get("digits").unwrap_or(5);
        let dummy = SymbolRow {
            id: row.try_get("sid").unwrap_or_default(),
            tenant_id: tenant_id.into(),
            symbol: symbol.clone(),
            class: row.try_get("class").unwrap_or_else(|_| "FOREX".into()),
            enabled: true,
            digits,
            pip_size: row.try_get("pipSize").unwrap_or(0.0001),
            contract_size: row.try_get("contractSize").unwrap_or(100_000.0),
            min_lot: 0.01,
            max_lot: 100.0,
            lot_step: 0.01,
            margin_rate: row.try_get("marginRate").unwrap_or(1.0),
            margin_percent: None,
            quote_currency: row.try_get("quoteCurrency").unwrap_or_else(|_| "USD".into()),
            base_currency: row.try_get("baseCurrency").unwrap_or_else(|_| "USD".into()),
            slippage_points: row.try_get("slippagePoints").unwrap_or(0),
            spread_markup: row.try_get("spreadMarkup").unwrap_or(0),
            stops_level: 0,
            news_mode: row.try_get("newsMode").unwrap_or(false),
            news_spread_points: row.try_get("newsSpreadPoints").unwrap_or(0),
            news_halt_opens: false,
            force_book: None,
            group_id: None,
            trading_sessions: None,
        };
        let gid: Option<String> = row.try_get("groupId").ok();
        let _pricing = self.group_pricing(gid.as_deref(), &dummy, tenant_id).await?;
        // Validate against Redis/client tick (same as chart) — no second markup.
        let bid = self.prices.sell_price(tenant_id, &symbol);
        let ask = self.prices.buy_price(tenant_id, &symbol);
        let mut next_sl: Option<f64> = row.try_get("slPrice").ok();
        let mut next_tp: Option<f64> = row.try_get("tpPrice").ok();
        if let Some(v) = sl {
            next_sl = v;
        }
        if let Some(v) = tp {
            next_tp = v;
        }
        if let (Some(bid), Some(ask)) = (bid, ask) {
            if let Err(msg) = crate::trigger::validate_sl_tp(if is_buy { "BUY" } else { "SELL" }, bid, ask, next_sl, next_tp)
            {
                return Err(BtError::new(INVALID_PRICE, msg));
            }
        }
        sqlx::query(r#"UPDATE positions SET "slPrice"=$1, "tpPrice"=$2 WHERE id=$3"#)
            .bind(next_sl)
            .bind(next_tp)
            .bind(position_id)
            .execute(&self.pool)
            .await?;
        self.book.map(position_id, |r| {
            r.sl_price = next_sl;
            r.tp_price = next_tp;
        });
        Ok(json!({"slPrice": next_sl, "tpPrice": next_tp}))
    }

    pub(crate) fn quoted_bid_ask(&self, tenant_id: &str, symbol: &str, sym: &SymbolRow, pricing: &crate::calc::GroupPricing) -> Option<(f64, f64)> {
        let bid = self.prices.sell_price(tenant_id, symbol)?;
        let ask = self.prices.buy_price(tenant_id, symbol)?;
        let news = if sym.news_mode { f64::from(sym.news_spread_points) } else { 0.0 };
        let mapping_owns = matches!(
            pricing.pricing_method.as_deref(),
            Some("SPREAD_ONLY" | "SPREAD_AND_COMMISSION" | "COMMISSION_ONLY")
        );
        let symbol_book = if mapping_owns { 0.0 } else { f64::from(sym.spread_markup) };
        let total = symbol_book + crate::calc::group_markup_for_quote(pricing, bid, ask, sym.digits) + news;
        Some((
            apply_markup("SELL", bid, total, sym.digits),
            apply_markup("BUY", ask, total, sym.digits),
        ))
    }

    pub async fn cancel_order(&self, tenant_id: &str, order_id: &str) -> BtResult<()> {
        // Cancelling is a client action: it needs an open market and a live price. An order that
        // does not exist is left for the cancel itself to report.
        if let Some(r) = sqlx::query(
            r#"SELECT s.symbol FROM orders o JOIN symbols s ON s.id=o."symbolId" WHERE o.id=$1 AND o."tenantId"=$2"#,
        )
        .bind(order_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?
        {
            let name: String = r.try_get("symbol").unwrap_or_default();
            self.assert_client_action(tenant_id, &name).await?;
        }
        let n = sqlx::query(
            r#"UPDATE orders SET status='CANCELLED'::"OrderStatus"
               WHERE id=$1 AND "tenantId"=$2
                 AND (status='PENDING' OR (status='PARTIAL' AND "positionId" IS NULL))"#,
        )
        .bind(order_id)
        .bind(tenant_id)
        .execute(&self.pool)
        .await?
        .rows_affected();
        if n == 0 {
            return Err(BtError::new(ORDER_NOT_FOUND, "order not found"));
        }
        self.pendings.remove(order_id);
        self.emit_order(tenant_id, order_id).await;
        Ok(())
    }

    pub async fn modify_order(
        &self,
        tenant_id: &str,
        order_id: &str,
        price: Option<Option<f64>>,
        stop_price: Option<Option<f64>>,
        sl: Option<Option<f64>>,
        tp: Option<Option<f64>>,
        volume: Option<f64>,
    ) -> BtResult<()> {
        let row = sqlx::query(
            r#"SELECT o.id, o."accountId" AS "accountId", o.volume::float8 AS volume, o.side::text AS side, o.type::text AS type,
                      o.price::float8 AS price, o."stopPrice"::float8 AS "stopPrice",
                      o."slPrice"::float8 AS "slPrice", o."tpPrice"::float8 AS "tpPrice",
                      s.symbol, s.digits, s."stopsLevel", s.id AS sid, s.class::text AS class
               FROM orders o JOIN symbols s ON s.id=o."symbolId"
               WHERE o.id=$1 AND o."tenantId"=$2 AND o.status='PENDING'"#,
        )
        .bind(order_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| BtError::new(ORDER_NOT_FOUND, "order not found"))?;
        // Editing a pending order is a client action: it needs an open market and a live price.
        let order_symbol: String = row.try_get("symbol").unwrap_or_default();
        self.assert_client_action(tenant_id, &order_symbol).await?;
        let cur_price: Option<f64> = row.try_get("price").ok();
        let cur_stop: Option<f64> = row.try_get("stopPrice").ok();
        let next_price = match price {
            Some(v) => v,
            None => cur_price,
        };
        let next_stop = match stop_price {
            Some(v) => v,
            None => cur_stop,
        };
        let trigger = next_stop.or(next_price).ok_or_else(|| BtError::new(INVALID_PRICE, "pending order needs price"))?;
        let dummy = SymbolRow {
            id: row.try_get("sid").unwrap_or_default(),
            tenant_id: tenant_id.into(),
            symbol: row.try_get("symbol").unwrap_or_default(),
            class: row.try_get("class").unwrap_or_else(|_| "FOREX".into()),
            enabled: true,
            digits: row.try_get("digits").unwrap_or(5),
            pip_size: 0.0001,
            contract_size: 100_000.0,
            min_lot: 0.01,
            max_lot: 100.0,
            lot_step: 0.01,
            margin_rate: 1.0,
            margin_percent: None,
            quote_currency: "USD".into(),
            base_currency: "USD".into(),
            slippage_points: 0,
            spread_markup: 0,
            stops_level: row.try_get("stopsLevel").unwrap_or(0),
            news_mode: false,
            news_spread_points: 0,
            news_halt_opens: false,
            force_book: None,
            group_id: None,
            trading_sessions: None,
        };
        let side: String = row.try_get("side").unwrap_or_default();
        let ot: String = row.try_get("type").unwrap_or_default();
        self.assert_pending_trigger(tenant_id, &dummy.symbol, &ot, &side, trigger, &dummy)?;

        // SL / TP: absent = keep, null = CLEAR, number = set. (The old COALESCE turned
        // "clear" into "keep the previous value".)
        let mut next_sl: Option<f64> = row.try_get("slPrice").ok();
        let mut next_tp: Option<f64> = row.try_get("tpPrice").ok();
        if let Some(v) = sl {
            next_sl = v;
        }
        if let Some(v) = tp {
            next_tp = v;
        }
        let protective_ref = crate::trigger::pending_reference_price(&ot, &side, next_stop, next_price)
            .map_err(|m| BtError::new(INVALID_PRICE, m))?
            .unwrap_or(trigger);
        Self::assert_pending_protective(&ot, &side, protective_ref, next_sl, next_tp)?;

        // Volume: same min / max / lot-step rules as placing an order.
        let cur_volume: f64 = row.try_get("volume").unwrap_or(0.0);
        let mut next_volume = cur_volume;
        if let Some(v) = volume {
            let account_id: String = row.try_get("accountId").unwrap_or_default();
            let spec = self
                .load_symbol(tenant_id, &dummy.symbol)
                .await?
                .ok_or_else(|| BtError::new(ORDER_NOT_FOUND, "symbol not found"))?;
            let Some(snapped) = snap_volume(v, spec.min_lot, spec.max_lot, spec.lot_step).filter(|x| *x > 0.0) else {
                return Err(BtError::new(
                    INVALID_VOLUME,
                    format!("invalid volume {} (min {}, max {}, step {})", v, spec.min_lot, spec.max_lot, spec.lot_step),
                ));
            };
            if (snapped - cur_volume).abs() > 1e-12 {
                self.enforce_risk(tenant_id, &account_id, snapped).await?;
            }
            next_volume = snapped;
        }

        sqlx::query(
            r#"UPDATE orders SET price=$1, "stopPrice"=$2, "requestedPrice"=$3, "slPrice"=$4, "tpPrice"=$5, volume=$6 WHERE id=$7"#,
        )
        .bind(next_price)
        .bind(next_stop)
        .bind(trigger)
        .bind(next_sl)
        .bind(next_tp)
        .bind(next_volume)
        .bind(order_id)
        .execute(&self.pool)
        .await?;
        self.pendings.map(order_id, |r| {
            r.price = next_price;
            r.stop_price = next_stop;
            r.sl_price = next_sl;
            r.tp_price = next_tp;
            r.volume = next_volume;
        });
        self.emit_order(tenant_id, order_id).await;
        Ok(())
    }

    pub async fn set_open_price(&self, tenant_id: &str, position_id: &str, new_open: f64) -> BtResult<()> {
        if !(new_open > 0.0) {
            return Err(BtError::new(INVALID_PRICE, "open price must be positive"));
        }
        sqlx::query(r#"UPDATE positions SET "openPrice"=$1 WHERE id=$2 AND "tenantId"=$3 AND status='OPEN'"#)
            .bind(new_open)
            .bind(position_id)
            .bind(tenant_id)
            .execute(&self.pool)
            .await?;
        self.book.map(position_id, |r| r.open_price = new_open);
        Ok(())
    }

    pub async fn cover_more(&self, tenant_id: &str, position_id: &str, lots: f64) -> BtResult<serde_json::Value> {
        let row = sqlx::query(
            r#"SELECT volume::float8 AS volume, "coveredVolume"::float8 AS covered FROM positions
               WHERE id=$1 AND "tenantId"=$2 AND status='OPEN'"#,
        )
        .bind(position_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;
        let volume: f64 = row.try_get("volume").unwrap_or(0.0);
        let covered: f64 = row.try_get("covered").unwrap_or(0.0);
        let warehoused = (volume - covered).max(0.0);
        let n = lots.max(0.0).min(warehoused);
        if n <= 0.0 {
            return Ok(json!({"covered": covered, "warehoused": warehoused}));
        }
        sqlx::query(r#"UPDATE positions SET "coveredVolume"=$1 WHERE id=$2"#)
            .bind(covered + n)
            .bind(position_id)
            .execute(&self.pool)
            .await?;
        self.book.map(position_id, |r| r.covered_volume = covered + n);
        Ok(json!({"covered": covered + n, "warehoused": warehoused - n}))
    }
}

fn round_lots_local(v: f64, step: f64) -> f64 {
    crate::calc::round_lots(v, step)
}

#[cfg(test)]
mod pending_protective_tests {
    use super::*;

    fn ok(t: &str, s: &str, entry: f64, sl: Option<f64>, tp: Option<f64>) -> bool {
        Engine::assert_pending_protective(t, s, entry, sl, tp).is_ok()
    }

    #[test]
    fn buy_orders_need_sl_below_and_tp_above_entry() {
        for t in ["BUY_LIMIT", "BUY_STOP"] {
            assert!(ok(t, "BUY", 100.0, Some(90.0), Some(110.0)));
            assert!(ok(t, "BUY", 100.0, None, None));
            assert!(!ok(t, "BUY", 100.0, Some(101.0), None));
            assert!(!ok(t, "BUY", 100.0, Some(100.0), None));
            assert!(!ok(t, "BUY", 100.0, None, Some(99.0)));
        }
    }

    #[test]
    fn sell_orders_need_sl_above_and_tp_below_entry() {
        for t in ["SELL_LIMIT", "SELL_STOP"] {
            assert!(ok(t, "SELL", 100.0, Some(110.0), Some(90.0)));
            assert!(!ok(t, "SELL", 100.0, Some(99.0), None));
            assert!(!ok(t, "SELL", 100.0, None, Some(101.0)));
        }
    }

    #[test]
    fn generic_limit_and_stop_use_the_side() {
        assert!(ok("LIMIT", "BUY", 100.0, Some(95.0), Some(105.0)));
        assert!(!ok("STOP", "SELL", 100.0, Some(95.0), None));
    }

    #[test]
    fn non_positive_levels_are_rejected() {
        assert!(!ok("BUY_LIMIT", "BUY", 100.0, Some(0.0), None));
        assert!(!ok("BUY_LIMIT", "BUY", 100.0, None, Some(-1.0)));
    }
}

#[cfg(test)]
mod close_scope_tests {
    use super::*;

    #[test]
    fn parse_accepts_the_three_scopes_and_refuses_anything_else() {
        assert_eq!(CloseScope::parse(None).unwrap(), CloseScope::All);
        assert_eq!(CloseScope::parse(Some("")).unwrap(), CloseScope::All);
        assert_eq!(CloseScope::parse(Some("ALL")).unwrap(), CloseScope::All);
        assert_eq!(CloseScope::parse(Some(" Profitable ")).unwrap(), CloseScope::Profitable);
        assert_eq!(CloseScope::parse(Some("losing")).unwrap(), CloseScope::Losing);
        assert!(CloseScope::parse(Some("everything")).is_err());
    }

    #[test]
    fn profitable_and_losing_split_on_the_cents_shown_and_zero_is_neither() {
        for pl in [12.5, 0.01, 0.006] {
            assert!(CloseScope::All.includes(pl));
            assert!(CloseScope::Profitable.includes(pl), "{pl}");
            assert!(!CloseScope::Losing.includes(pl), "{pl}");
        }
        for pl in [-12.5, -0.01, -0.006] {
            assert!(CloseScope::All.includes(pl));
            assert!(!CloseScope::Profitable.includes(pl), "{pl}");
            assert!(CloseScope::Losing.includes(pl), "{pl}");
        }
        // Exactly zero, and anything that rounds to 0.00, is neither profitable nor losing (Close All still covers it).
        for pl in [0.0, -0.0, 0.004, -0.004] {
            assert!(CloseScope::All.includes(pl));
            assert!(!CloseScope::Profitable.includes(pl), "{pl}");
            assert!(!CloseScope::Losing.includes(pl), "{pl}");
        }
    }

    #[test]
    fn nothing_matching_says_so_and_close_all_keeps_its_message() {
        let none = |scope| CloseAllResult { closed: 0, skipped: Vec::new(), scope };
        assert_eq!(none(CloseScope::Profitable).message(), "No profitable positions to close.");
        assert_eq!(none(CloseScope::Losing).message(), "No losing positions to close.");
        assert_eq!(none(CloseScope::All).message(), "0 positions closed.");
        let some = CloseAllResult { closed: 2, skipped: Vec::new(), scope: CloseScope::Losing };
        assert_eq!(some.message(), "2 positions closed.");
        assert_eq!(some.json()["scope"], "losing");
        assert_eq!(CloseAllResult { closed: 1, skipped: Vec::new(), scope: CloseScope::All }.json()["scope"], "all");
    }
}
