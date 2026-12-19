//! Engine side of trailing stop / break-even: settings per position, applied on every tick before
//! the SL check. See `trailing.rs` for the rule (the SL only ever moves in the client's favour).

use crate::books::BookRow;
use crate::engine::Engine;
use crate::error::{BtError, BtResult, POSITION_NOT_FOUND, VALIDATION};
use crate::trailing::{next_stop, validate_points, Trail, MIN_PROTECT_POINTS};
use serde_json::json;
use sqlx::Row;
use std::sync::Arc;

impl Engine {
    /// Loads the trailing / break-even settings of the open positions. Tolerant on purpose: on a database
    /// without the columns (manual-sql/2026_trailing_stops.sql not applied yet) it logs and leaves the
    /// feature off, and the rest of the engine runs exactly as before.
    pub async fn load_trailing(&self) -> usize {
        let rows = sqlx::query(
            r#"SELECT id, COALESCE("trailingPoints", 0) AS tr, COALESCE("breakEvenPoints", 0) AS be
               FROM positions
               WHERE status='OPEN' AND ("trailingPoints" IS NOT NULL OR "breakEvenPoints" IS NOT NULL)"#,
        )
        .fetch_all(&self.pool)
        .await;
        match rows {
            Ok(rows) => {
                for r in rows {
                    let id: String = r.try_get("id").unwrap_or_default();
                    let t = Trail {
                        trailing_points: r.try_get("tr").unwrap_or(0),
                        break_even_points: r.try_get("be").unwrap_or(0),
                    };
                    if !id.is_empty() && !t.is_off() {
                        self.trailing.insert(id, t);
                    }
                }
                self.trailing.len()
            }
            Err(e) => {
                tracing::warn!(error=%e, "trailing stops not loaded (columns missing?) - feature off");
                0
            }
        }
    }

    /// Sets (or clears, with 0 / null) a position's trailing stop and break-even, in points.
    pub async fn set_trailing(
        &self,
        tenant_id: &str,
        position_id: &str,
        trailing_points: Option<i64>,
        break_even_points: Option<i64>,
    ) -> BtResult<serde_json::Value> {
        let tr = validate_points("Trailing stop", trailing_points, MIN_PROTECT_POINTS)
            .map_err(|m| BtError::new(VALIDATION, m))?;
        let be = validate_points("Break-even", break_even_points, MIN_PROTECT_POINTS)
            .map_err(|m| BtError::new(VALIDATION, m))?;
        let row = sqlx::query(
            r#"SELECT s.symbol FROM positions p JOIN symbols s ON s.id=p."symbolId"
               WHERE p.id=$1 AND p."tenantId"=$2 AND p.status='OPEN'"#,
        )
        .bind(position_id)
        .bind(tenant_id)
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| BtError::new(POSITION_NOT_FOUND, "position not found"))?;
        let symbol: String = row.try_get("symbol").unwrap_or_default();
        // Like SL / TP: a client action, so it needs an open market and a live price.
        self.assert_client_action(tenant_id, &symbol).await?;
        let n = sqlx::query(
            r#"UPDATE positions SET "trailingPoints"=$1, "breakEvenPoints"=$2
               WHERE id=$3 AND "tenantId"=$4 AND status='OPEN'"#,
        )
        .bind(if tr > 0 { Some(tr) } else { None })
        .bind(if be > 0 { Some(be) } else { None })
        .bind(position_id)
        .bind(tenant_id)
        .execute(&self.pool)
        .await?
        .rows_affected();
        if n == 0 {
            return Err(BtError::new(POSITION_NOT_FOUND, "position not found"));
        }
        let t = Trail { trailing_points: tr, break_even_points: be };
        if t.is_off() {
            self.trailing.remove(position_id);
        } else {
            self.trailing.insert(position_id.to_string(), t);
        }
        Ok(json!({"trailingPoints": if tr > 0 { Some(tr) } else { None }, "breakEvenPoints": if be > 0 { Some(be) } else { None }}))
    }

    /// Moves the position's SL when its trailing stop / break-even says so. The in-memory SL (what the SL
    /// check reads) changes at once; the database follows in the background with a write that can only
    /// improve the stored SL, so a late write can never move it back.
    pub(crate) fn apply_trailing(self: &Arc<Self>, p: &BookRow, bid: f64, ask: f64, digits: i32) -> Option<f64> {
        let t = *self.trailing.get(&p.id)?;
        let next = next_stop(&p.side, bid, ask, p.open_price, p.sl_price, t, digits)?;
        self.book.map(&p.id, |r| r.sl_price = Some(next));
        let is_buy = p.side.eq_ignore_ascii_case("BUY");
        let pool = self.pool.clone();
        let id = p.id.clone();
        tokio::spawn(async move {
            let sql = if is_buy {
                r#"UPDATE positions SET "slPrice"=$1 WHERE id=$2 AND status='OPEN' AND ("slPrice" IS NULL OR "slPrice" < $1)"#
            } else {
                r#"UPDATE positions SET "slPrice"=$1 WHERE id=$2 AND status='OPEN' AND ("slPrice" IS NULL OR "slPrice" > $1)"#
            };
            if let Err(e) = sqlx::query(sql).bind(next).bind(&id).execute(&pool).await {
                tracing::warn!(position_id=%id, error=%e, "trailing SL not saved");
            }
        });
        tracing::info!(target: "sl_exec", "[TRAIL] position_id={} side={} sl={:?} -> {}", p.id, p.side, p.sl_price, next);
        Some(next)
    }
}
