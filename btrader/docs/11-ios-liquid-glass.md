# iPhone Liquid Glass - plan (PLAN ONLY, nothing built yet)

**Status on 2026-11-09:** planned and estimated, not approved to start. No code, build, commit or push is allowed until
the user says so explicitly.
**Do NOT push this file or the work to GitHub.** The repo is public and this is unreleased work (see the
`git-release-state` memory). Keep it on the local branch until the user approves a release.

## 1. What the client wants (fixed scope)

Make the **existing iPhone app** look like Apple's iOS 26 **Liquid Glass**. Look only.

- iPhone only. **Android and the website stay exactly as they are.**
- On iOS 26: Apple's **native** Liquid Glass wherever it is technically possible.
- On older iOS (15-25): keep the **current look** (or an equivalent fallback). No functional change.
- Cover **the whole app**: all screens (23 screen files), not only Home or the tab bar.
- **No new features. No navigation change.** Tabs stay Home, Quotes, Chart, Trade, History.
- **Out of scope** (client may ask later, for Android and iOS together): Settings tab, Bar / Heikin Ashi charts, new chart
  settings, Objects manager, Bulk operations (Close Losing), or any other MT5-style feature. The client's MT5
  screenshots are only a visual reference for where glass appears.
- **No regressions** in charts, trading, accounts, navigation.

This is an exception to the "build for Android, iOS and website" rule: the user named iPhone only here.

## 2. Idea: one "glass tag" per element, the platform does the rest

Every glass element in Dart carries a tag. The tag decides what is drawn, so screens never contain iOS-version checks.

```dart
IosGlass(kind: GlassKind.bar | button | sheet | menu | alert | toast | panel, child: ...)
```

Behaviour of the tag:

| Where the app runs | What the tag does |
|---|---|
| iPhone, iOS 26+ | Native Liquid Glass (see section 4) |
| iPhone, iOS 15-25 | Returns the child unchanged (current look) |
| iPhone with Reduce Transparency / Increase Contrast on | Current solid look (native iOS 26 glass adapts by itself; Flutter-drawn glass must check it) |
| Android, web, iPad | Returns the child unchanged, always |

The gate follows the pattern already used for `hideFunding` in `lib/state/crypto_policy.dart`: a value built into the
app (`!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS`, plus "iPhone" and "iOS 26+" asked from native code over a
channel such as `bx/glass`, next to the existing `bx/location` channel in `ios/Runner/AppDelegate.swift`). Tests flip it
with `debugDefaultTargetPlatformOverride` like `test/ios_no_funding_test.dart`.

All look values (blur, tint, corner radius, edge light) live in **one** `GlassTheme`, never in screens.

## 3. What gets glass and what stays solid

Counts from the code review on 2026-11-08 (re-count before starting):

| Element | Native on iOS 26? | Where |
|---|---|---|
| Bottom tab bar (same 5 tabs) | Yes: native bar, Flutter still owns the pages | `lib/shell.dart` (`NavigationBar`) |
| Alerts / confirmations | Yes: native alert (glass comes with the iOS 26 SDK) | 6 `AlertDialog` in 5 files, one `showIosAlert` helper |
| Pop-up menus | Yes: native menu / action sheet | chart menu, trade menus |
| Top bars and round icon buttons | Glass surface via the tag | `PortalPage` in `widgets/portal_ui.dart` (22 uses), 16 `AppBar` |
| Bottom sheets | Glass surface via the tag | 10 `showModalBottomSheet` in 4 files, `drawings_sheet.dart`, `indicators_sheet.dart` |
| Side menu | Glass surface via the tag | `widgets/portal_drawer.dart` |
| Floating chart controls and panels | Glass surface via the tag | `radial_chart_menu.dart`, `pending_panel.dart`, `account_actions.dart`, chart overlay buttons |
| Toasts | Glass surface via the tag | `widgets/trade_toast.dart` |

**Stay solid on purpose** (readability and speed, and it is how Apple and MT5 do it): cards (`InfoCard` 48 uses,
`Card` 82), lists, the chart canvas (`candle_chart.dart` painting), prices and P/L figures, forms and text fields.

Work order: shared components first (about 60% of the result), then check every screen once.

## 4. How native glass reaches a Flutter app (technical)

The app is **Flutter**: Flutter draws its own pixels, so Apple's `.glassEffect()` / `.buttonStyle(.glass)` (SwiftUI)
cannot be switched on for Flutter widgets. Two mechanisms:

1. **Native controls** (tab bar, alert, menu, action sheet): Flutter calls native code over a `MethodChannel`; iOS draws
   the control. When the app is built with the **iOS 26 SDK (Xcode 26)** standard UIKit controls adopt Liquid Glass
   by themselves.
2. **Native glass surface behind Flutter widgets** (top bar, sheet, panel, toast): a `UiKitView` platform view hosting a
   `UIVisualEffectView` with `UIGlassEffect` (UIKit), or a SwiftUI view with `.glassEffect(in:)` inside a
   `UIHostingController`. Flutter sizes it, draws its child on top. Verify the exact API names against Apple's docs
   ("Liquid Glass") when implementing.

