import ActivityKit
import Foundation

/// The trade P/L Live Activity (Dynamic Island and Lock Screen). Compiled into both the app (which starts it) and
/// the LiveActivity extension (which draws it), so the two always agree on the type.
///
/// ContentState must match what the server pushes (btrader apps/trading-engine/src/live-activity.logic.ts, LaState)
/// and what the app sends (lib/services/live_activity_service.dart): same names, same types, or iOS drops the update.
@available(iOS 16.1, *)
struct BxTradeAttributes: ActivityAttributes {
  struct Line: Codable, Hashable {
    /// Symbol, "BUY" / "SELL", lots, P/L.
    var s: String
    var d: String
    var v: Double
    var p: Double
  }

  struct ContentState: Codable, Hashable {
    /// Floating P/L of all open trades (swap and commission included), in the account currency.
    var pl: Double
    var equity: Double
    var currency: String
    /// Open trades; 0 once all are closed (the last view before the activity goes away).
    var count: Int
    /// Up to three symbols with the largest P/L.
    var lines: [Line]
  }

  /// The trading account's login number.
  var login: String
}
