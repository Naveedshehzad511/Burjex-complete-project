//! Server-side trailing stop and break-even for open positions.
//!
//! Both only ever move a position's SL in the client's favour (up for a BUY, down for a SELL), never
//! the other way, so they can only reduce the risk of a position, never add to it. They are judged on
//! the same tick the SL itself is checked on (BUY: Bid, SELL: Ask).
//!
//! * Break-even `be` points: once the position is `be` points in profit, the SL goes to the open price.
//! * Trailing `tr` points: once the position is `tr` points in profit, the SL follows the price at
//!   `tr` points behind it (MT5's trailing stop).

/// The smallest distance accepted for either setting, in points (MT5 refuses very tight trailing stops too).
pub const MIN_PROTECT_POINTS: i32 = 10;
/// The largest distance accepted for either setting, in points.
pub const MAX_PROTECT_POINTS: i32 = 1_000_000;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Trail {
    /// Trailing distance in points; 0 = off.
    pub trailing_points: i32,
    /// Profit in points that moves the SL to the open price; 0 = off.
    pub break_even_points: i32,
}

impl Trail {
    pub fn is_off(&self) -> bool {
        self.trailing_points <= 0 && self.break_even_points <= 0
    }
}

/// Checks one setting from a client: None/0 = off, else within the accepted range.
pub fn validate_points(name: &str, v: Option<i64>, min: i32) -> Result<i32, String> {
    match v {
        None | Some(0) => Ok(0),
        Some(p) if p < i64::from(min) => Err(format!("{name} must be at least {min} points")),
        Some(p) if p > i64::from(MAX_PROTECT_POINTS) => Err(format!("{name} is too large")),
        Some(p) => Ok(p as i32),
    }
}

fn round_to(v: f64, digits: i32) -> f64 {
    let f = 10f64.powi(digits.max(0));
    (v * f).round() / f
}

