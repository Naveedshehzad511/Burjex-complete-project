use crate::engine::{Engine, PlaceReq};
use crate::error::{BtError, UNAUTHORIZED};
use axum::extract::{Path, State};
use axum::http::HeaderMap;
use axum::routing::{delete, get, patch, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;

#[derive(Clone)]
pub struct AppState {
    pub engine: Arc<Engine>,
    pub token: Option<String>,
}

fn auth(headers: &HeaderMap, token: &Option<String>) -> Result<(), BtError> {
    let Some(expected) = token.as_ref().filter(|s| !s.is_empty()) else {
        return Ok(());
    };
    let got = headers
        .get("x-engine-token")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    if got != expected {
        return Err(BtError::new(UNAUTHORIZED, "bad engine token"));
    }
    Ok(())
}

#[derive(Deserialize)]
pub struct PlaceBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "accountId")]
    account_id: String,
    symbol: String,
    side: String,
    #[serde(rename = "type")]
    order_type: String,
    volume: f64,
    price: Option<f64>,
    stop_price: Option<f64>,
    #[serde(rename = "stopPrice")]
    stop_price2: Option<f64>,
    sl_price: Option<f64>,
    #[serde(rename = "slPrice")]
    sl_price2: Option<f64>,
    tp_price: Option<f64>,
    #[serde(rename = "tpPrice")]
    tp_price2: Option<f64>,
    #[serde(rename = "timeInForce")]
    time_in_force: Option<String>,
    #[serde(rename = "expiresAt")]
    expires_at: Option<String>,
    comment: Option<String>,
    #[serde(rename = "oneClick")]
    one_click: Option<bool>,
    #[serde(rename = "clientOrderId")]
    client_order_id: Option<String>,
    source: Option<String>,
    /// Set by the gateway when the caller is staff (admin / dealer): exempt from the client guard.
    #[serde(rename = "byStaff", default)]
    by_staff: bool,
}

async fn place(State(st): State<AppState>, headers: HeaderMap, Json(b): Json<PlaceBody>) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let req = PlaceReq {
        account_id: b.account_id,
        symbol: b.symbol,
        side: b.side,
        order_type: b.order_type,
        volume: b.volume,
        price: b.price,
        stop_price: b.stop_price.or(b.stop_price2),
        sl_price: b.sl_price.or(b.sl_price2),
        tp_price: b.tp_price.or(b.tp_price2),
        time_in_force: b.time_in_force,
        expires_at: b.expires_at,
        comment: b.comment,
        one_click: b.one_click,
        client_order_id: b.client_order_id,
        source: b.source,
    };
    Ok(Json(crate::guard::run_as(b.by_staff, st.engine.place_order(&b.tenant_id, req)).await?.json()))
}

#[derive(Deserialize)]
struct AbandonBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "accountId")]
    account_id: String,
    #[serde(rename = "clientOrderId")]
    client_order_id: String,
    symbol: String,
    side: String,
    #[serde(rename = "type", default)]
    order_type: String,
    #[serde(default)]
    volume: f64,
}

/// The app stopped waiting for an order: return it if it exists, else make sure it never executes.
async fn abandon(State(st): State<AppState>, headers: HeaderMap, Json(b): Json<AbandonBody>) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let out = st
        .engine
        .abandon_order(&b.tenant_id, &b.account_id, &b.client_order_id, &b.symbol, &b.side, &b.order_type, b.volume)
        .await?;
    Ok(Json(match out {
        crate::engine_abandon::Abandon::Existing(r) => json!({ "found": true, "order": r.json() }),
        crate::engine_abandon::Abandon::Cancelled => json!({ "found": false, "cancelled": true }),
    }))
}

#[derive(Deserialize)]
struct TenantBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "byStaff", default)]
    by_staff: bool,
}

#[derive(Deserialize)]
struct CloseBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    volume: Option<f64>,
    #[serde(rename = "closePriceOverride")]
    close_price_override: Option<f64>,
    #[serde(rename = "requireAccountId")]
    require_account_id: Option<String>,
    #[serde(rename = "accountIdForQueue")]
    account_id_for_queue: Option<String>,
    #[serde(rename = "byStaff", default)]
    by_staff: bool,
}

async fn close(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<CloseBody>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    Ok(Json(
        crate::guard::run_as(
            b.by_staff,
            st.engine.close_position(
                &b.tenant_id,
                &id,
                b.volume,
                b.close_price_override,
                None,
                None,
                false,
                b.require_account_id.as_deref(),
                false,
                false,
                b.account_id_for_queue,
            ),
        )
        .await?
        .json(),
    ))
}

#[derive(Deserialize)]
struct CloseAllBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "accountId")]
    account_id: String,
    #[serde(rename = "byStaff", default)]
    by_staff: bool,
}

async fn close_all(State(st): State<AppState>, headers: HeaderMap, Json(b): Json<CloseAllBody>) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let res = crate::guard::run_as(
        b.by_staff,
        st.engine.close_all(&b.tenant_id, &b.account_id, crate::engine_trade::CloseScope::All),
    )
    .await?;
    Ok(Json(res.json()))
}

#[derive(Deserialize)]
struct CloseScopedBody {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "accountId")]
    account_id: String,
    #[serde(rename = "byStaff", default)]
    by_staff: bool,
    /// "profitable" or "losing" (required: Close All has its own route and never narrows).
    scope: String,
}

