import ActivityKit
import Flutter
import Foundation

/// The app's side of the trade P/L Live Activity. Channel `bx/live_activity` (lib/services/live_activity_service.dart):
///   supported -> true when this iPhone can show Live Activities and the user has not turned them off
///   start   {login, state} -> shows the activity for this account (ends one for another account)
///   update  {state}        -> new figures while the app is open
///   end     {state?}       -> removes it
///   current                -> {login, token} of the running activity, or nil
/// and calls back `token {login, token}` with the activity's push token (hex), which the app gives the server so it
/// can update the figures while the app is closed.
///
/// Compiled into the app only when the LiveActivity extension is (Codemagic, LIVE_ACTIVITY=true); AppDelegate finds
/// it by name, so a build without it is exactly as before.
@objc(BxLiveActivityBridge)
final class BxLiveActivityBridge: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private var watching = Set<String>()

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "bx/live_activity", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(BxLiveActivityBridge(channel: channel), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard #available(iOS 16.2, *) else {
      result(call.method == "supported" ? false : nil)
      return
    }
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "supported":
      result(ActivityAuthorizationInfo().areActivitiesEnabled)
    case "start":
      start(args, result)
    case "update":
      update(args, result)
    case "end":
      end(args, result)
    case "current":
      current(result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @available(iOS 16.2, *)
  private static func state(_ raw: Any?) -> BxTradeAttributes.ContentState? {
    guard let raw = raw, JSONSerialization.isValidJSONObject(raw),
      let data = try? JSONSerialization.data(withJSONObject: raw)
    else { return nil }
    return try? JSONDecoder().decode(BxTradeAttributes.ContentState.self, from: data)
  }

  @available(iOS 16.2, *)
  private static func content(_ s: BxTradeAttributes.ContentState) -> ActivityContent<BxTradeAttributes.ContentState> {
    // Marked stale after 3 minutes without new figures (app closed and the server not reaching the phone).
    ActivityContent(state: s, staleDate: Date().addingTimeInterval(180))
  }

  private static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }

  @available(iOS 16.2, *)
  private func start(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let login = args["login"] as? String, !login.isEmpty, let s = Self.state(args["state"]) else {
      result(FlutterError(code: "bad_args", message: "login and state required", details: nil))
      return
    }
    let running = Activity<BxTradeAttributes>.activities
    if let same = running.first(where: { $0.attributes.login == login && $0.activityState == .active }) {
      watchToken(same)
      Task { await same.update(Self.content(s)) }
      result(nil)
      return
    }
    for other in running {
      Task { await other.end(nil, dismissalPolicy: .immediate) }
    }
    do {
      let activity = try Activity.request(
        attributes: BxTradeAttributes(login: login), content: Self.content(s), pushType: .token)
      watchToken(activity)
      result(nil)
    } catch {
      result(FlutterError(code: "start_failed", message: error.localizedDescription, details: nil))
    }
  }

  @available(iOS 16.2, *)
  private func update(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let s = Self.state(args["state"]) else {
      result(FlutterError(code: "bad_args", message: "state required", details: nil))
      return
    }
    for a in Activity<BxTradeAttributes>.activities where a.activityState == .active {
      Task { await a.update(Self.content(s)) }
    }
    result(nil)
  }

  @available(iOS 16.2, *)
  private func end(_ args: [String: Any], _ result: @escaping FlutterResult) {
    let s = Self.state(args["state"])
    for a in Activity<BxTradeAttributes>.activities {
      let last = ActivityContent(state: s ?? a.content.state, staleDate: nil)
      Task { await a.end(last, dismissalPolicy: .immediate) }
    }
    result(nil)
  }

  @available(iOS 16.2, *)
  private func current(_ result: @escaping FlutterResult) {
    guard let a = Activity<BxTradeAttributes>.activities.first(where: { $0.activityState == .active }) else {
      result(nil)
      return
    }
    watchToken(a)
    var out: [String: Any] = ["login": a.attributes.login]
    if let t = a.pushToken { out["token"] = Self.hex(t) }
    result(out)
  }

  /// Sends the activity's push token to Dart now (when known) and whenever iOS changes it.
  @available(iOS 16.2, *)
  private func watchToken(_ a: Activity<BxTradeAttributes>) {
    let login = a.attributes.login
    if let t = a.pushToken {
      channel.invokeMethod("token", arguments: ["login": login, "token": Self.hex(t)])
    }
    if watching.contains(a.id) { return }
    watching.insert(a.id)
    let channel = self.channel
    Task {
      for await data in a.pushTokenUpdates {
        let token = Self.hex(data)
        await MainActor.run {
          channel.invokeMethod("token", arguments: ["login": login, "token": token])
        }
      }
    }
  }
}