**Biggest technical risk (the prototype must settle it):** native glass blurs what is *behind* the native view. Flutter
content is one big Flutter view, so blur of Flutter content under a platform view may not look right, and many platform
views can cost speed. If the prototype shows that, fallback for iOS 26 is **Flutter-drawn glass** (`BackdropFilter` +
translucent fill + light edge). It looks close but is not Apple's real glass, so tell the client honestly.

**Shell constraint:** `PortalShell` keeps the WebSocket and symbol subscription alive on every tab. The native tab bar
must only **switch routes**; it must never create separate native pages, or the live prices would stop.

## 5. Xcode 26 changes the look even before any glass work

- Building with Xcode 26 makes the **native** parts (alerts, system bars, keyboard, share sheet, pickers, permission
  popups) adopt Liquid Glass automatically. Flutter widgets do not change.
- `codemagic.yaml` uses `xcode: latest`, and `build-ios.sh` runs on the Mac's Xcode. A release built with Xcode 26
  changes those parts **without any plan**. Decide this on purpose.
- `UIDesignRequiresCompatibility = true` in `ios/Runner/Info.plist` opts out until the glass work is ready. Apple
  says this key is temporary. Remove it when glass ships.
- Deployment target is iOS 15.0 today (`IPHONEOS_DEPLOYMENT_TARGET`): keep it, wrap everything native in
  `#available(iOS 26, *)`.

## 6. Rules for whoever implements this

- Every change is gated to iPhone. **Nothing visible may change on Android or web.** Add tests for ios / android / web.
- Styling only: no change to routes, providers, trading, chart logic, or the iOS rules already in the app (no
  deposit/withdraw on iOS, Pakistan-only location gate).
- Do not restyle the chart canvas, prices or cards. Do not add or move tabs.
- Shared components and `GlassTheme` first. No per-screen hard-coded blur values.
- Respect Reduce Transparency and Increase Contrast. Flutter does not expose Reduce Transparency, so read it natively
  (`UIAccessibility.isReduceTransparencyEnabled`) over the channel.
- iOS builds need a Mac, Xcode 26 and real devices (`build-ios.sh` or Codemagic). Production config only, build number
  above the last TestFlight build.
- Follow the git rules in the `git-release-state` memory: unreleased work is not pushed.

## 7. Phases and estimate (1 developer, working days)

| Phase | Days |
|---|---|
| 0. Prototype on a real iOS 26 iPhone: native tab bar (same 5 tabs), a native alert, one glass sheet and top bar over live Flutter screens, scroll speed on Quotes | 3-4 |
| 1. Native glass tab bar + older-iOS fallback | 3-4 |
| 2. Native alerts and menus through one helper | 2-3 |
| 3. Glass top bars and round buttons (shared component) | 2-3 |
| 4. Glass sheets, side menu, chart overlay controls, toasts | 4-5 |
| 5. Check every screen: safe areas, light/dark, accessibility settings | 3-4 |
| **Development** | **17-23** |
| Testing on iPhones and iOS versions | 4-5 |
| Full regression (trading, chart, accounts, navigation) + Android/web check | 3-4 |
| Bug fixing and final QA | 3-4 |
| **Total** | **27-36** (2 developers about 18-24; add 1-3 days App Store review) |

Glass on content cards as well would add 6-8 days and risks readability and speed. Not planned.

**Commercial status (ask the user before planning around a deadline):** the client was told "15 working days for 1 dev +
QA + DevOps". The client offered $864 at $18/hour, which is 48 hours, not 15 days. Not settled.
If the budget stays short, ship phases 0-3 first (tab bar, alerts, top bars) and treat 4-5 as a second release.

## 8. Acceptance for the prototype (sign-off before the rollout)

- Native tab bar with the same 5 tabs; pages and WebSocket behave exactly as today.
- Native alert and one glass sheet look right over live Flutter content on iOS 26.
- Quotes scrolling with live prices stays smooth on the oldest supported iPhone.
- iOS 15-25 looks exactly as today. Android and web are unchanged.

## 9. Test checklist for the full work

- Devices: iOS 26 (iPhone 15 and a newer one), iOS 18, and an older iPhone on iOS 15-17.
- Light and dark, Reduce Transparency, Increase Contrast, Low Power Mode, large text, keyboard over glass, safe areas.
- Regression: open/close/modify trades, SL/TP, pending orders, chart pan and zoom, account switch, login and register
  with the location gate, KYC upload, push permission, history.
- Android and web builds compared with the current release.

## 10. Open decisions for the user / client

- iPad: default is **no glass** (client said iPhone only).
- iOS 15-25: default is **keep the current look**.
- Opt-out key `UIDesignRequiresCompatibility` until the glass release: yes or no.
- If the native tab bar cannot coexist with the router shell, use a Flutter-drawn glass tab bar on iOS 26.