/// MT5's "Close all profitable / losing positions": the very same close-all as `/v1/close-all` (same group `closeAll`
/// delay, same market / live-price checks, same closing code), only over the positions in the requested category.
/// It is a separate route on purpose: an engine without it answers 404, so a newer gateway can never have a scope
/// silently ignored (which would close every position).
async fn close_scoped(State(st): State<AppState>, headers: HeaderMap, Json(b): Json<CloseScopedBody>) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let scope = crate::engine_trade::CloseScope::parse(Some(b.scope.as_str()))?;
    if scope == crate::engine_trade::CloseScope::All {
        return Err(BtError::new(crate::error::VALIDATION, "scope must be 'profitable' or 'losing'"));
    }
    let res = crate::guard::run_as(b.by_staff, st.engine.close_all(&b.tenant_id, &b.account_id, scope)).await?;
    Ok(Json(res.json()))
}

async fn modify_pos(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<Value>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let tenant = b.get("tenantId").and_then(|v| v.as_str()).unwrap_or("");
    let sl = if b.get("slPrice").is_some() {
        Some(b.get("slPrice").and_then(|v| v.as_f64()))
    } else {
        None
    };
    let tp = if b.get("tpPrice").is_some() {
        Some(b.get("tpPrice").and_then(|v| v.as_f64()))
    } else {
        None
    };
    let staff = b.get("byStaff").and_then(|v| v.as_bool()).unwrap_or(false);
    Ok(Json(crate::guard::run_as(staff, st.engine.modify_position(tenant, &id, sl, tp)).await?))
}

/// Trailing stop / break-even of an open position, in points; 0 or null switches one off. A separate route
/// on purpose: an engine without it answers 404, so a newer gateway can never have it silently ignored.
async fn trailing_pos(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<Value>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let tenant = b.get("tenantId").and_then(|v| v.as_str()).unwrap_or("");
    let points = |k: &str| -> Result<Option<i64>, BtError> {
        match b.get(k) {
            None | Some(Value::Null) => Ok(None),
            Some(v) => v
                .as_i64()
                .or_else(|| v.as_f64().filter(|f| f.fract() == 0.0).map(|f| f as i64))
                .map(Some)
                .ok_or_else(|| BtError::new(crate::error::VALIDATION, format!("{k} must be a whole number of points"))),
        }
    };
    let tr = points("trailingPoints")?;
    let be = points("breakEvenPoints")?;
    let staff = b.get("byStaff").and_then(|v| v.as_bool()).unwrap_or(false);
    Ok(Json(crate::guard::run_as(staff, st.engine.set_trailing(tenant, &id, tr, be)).await?))
}

async fn cancel(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<TenantBody>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    crate::guard::run_as(b.by_staff, st.engine.cancel_order(&b.tenant_id, &id)).await?;
    Ok(Json(json!({"ok": true})))
}

async fn modify_order(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<Value>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let tenant = b.get("tenantId").and_then(|v| v.as_str()).unwrap_or("");
    let price = opt_num(&b, "price");
    let stop = opt_num(&b, "stopPrice");
    let sl = opt_num(&b, "slPrice");
    let tp = opt_num(&b, "tpPrice");
    let volume = b.get("volume").and_then(|v| v.as_f64());
    let staff = b.get("byStaff").and_then(|v| v.as_bool()).unwrap_or(false);
    crate::guard::run_as(staff, st.engine.modify_order(tenant, &id, price, stop, sl, tp, volume)).await?;
    Ok(Json(json!({"ok": true})))
}

fn opt_num(b: &Value, key: &str) -> Option<Option<f64>> {
    if !b.get(key).is_some() {
        return None;
    }
    Some(b.get(key).and_then(|v| if v.is_null() { None } else { v.as_f64() }))
}

#[derive(Deserialize)]
struct OpenPx {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    #[serde(rename = "openPrice")]
    open_price: f64,
}

async fn set_open(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<OpenPx>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    st.engine.set_open_price(&b.tenant_id, &id, b.open_price).await?;
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
struct CoverMore {
    #[serde(rename = "tenantId")]
    tenant_id: String,
    lots: f64,
}

async fn cover_more(
    State(st): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(b): Json<CoverMore>,
) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    Ok(Json(st.engine.cover_more(&b.tenant_id, &id, b.lots).await?))
}

async fn health() -> Json<Value> {
    Json(json!({"ok": true, "role": "matching"}))
}

async fn invalidate(State(st): State<AppState>, headers: HeaderMap, Json(b): Json<Value>) -> Result<Json<Value>, BtError> {
    auth(&headers, &st.token)?;
    let id = b.get("id").and_then(|v| v.as_str());
    st.engine.invalidate_group(id);
    Ok(Json(json!({"ok": true})))
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/v1/place", post(place))
        .route("/v1/abandon", post(abandon))
        .route("/v1/positions/{id}/close", post(close))
        .route("/v1/close-all", post(close_all))
        .route("/v1/close-scoped", post(close_scoped))
        .route("/v1/positions/{id}", patch(modify_pos))
        .route("/v1/positions/{id}/trailing", patch(trailing_pos))
        .route("/v1/positions/{id}/open-price", patch(set_open))
        .route("/v1/positions/{id}/cover-more", post(cover_more))
        .route("/v1/orders/{id}", delete(cancel).patch(modify_order))
        .route("/v1/cfg/invalidate", post(invalidate))
        .with_state(state)
}
