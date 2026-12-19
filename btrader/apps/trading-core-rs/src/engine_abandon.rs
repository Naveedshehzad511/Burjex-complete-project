//! "The app stopped waiting for this order": settle it once and for all.
//!
//! The app gives an order a fixed time (10 s) to be answered. When that passes with no answer it
//! must tell the client the truth, and the truth must not change afterwards:
//!
//! * the order is already in the book (filled / working) → that result is returned, so the app
//!   shows it as placed, never as failed;
//! * it is not → a REJECTED row with the same `clientOrderId` is written, so the original request,
//!   if it is still on its way, finds it at its idempotency check and is NOT executed. The app then
//!   says "not placed", and that stays true.
//!
//! Both happen under the account's mutation lock, the same lock the order's own final
//! idempotency re-check and commit run under (`place_market` / `place_order_exclusive`), so the
//! two can never both win. That relies on one engine owning the account (one matching instance,
//! or tenant shards), which is how it is deployed.

use crate::engine::{Engine, ExecResult};
use crate::error::{BtError, BtResult, VALIDATION};
use uuid::Uuid;

/// Reason stored on the order a timed-out request was settled as.
pub const ABANDON_REASON: &str = "Not placed: no answer reached the app in time, so the order was cancelled";

/// The database's `OrderType` enum, exactly.
const ORDER_TYPES: [&str; 8] = ["MARKET", "LIMIT", "STOP", "STOP_LIMIT", "BUY_STOP", "SELL_STOP", "BUY_LIMIT", "SELL_LIMIT"];

/// What [`Engine::abandon_order`] decided.
#[derive(Debug)]
pub enum Abandon {
    /// The order exists (placed, or settled earlier): its own result.
    Existing(ExecResult),
    /// It did not exist; it is now recorded as rejected and can never be executed.
    Cancelled,
}

/// Validated side / type for the settled row.
pub(crate) fn abandon_fields(side: &str, order_type: &str) -> BtResult<(String, String)> {
    let side = side.trim().to_ascii_uppercase();
    if side != "BUY" && side != "SELL" {
        return Err(BtError::new(VALIDATION, "side must be BUY or SELL"));
    }
    let t = order_type.trim().to_ascii_uppercase();
    // The settled row only records what was asked; an unknown type is stored as MARKET.
    let t = if ORDER_TYPES.contains(&t.as_str()) { t } else { "MARKET".to_string() };
    Ok((side, t))
}

impl Engine {
    #[allow(clippy::too_many_arguments)]
    pub async fn abandon_order(
        &self,
        tenant_id: &str,
        account_id: &str,
        client_order_id: &str,
        symbol: &str,
        side: &str,
        order_type: &str,
        volume: f64,
    ) -> BtResult<Abandon> {
        let cid = client_order_id.trim();
        if cid.is_empty() {
            return Err(BtError::new(VALIDATION, "clientOrderId is required"));
        }
        let (side, order_type) = abandon_fields(side, order_type)?;
        let Some(account) = self.load_account(tenant_id, account_id).await? else {
            return Err(BtError::new(VALIDATION, "account not found"));
        };
        let aid = account.id.clone();
        self.with_account(&aid, || async {
            if let Some(found) = self.find_client_order(tenant_id, &aid, cid).await? {
                return Ok(Abandon::Existing(found));
            }
            let Some(sym) = self.load_symbol(tenant_id, symbol).await? else {
                return Err(BtError::new(VALIDATION, "symbol not found"));
            };
            sqlx::query(
                r#"INSERT INTO orders (
                     id, "tenantId", "accountId", "symbolId", side, type, status, volume,
                     "clientOrderId", "rejectReason", source, "updatedAt"
                   ) VALUES (
                     $1,$2,$3,$4,$5::"OrderSide",$6::"OrderType",'REJECTED'::"OrderStatus",$7,$8,$9,'mobile',NOW()
                   )"#,
            )
            .bind(Uuid::new_v4().to_string())
            .bind(tenant_id)
            .bind(&aid)
            .bind(&sym.id)
            .bind(&side)
            .bind(&order_type)
            .bind(if volume.is_finite() && volume > 0.0 { volume } else { 0.0 })
            .bind(cid)
            .bind(ABANDON_REASON)
            .execute(&self.pool)
            .await?;
            tracing::info!(target: "exec_audit", "[ABANDON] account={} cid={} symbol={} side={}", aid, cid, symbol, side);
            Ok(Abandon::Cancelled)
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fields_are_normalised() {
        assert_eq!(abandon_fields("buy", "market").unwrap(), ("BUY".into(), "MARKET".into()));
        assert_eq!(abandon_fields(" SELL ", "stop").unwrap(), ("SELL".into(), "STOP".into()));
        assert_eq!(abandon_fields("SELL", "weird").unwrap().1, "MARKET");
        assert!(abandon_fields("HOLD", "MARKET").is_err());
    }
}