/// The SL the position should have now, when it is better than [current_sl] by at least half a point;
/// None when nothing should change. `digits` sets the point size (10^-digits).
pub fn next_stop(
    side: &str,
    bid: f64,
    ask: f64,
    open: f64,
    current_sl: Option<f64>,
    trail: Trail,
    digits: i32,
) -> Option<f64> {
    if trail.is_off() || !(bid > 0.0) || !(ask > 0.0) || !(open > 0.0) {
        return None;
    }
    let point = 10f64.powi(-digits.max(0));
    let is_buy = side.eq_ignore_ascii_case("BUY");
    // The price the SL is judged on, and the profit in points from it.
    let mkt = if is_buy { bid } else { ask };
    let profit_pts = if is_buy { (mkt - open) / point } else { (open - mkt) / point };
    // A tiny tolerance so a profit of exactly N points counts as N (float division).
    let reached = |pts: i32| pts > 0 && profit_pts + 1e-6 >= f64::from(pts);

    let mut target: Option<f64> = None;
    let better = |a: f64, b: f64| if is_buy { a.max(b) } else { a.min(b) };
    if reached(trail.break_even_points) {
        target = Some(open);
    }
    if reached(trail.trailing_points) {
        let follow = if is_buy {
            mkt - f64::from(trail.trailing_points) * point
        } else {
            mkt + f64::from(trail.trailing_points) * point
        };
        target = Some(target.map_or(follow, |t| better(t, follow)));
    }
    let target = round_to(target?, digits);
    // Never on or past the price it is judged on (that would close the position at once).
    if (is_buy && target >= mkt) || (!is_buy && target <= mkt) {
        return None;
    }
    match current_sl.filter(|v| *v > 0.0) {
        None => Some(target),
        Some(cur) if is_buy && target > cur + point * 0.5 => Some(target),
        Some(cur) if !is_buy && target < cur - point * 0.5 => Some(target),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TR: Trail = Trail { trailing_points: 200, break_even_points: 0 };
    const BE: Trail = Trail { trailing_points: 0, break_even_points: 100 };

    #[test]
    fn nothing_until_the_profit_reaches_the_distance() {
        // BUY at 1.10000, Bid 1.10150: 150 points in profit, trailing 200 -> not yet.
        assert_eq!(next_stop("BUY", 1.1015, 1.1017, 1.1, None, TR, 5), None);
        // 200 points: SL at Bid - 200 points = the open price.
        assert_eq!(next_stop("BUY", 1.102, 1.1022, 1.1, None, TR, 5), Some(1.1));
    }

    #[test]
    fn buy_trails_up_and_never_down() {
        assert_eq!(next_stop("BUY", 1.105, 1.1052, 1.1, Some(1.1), TR, 5), Some(1.103));
        // Price falls back: the SL stays where it is.
        assert_eq!(next_stop("BUY", 1.104, 1.1042, 1.1, Some(1.103), TR, 5), None);
        // A higher SL the client set is never pulled down.
        assert_eq!(next_stop("BUY", 1.105, 1.1052, 1.1, Some(1.1045), TR, 5), None);
    }

    #[test]
    fn sell_trails_down_on_the_ask_and_never_up() {
        // SELL at 1.10000, Ask 1.09500: 500 points in profit -> SL at Ask + 200 = 1.09700.
        assert_eq!(next_stop("SELL", 1.0948, 1.095, 1.1, None, TR, 5), Some(1.097));
        assert_eq!(next_stop("SELL", 1.0958, 1.096, 1.1, Some(1.097), TR, 5), None);
        assert_eq!(next_stop("SELL", 1.0938, 1.094, 1.1, Some(1.097), TR, 5), Some(1.096));
    }

    #[test]
    fn break_even_moves_the_sl_to_the_open_price_once() {
        assert_eq!(next_stop("BUY", 1.1009, 1.1011, 1.1, Some(1.099), BE, 5), None);
        assert_eq!(next_stop("BUY", 1.101, 1.1012, 1.1, Some(1.099), BE, 5), Some(1.1));
        // Already there (or better): nothing more to do.
        assert_eq!(next_stop("BUY", 1.103, 1.1032, 1.1, Some(1.1), BE, 5), None);
        assert_eq!(next_stop("SELL", 1.0988, 1.099, 1.1, None, BE, 5), Some(1.1));
    }

    #[test]
    fn both_take_the_better_stop() {
        let both = Trail { trailing_points: 200, break_even_points: 100 };
        assert_eq!(next_stop("BUY", 1.101, 1.1012, 1.1, None, both, 5), Some(1.1));
        assert_eq!(next_stop("BUY", 1.103, 1.1032, 1.1, None, both, 5), Some(1.101));
    }

    #[test]
    fn gold_with_two_digits() {
        // XAUUSD BUY at 2400.00, trailing 300 points = $3.00.
        let t = Trail { trailing_points: 300, break_even_points: 0 };
        assert_eq!(next_stop("BUY", 2405.0, 2405.3, 2400.0, None, t, 2), Some(2402.0));
    }

    #[test]
    fn off_or_bad_prices_do_nothing() {
        let off = Trail { trailing_points: 0, break_even_points: 0 };
        assert_eq!(next_stop("BUY", 1.2, 1.2, 1.1, None, off, 5), None);
        assert_eq!(next_stop("BUY", 0.0, 1.2, 1.1, None, TR, 5), None);
        assert_eq!(next_stop("BUY", 1.2, 1.2, 0.0, None, TR, 5), None);
    }

    #[test]
    fn validation() {
        assert_eq!(validate_points("Trailing stop", None, MIN_PROTECT_POINTS), Ok(0));
        assert_eq!(validate_points("Trailing stop", Some(0), MIN_PROTECT_POINTS), Ok(0));
        assert_eq!(validate_points("Trailing stop", Some(150), MIN_PROTECT_POINTS), Ok(150));
        assert!(validate_points("Trailing stop", Some(5), MIN_PROTECT_POINTS).is_err());
        assert!(validate_points("Break-even", Some(-3), MIN_PROTECT_POINTS).is_err());
        assert!(validate_points("Break-even", Some(2_000_000), MIN_PROTECT_POINTS).is_err());
    }
}
