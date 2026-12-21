import ActivityKit
import SwiftUI
import WidgetKit

/// The LiveActivity extension: draws the trade P/L in the Dynamic Island (iPhone 14 Pro and later) and on the Lock
/// Screen. It only shows what it is given (by the app, or by the server's push); it never reads or changes anything.
@main
struct BxLiveActivityBundle: WidgetBundle {
  var body: some Widget {
    BxTradeLiveActivity()
  }
}

struct BxTradeLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: BxTradeAttributes.self) { context in
      BxLockScreenView(state: context.state, login: context.attributes.login)
        .activityBackgroundTint(Color(red: 0.06, green: 0.08, blue: 0.12))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let s = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack(spacing: 8) {
            BxLogo(size: 26)
            VStack(alignment: .leading, spacing: 1) {
              Text(s.count == 0 ? "Closed" : "\(s.count) open")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
              Text("#\(context.attributes.login)")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.6))
            }
          }
          .padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          VStack(alignment: .trailing, spacing: 1) {
            Text(BxFmt.money(s.pl, s.currency, signed: true))
              .font(.title3.weight(.bold))
              .monospacedDigit()
              .foregroundColor(BxFmt.color(s.pl))
              .lineLimit(1)
              .minimumScaleFactor(0.6)
            Text("Equity \(BxFmt.money(s.equity, s.currency, signed: false))")
              .font(.caption2)
              .monospacedDigit()
              .foregroundColor(.white.opacity(0.6))
              .lineLimit(1)
              .minimumScaleFactor(0.6)
          }
          .padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.bottom) {
          BxLines(state: s, compact: true)
            .padding(.horizontal, 4)
        }
      } compactLeading: {
        BxLogo(size: 18)
      } compactTrailing: {
        Text(BxFmt.compact(s.pl, s.currency))
          .font(.caption.weight(.semibold))
          .monospacedDigit()
          .foregroundColor(BxFmt.color(s.pl))
      } minimal: {
        Text(BxFmt.minimal(s.pl))
          .font(.caption2.weight(.bold))
          .monospacedDigit()
          .foregroundColor(BxFmt.color(s.pl))
          .minimumScaleFactor(0.5)
      }
    }
  }
}

// MARK: - Views

struct BxLogo: View {
  let size: CGFloat
  var body: some View {
    Image("BxLogo")
      .resizable()
      .scaledToFit()
      .frame(width: size, height: size)
  }
}

struct BxLockScreenView: View {
  let state: BxTradeAttributes.ContentState
  let login: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        BxLogo(size: 30)
        VStack(alignment: .leading, spacing: 2) {
          Text("Burjex Prime")
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
          Text(subtitle)
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(.white.opacity(0.65))
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        Text(BxFmt.money(state.pl, state.currency, signed: true))
          .font(.title2.weight(.bold))
          .monospacedDigit()
          .foregroundColor(BxFmt.color(state.pl))
          .lineLimit(1)
          .minimumScaleFactor(0.6)
      }
      if !state.lines.isEmpty {
        BxLines(state: state, compact: false)
      }
    }
    .padding(16)
  }

  private var subtitle: String {
    if state.count == 0 { return "All trades closed" }
    let trades = state.count == 1 ? "1 open trade" : "\(state.count) open trades"
    return "\(trades) · Equity \(BxFmt.money(state.equity, state.currency, signed: false))"
  }
}

struct BxLines: View {
  let state: BxTradeAttributes.ContentState
  let compact: Bool

  var body: some View {
    VStack(spacing: compact ? 3 : 5) {
      ForEach(Array(state.lines.prefix(3).enumerated()), id: \.offset) { _, line in
        HStack(spacing: 6) {
          Text(line.s)
            .font((compact ? Font.caption : Font.footnote).weight(.semibold))
            .foregroundColor(.white)
          Text("\(line.d == "SELL" ? "sell" : "buy") \(BxFmt.lots(line.v))")
            .font(compact ? .caption2 : .caption)
            .monospacedDigit()
            .foregroundColor(line.d == "SELL" ? Color(red: 1.0, green: 0.45, blue: 0.42) : Color(red: 0.45, green: 0.66, blue: 1.0))
          Spacer(minLength: 6)
          Text(BxFmt.money(line.p, state.currency, signed: true))
            .font((compact ? Font.caption : Font.footnote).weight(.semibold))
            .monospacedDigit()
            .foregroundColor(BxFmt.color(line.p))
            .lineLimit(1)
        }
      }
    }
  }
}

// MARK: - Formatting

enum BxFmt {
  static func color(_ v: Double) -> Color {
    if v > 0.004 { return Color(red: 0.20, green: 0.80, blue: 0.40) }
    if v < -0.004 { return Color(red: 1.0, green: 0.30, blue: 0.27) }
    return .white
  }

  static func currencySymbol(_ ccy: String) -> String {
    switch ccy.uppercased() {
    case "USD", "USC", "": return "$"
    case "EUR": return "€"
    case "GBP": return "£"
    case "JPY": return "¥"
    case "INR": return "₹"
    default: return ccy.uppercased() + " "
    }
  }

  private static func number(_ v: Double, decimals: Int) -> String {
    let f = NumberFormatter()
    f.locale = Locale(identifier: "en_US")
    f.numberStyle = .decimal
    f.minimumFractionDigits = decimals
    f.maximumFractionDigits = decimals
    return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(decimals)f", v)
  }

  private static func sign(_ v: Double, signed: Bool) -> String {
    if v < -0.004 { return "-" }
    if signed && v > 0.004 { return "+" }
    return ""
  }

  /// "+$1,234.56" / "-$12.40" / "$5,000.00".
  static func money(_ v: Double, _ ccy: String, signed: Bool) -> String {
    "\(sign(v, signed: signed))\(currencySymbol(ccy))\(number(abs(v), decimals: 2))"
  }

  /// The narrow space next to the camera: "+$45.20", "-$1,234", "+$12.3K".
  static func compact(_ v: Double, _ ccy: String) -> String {
    let a = abs(v)
    let body: String
    if a >= 100_000 {
      body = number(a / 1000, decimals: 0) + "K"
    } else if a >= 10_000 {
      body = number(a / 1000, decimals: 1) + "K"
    } else if a >= 1000 {
      body = number(a, decimals: 0)
    } else {
      body = number(a, decimals: 2)
    }
    return "\(sign(v, signed: true))\(currencySymbol(ccy))\(body)"
  }

  /// The smallest view (another app shares the island): "+45", "-1.2K".
  static func minimal(_ v: Double) -> String {
    let a = abs(v)
    let body: String
    if a >= 1000 {
      body = number(a / 1000, decimals: 1) + "K"
    } else {
      body = number(a, decimals: 0)
    }
    return "\(sign(v, signed: true))\(body)"
  }

  static func lots(_ v: Double) -> String {
    number(v, decimals: 2)
  }
}
