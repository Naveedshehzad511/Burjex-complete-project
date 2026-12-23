import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Gradient;
import 'package:flutter/gestures.dart' show DeviceGestureSettings, DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:btrader_core/btrader_core.dart';

import '../state/chart_colors.dart';
import '../state/trade_history.dart';
import 'drawing_geometry.dart';
import 'drawing_style.dart';
import 'ios_glass.dart';
import 'radial_chart_menu.dart';

/// [bar] is the MT5 OHLC bar chart (only offered by the Chart Settings screen on the apps).
enum ChartType { candles, line, bar }

/// Zoom requests from outside the chart (the web terminal's + / - buttons and mouse wheel). Each request is a
/// factor on the number of visible bars: below 1 zooms in, above 1 zooms out. Unused on the phone apps.
final chartZoomRequests = ValueNotifier<(int, double)>((0, 1.0));

/// Asks the chart(s) on screen to zoom by [factor] (see [chartZoomRequests]).
void requestChartZoom(double factor) => chartZoomRequests.value = (chartZoomRequests.value.$1 + 1, factor);

/// Which higher period a bar belongs to, for MT5's "Show period separators" (a separator is drawn where this
/// changes between two neighbouring bars). MT5's fixed mapping: M1–H1 → days, H4 → weeks (Monday start),
/// D1 → months, W1 and MN → years. Uses the trade server's clock, like the time-axis labels, so a line sits on the date change they show.
@visibleForTesting
int periodSeparatorKey(DateTime d, Timeframe tf) {
  switch (tf) {
    case Timeframe.m1:
    case Timeframe.m5:
    case Timeframe.m15:
    case Timeframe.m30:
    case Timeframe.h1:
      return d.year * 10000 + d.month * 100 + d.day;
    case Timeframe.h4:
      final monday = DateTime(d.year, d.month, d.day - (d.weekday - DateTime.monday));
      return monday.year * 10000 + monday.month * 100 + monday.day;
    case Timeframe.d1:
      return d.year * 100 + d.month;
    case Timeframe.w1:
    case Timeframe.mn1:
      return d.year;
  }
}

/// What a chart level represents. Drives colour, dragging and what a tap does.
/// [LevelKind.limit] is a Stop Limit order's limit (fill) price; its stop trigger
/// uses [LevelKind.pending] / [LevelKind.draft] like any other pending entry.
enum LevelKind { entry, sl, tp, pending, draft, limit }

/// A horizontal price level to draw on the chart (entry / SL / TP / pending).
///
/// The VISIBLE line is thin; interaction uses [kHitSlop] either side of it, so
/// a level is easy to grab on a phone without looking heavy.
class ChartLevel {
  final double price;
  final Color color;
  final String label;
  final bool dashed;
  final String? id;
  final LevelKind kind;

  /// Can be dragged to a new price (SL / TP / pending / draft while editing).
  final bool draggable;

  /// Tap opens the SL/TP editor for this level's position / pending order.
  final bool tappable;

  /// false = MT5's plain inline label (coloured text on the line, no box) — used by
  /// open-position lines. true = a filled tag. Every on-chart level now uses the
  /// plain MT5 style (false); the filled variant is kept only for opt-in callers.
  final bool boxed;

  /// Re-labels the level for a price it is being dragged to (so "SL, -12.30 USD,
  /// -41 points" follows the finger). Null = the static [label].
  final String Function(double price)? labelFor;

  /// Colour for the P&L part of the label (the text after the last ", "), e.g. blue profit /
  /// red loss on an open position's `BUY 0.10, -2.90 USD`. Null = the whole label is [color].
  final Color? plColor;

  /// Colour of the label text when it differs from the line's [color] (Chart Settings > Colors: "... line text").
  /// Null = the text takes the line's colour, as always.
  final Color? textColor;
  const ChartLevel(
    this.price,
    this.color,
    this.label, {
    this.dashed = true,
    this.id,
    this.kind = LevelKind.entry,
    this.draggable = false,
    this.tappable = false,
    this.boxed = false,
    this.labelFor,
    this.plColor,
    this.textColor,
  });
}

/// Half-height (logical px) of the touch target around a level line.
const double kHitSlop = 22;

/// Visible stroke of order lines (entry / SL / TP / pending) — slightly thinner
/// than before; the hit area above is unchanged.
const double kLevelStroke = 0.5; // MT5-thin order / SL / TP lines (was 0.8)

/// Visible stroke of candle wicks — thinner and cleaner; bodies are untouched.
const double kWickStroke = 0.7;

/// Zoom limits measured on MT5 (Android): about 10.5 bars when zoomed all the way in, and bars no closer
/// than 0.875 logical px when zoomed all the way out. Everything in between is smooth.
const double kMinBarsOnScreen = 10.5;
const double kMinSlotW = 0.875;

/// iPhone (MT5 iOS) pinch zoom: nine fixed candle spacings, in logical pixels per bar, from fully zoomed out to
/// fully zoomed in. The middle steps, where clients normally work, are closer together than the ends.
const List<double> kIosZoomSlots = [1, 2, 3, 4, 6, 8, 12, 24, 48];

/// How far the fingers must spread (or pinch) since the last step before the next one is taken.
/// 12% (was 25%): less finger travel per step.
const double kIosZoomStepScale = 1.12;

/// The [kIosZoomSlots] index whose spacing is nearest [slotPx] (compared as ratios).
int iosZoomIndexFor(double slotPx) {
  var best = 0;
  var bestD = double.infinity;
  for (var i = 0; i < kIosZoomSlots.length; i++) {
    final d = (math.log(slotPx) - math.log(kIosZoomSlots[i])).abs();
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  }
  return best;
}

/// MT5 magnet: how close (px) a drawing point must come to a bar's open / high / low / close to snap onto it.
const double _kMagnetPx = 12;

/// Body and wick width, in device pixels, of a candle whose slot is [slotPx] wide, as MT5 draws them: the body
/// is at most 2/3 of the slot, in whole pixels, so there is always a clear gap to the next candle. Body and wick
/// are both odd or both even, which keeps the wick exactly in the middle.
({int body, int wick}) candleWidthsPx(double slotPx, double dpr) {
  var body = math.max(1, (slotPx * 2 / 3 + 1e-6).floor());
  var wick = math.max(1, (kWickStroke * dpr).round());
  if (body < wick + 2) wick = 1; // zoomed out: the wick must not be wider than the body
  if (body > 1 && body.isOdd != wick.isOdd) body--;
  return (body: body, wick: wick);
}

/// [bar] closing at the live Bid, so the body always ends exactly on the Bid line. A price and the server bar built
/// from it are separate messages, and a frame drawn between the two showed the candle stopping short of the line.
/// Drawing only: nothing is stored, the server's bar stays the authority, and only the bar forming now
/// ([liveBucket]) is touched, never a finished one.
Candle barAtLivePrice(Candle bar, double? livePrice, int? liveBucket) {
  if (livePrice == null || livePrice <= 0 || bar.t != liveBucket || bar.c == livePrice) return bar;
  return bar.copyWith(c: livePrice, h: math.max(bar.h, livePrice), l: math.min(bar.l, livePrice));
}

/// The visible (non-null) values of overlay indicator lines within the given
/// window. Shared by the painter and the tap→price mapping so the price range
/// (and therefore the crosshair/tap math) folds overlays in identically.
List<double> overlayValuesInWindow(List<ComputedIndicator> overlays, int start, int end) {
  final out = <double>[];
  for (final ind in overlays) {
    for (final ln in ind.lines) {
      final v = ln.values;
      for (var i = start; i < end && i < v.length; i++) {
        final x = v[i];
        if (x != null) out.add(x);
      }
    }
  }
  return out;
}

/// Map a chart-space time to an x-pixel over the visible window [w] with the
/// given [slot] width. Interpolates between bracketing bars (handles
/// weekend/holiday gaps) and extrapolates beyond the edges using the edge bar
/// spacing. Shared by the painter (drawing render) and the state (hit-testing).
double xForTimeInWindow(List<Candle> w, int t, double slot) {
  final n = w.length;
  if (n == 0) return 0;
  if (n == 1) return slot / 2;
  if (t <= w.first.t) {
    final sp = w[1].t - w[0].t;
    return slot / 2 + (sp == 0 ? 0 : (t - w.first.t) / sp) * slot;
  }
  if (t >= w.last.t) {
    final sp = w[n - 1].t - w[n - 2].t;
    return slot * (n - 1) + slot / 2 + (sp == 0 ? 0 : (t - w.last.t) / sp) * slot;
  }
  for (var i = 0; i < n - 1; i++) {
    if (t >= w[i].t && t <= w[i + 1].t) {
      final span = w[i + 1].t - w[i].t;
      final frac = span == 0 ? 0.0 : (t - w[i].t) / span;
      return slot * i + slot / 2 + frac * slot;
    }
  }
  return slot * (n - 1) + slot / 2;
}

/// The x of a trade marker at time [t]: the centre of the bar the time falls in (so an entry sits on its candle, not
/// between two), and, outside the loaded bars, the same continuation [xForTimeInWindow] gives. Shared by the painter
/// and the tap hit-test, like every other time-to-pixel mapping here.
double xForTradeTime(List<Candle> w, int t, double slot) {
  final n = w.length;
  if (n == 0) return 0;
  final span = n > 1 ? w[n - 1].t - w[n - 2].t : 60;
  if (t >= w.first.t && t < w.last.t + span) {
    var lo = 0, hi = n - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (w[mid].t <= t) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return slot * lo + slot / 2;
  }
  return xForTimeInWindow(w, t, slot);
}

/// The chart time under pixel [dx] for placing a drawing point: snapped to the bar whose slot it falls in, and
/// continued past the last (or before the first) bar by whole bar-steps, so a point can be put in the empty
/// area to the right of the newest candle - the future - instead of being pulled back onto it. The inverse of
/// [xForTimeInWindow] at the slot centres, so a placed point and its drawn position agree.
int snapTimeAtX(List<Candle> w, double dx, double xShift, double slot) {
  final n = w.length;
  if (n == 0) return 0;
  if (n == 1) return w.first.t;
  final i = ((dx - xShift) / slot).floor(); // slot index; < 0 or >= n is outside the loaded bars
  if (i >= 0 && i < n) return w[i].t;
  if (i < 0) return w.first.t + i * (w[1].t - w[0].t);
  return w.last.t + (i - (n - 1)) * (w[n - 1].t - w[n - 2].t);
}

/// Padded visible price range (high/low) for a window of candles + overlay
/// levels + indicator overlay values. Shared by the painter and the tap→price
/// mapping so they never drift.
///
/// [priceZoom] is the independent vertical/price-axis zoom (1 = auto-fitted
/// to the data, <1 = compressed/zoomed in, >1 = expanded/zoomed out) — driven
/// by dragging the right-hand price ladder, and kept deliberately separate
/// from [vShift] (a pure pan of that same range, from dragging the chart
/// body) so "zoom the price scale" and "shift the price scale" never fight
/// over the same state.
({double hi, double lo}) chartRange(List<Candle> cs, List<ChartLevel> levels,
    {List<double> extra = const [], double vShift = 0, double priceZoom = 1}) {
  var hi = cs.first.h, lo = cs.first.l;
  for (final k in cs) {
    if (k.h > hi) hi = k.h;
    if (k.l < lo) lo = k.l;
  }
  // Fold open-position / SL / TP levels into the range so a trade near the price is never hidden -
  // but only those within reach of the candles. A line far from the visible bars (several open
  // trades spread over a wide price band, an entry from long ago, an SL / TP far away) used to
  // stretch the scale until the candles were a thin sliver and the chart looked dead; MT5 scales
  // to the candles and simply lets such a line sit off-screen. A line being edited / dragged is
  // always kept in view so it can be placed.
  final candleHi = hi, candleLo = lo;
  final reach = math.max(candleHi - candleLo, candleHi.abs() * 0.0002) * 0.4;
  for (final lv in levels) {
    if (lv.price <= 0) continue;
    if (!lv.draggable && (lv.price > candleHi + reach || lv.price < candleLo - reach)) continue;
    if (lv.price > hi) hi = lv.price;
    if (lv.price < lo) lo = lv.price;
  }
  // Fold in overlay indicator values (moving averages, Bollinger bands) so they
  // stay on-screen instead of clipping at the extremes.
  for (final v in extra) {
    if (v > hi) hi = v;
    if (v < lo) lo = v;
  }
  final pad = (hi - lo) * 0.08;
  var top = hi + pad, bottom = lo - pad;
  if (priceZoom != 1) {
    final mid = (top + bottom) / 2;
    final half = (top - bottom) / 2 * priceZoom;
    top = mid + half;
    bottom = mid - half;
  }
  // Vertical pan: slide the whole price window by a fraction of its height.
  final shift = vShift * (top - bottom);
  return (hi: top + shift, lo: bottom + shift);
}

/// Interactive candlestick/line chart — pan (drag), zoom (pinch), crosshair
/// (long-press), candle/line types, MT5-style price ladder + time axis, and
/// entry/SL/TP level overlays. Tapping the right price axis fires [onPriceTap]
/// with the price at that level. Indicator overlays draw on the price pane;
/// oscillators stack in resizable sub-panes below. No external charting dep.
class CandleChart extends StatefulWidget {
  const CandleChart({
    super.key,
    required this.candles,
    required this.digits,
    required this.tf,
    this.livePrice,
    this.liveBucket,
    this.askPrice,
    this.type = ChartType.candles,
    this.periodSeparators = false,
    this.showGrid = true,
    this.countdown = false,
    this.closedFrame = false,
    this.trades = const [],
    this.onTradeTap,
    this.palette = ChartPalette.empty,
    this.freeMovement = true,
    this.levels = const [],
    this.overlays = const [],
    this.oscillators = const [],
    this.drawings = const [],
    this.activeTool,
    this.pendingAnchors = const [],
    this.onAnchor,
    this.onMoveAnchor,
    this.onCreateDrawing,
    this.onMoveDrawing,
    this.onDeleteDrawing,
    this.onDrawingActions,
    this.onUpdateDrawing,
    this.onPriceTap,
    this.onLevelDragEnd,
    this.onLevelTap,
    this.onEmptyTap,
    this.onAutoFit,
    this.onNeedOlder,
    this.olderPending,
    this.olderExhausted,
    this.debugViewport,
    this.loadingOlder = false,
    this.crosshairMode = false,
    this.viewKey,
    this.onSelectTool,
    this.onOpenIndicators,
    this.onOpenChartMenu,
    this.onContextMenu,
    this.onOpenSettings,
    this.onOpenObjects,
    this.onDuplicate,
  });
  final List<Candle> candles;
  final int digits;
  final Timeframe tf;

  /// The current dealable Bid — the dashed Bid line locks to this and stays
  /// put while you scroll back, instead of following the last visible candle.
  final double? livePrice;

  /// Open time of the bar [livePrice] belongs to (see [barAtLivePrice]).
  final int? liveBucket;

  /// The current dealable Ask (group-markup applied, same as the BUY panel).
  /// Drawn as a second dashed line above Bid, color-coded like the SELL/BUY
  /// panels so the two are distinguishable at a glance. Null (no line drawn)
  /// until a live quote exists for the symbol.
  final double? askPrice;
  final ChartType type;

  /// MT5 "Show period separators": dashed vertical lines at the higher-timeframe borders (see [periodSeparatorKey]).
  final bool periodSeparators;

  /// MT5 "Show grid".
  final bool showGrid;

  /// MT5 "Countdown to bar close": the time left in the forming bar, beside the Bid line.
  final bool countdown;

  /// MT5 box: the top frame line stops at the price axis (┐), like the bottom one (┘), instead of running on
  /// across the price labels. Used when the toolbar is directly above the chart (trading panel at the bottom).
  final bool closedFrame;

  /// Closed trades to mark (Chart Settings > Trade history): an arrow at each entry and exit, joined by a dashed line.
  /// Tapping one calls [onTradeTap] with the trade and whether its exit marker was hit.
  final List<ChartTrade> trades;
  final void Function(ChartTrade trade, bool exit)? onTradeTap;

  /// Chart Settings > Colors: the colours the user chose; an element it does not name keeps the theme's colour.
  final ChartPalette palette;

  /// Chart Settings > Free chart movement. Off = Auto-scale: the chart moves horizontally only and the price
  /// scale always fits the visible bars (no vertical drag).
  final bool freeMovement;
  final List<ChartLevel> levels;

  /// Indicator overlays (SMA/EMA/WMA/Bollinger), full-length aligned to
  /// [candles]. Drawn on the price pane.
  final List<ComputedIndicator> overlays;

  /// Oscillator indicators (RSI/MACD/Stochastic/ATR), full-length aligned to
  /// [candles]. Each gets its own stacked sub-pane below the price chart.
  final List<ComputedIndicator> oscillators;

  /// User-drawn objects (horizontal lines, trendlines, Fibonacci) for the
  /// active symbol. Rendered on the price pane, pinned by (time, price).
  final List<DrawingObject> drawings;

  /// When non-null the chart is in placement mode: taps on the price pane emit
  /// [onAnchor] instead of trading, and [pendingAnchors] preview the placement.
  final DrawingType? activeTool;
  final List<DrawingAnchor> pendingAnchors;
  final void Function(DrawingAnchor anchor)? onAnchor;

  /// Fired once when a drag of an existing drawing's anchor is released.
  final void Function(String id, int anchorIndex, DrawingAnchor anchor)? onMoveAnchor;

  /// Fired once when a touch-drag-release made with a multi-point tool ends: the tool and its
  /// anchors (start, end). The caller adds the drawing and resets the tool.
  final void Function(DrawingType tool, List<DrawingAnchor> anchors)? onCreateDrawing;

  /// Fired once when a whole drawing has been dragged to a new place and released.
  final void Function(String id, List<DrawingAnchor> anchors)? onMoveDrawing;

  /// Fired when the on-chart delete button is tapped for the selected drawing.
  final void Function(String id)? onDeleteDrawing;

  /// Long-press (or right-click) on a drawing: the caller shows Delete / Copy / Properties / Cancel.
  /// [copyAnchors] is the drawing shifted a little on screen, where a Copy should be placed.
  /// [openStyle] shows the bottom style bar for this drawing (the popup's Style choice).
  final void Function(DrawingObject d, List<DrawingAnchor> copyAnchors, VoidCallback openStyle)? onDrawingActions;

  /// The bottom style bar changed the selected drawing (colour, width, line style).
  final void Function(DrawingObject d)? onUpdateDrawing;

  /// Called with the price the user tapped on the right price ladder (MT5-style
  /// trade-from-chart).
  final void Function(double price)? onPriceTap;

  /// A draggable level was released at [price] (SL / TP / pending / draft).
  final void Function(ChartLevel level, double price)? onLevelDragEnd;

  /// A tappable level (entry / pending line) was tapped.
  final void Function(ChartLevel level)? onLevelTap;

  /// A tap that hit no line, drawing or axis (the one that opens the round menu). Return true when the tap was
  /// used up closing / collapsing an open order card: it then does NOT also open the round menu; the NEXT
  /// empty tap does.
  final bool Function()? onEmptyTap;

  /// "Auto fit" pressed (the chart has already reset its own view).
  final VoidCallback? onAutoFit;

  /// The user panned near the start of the currently loaded history — fetch
  /// and prepend an older page. Safe to call repeatedly; the caller
  /// (`loadOlderCandles`) de-duplicates in-flight requests itself.
  ///
  /// [visibleBars] is what is on screen (plus whatever a fling is about to cover) and sizes the
  /// batch; [urgent] means less than one screen is buffered, so ask for a small, fast batch first.
  final void Function(int visibleBars, bool urgent)? onNeedOlder;

  /// Non-reactive reads of the history loader's state. While older bars may still arrive the
  /// chart lets the finger / a fling run on into a blank margin instead of hitting a wall, then
  /// eases back if nothing came. (Reading, not watching: no rebuild when they flip.)
  final bool Function()? olderPending;
  final bool Function()? olderExhausted;

  /// Test hook: receives the scroll offset (bars back from the newest) and the candle slot width.
  final ValueNotifier<({double offset, double slot})>? debugViewport;

  /// An older-history page is currently loading, for the left-edge spinner.
  final bool loadingOlder;

  /// MT5's crosshair tool: while on, a tap places the crosshair and a one-finger
  /// drag moves it (instead of panning). Pinch still zooms; order lines still drag.
  final bool crosshairMode;

  /// Identity of the series shown (e.g. the symbol). When it or [tf] changes the
  /// zoom is kept, but the view snaps back to the newest bars with the price range
  /// re-fitted — an offset in bars / a price shift means nothing on another series.
  final Object? viewKey;

  /// MT5-style round chart menu: tapping empty chart space opens it (see
  /// [_CandleChartState.handleSelectOrTrade]); picking a timeframe here fires
  /// this and closes the menu.
  /// A drawing tool was picked on the round menu — the caller arms it for placement.
  final void Function(DrawingType)? onSelectTool;

  /// Round menu's "Indicators" wedge — opens the app's real indicators sheet.
  final VoidCallback? onOpenIndicators;

  /// Round menu's "Objects" wedge — opens the app's real drawing-tools sheet.
  final VoidCallback? onOpenObjects;

  /// When set (the iPhone app), a tap on empty chart calls this instead of opening the round menu,
  /// so the caller can show its own menu. Null on Android and web: the round menu, as before.
  final VoidCallback? onOpenChartMenu;

  /// Desktop terminal: a right-click on empty chart (not on a drawing) opens the caller's context menu at
  /// [globalPosition], as MT5 desktop does. Null elsewhere: a right-click only acts on drawings.
  final void Function(Offset globalPosition)? onContextMenu;

  /// The round menu's Settings (sliders) wedge: opens Chart Settings. No wedge when null.
  final VoidCallback? onOpenSettings;

  /// Round menu's "Duplicate" wedge — opens MT5-style chart-window management
  /// (new window / tile / remove).
  final VoidCallback? onDuplicate;

  @override
  State<CandleChart> createState() => _CandleChartState();
}

/// How far the newest bar can be pushed off the price axis: dragging the chart
/// forward reveals up to this many empty candle-slots of headroom on the right.
/// The default view rests flush (newest bar at the axis, no gap); the margin is
/// only scroll headroom, not a resting offset — so the live forming bar never
/// looks detached from the edge.
const double _kRightPad = 5;

/// How far the user may drag the newest bar in from the right edge, as a share of the visible bars
/// (never a pixel count, so it follows the width and the zoom). The view still OPENS flush at the
/// edge; this only widens how much empty chart a horizontal drag can reveal, so the live bar can be
/// brought to the middle and a little beyond. [_kRightPad] stays the floor for very small views.
const double _kMaxHeadroomFraction = 0.6;

/// Time-axis label size: one step above the price ladder's 9 so "29 Oct 04:22" stays readable on a phone,
/// and still fits the 18px time strip.
double get _kTimeFont => iosGlass ? 12.8 : 12; // MT5 size (was 10)
/// Price-scale labels and the price tags on it, MT5 size (was 9 / 9.5).
double get _kPriceFont => iosGlass ? 13.2 : 13; // iPhone: MT5 iOS digit height (device screenshots), was 13
/// Price-scale labels on iPhone, measured against MT5 iOS on the same phone: the digits are as tall as ours but
/// medium weight and spread out (8 figures ≈ 65 pt wide), so the scale reads larger. Android / web unchanged.
FontWeight get _kPriceWeight => iosGlass ? FontWeight.w600 : FontWeight.normal;
double? get _kPriceSpacing => iosGlass ? 1.5 : null;
/// The coloured price boxes on the axis (live Bid / Ask, positions, pending orders, SL / TP): a little smaller than
/// the axis figures so a box sits neatly on its line.
double get _kTagFont => iosGlass ? 13 : 11.5; // iPhone: MT5 iOS size, same as the price scale

/// The inline text on a trade / order / SL / TP line ("TP, +16.71 USD"): MT5 iOS draws it as large as the price
/// scale, slightly letter-spaced.
double get _kLevelLabelFont => iosGlass ? 13 : 11;
FontWeight get _kLevelLabelWeight => iosGlass ? FontWeight.w500 : FontWeight.w600;
double? get _kLevelLabelSpacing => iosGlass ? 0.5 : null;

/// Laid-out text, reused across frames. The price ladder, time labels and Bid/Ask tags are the same
/// few strings frame after frame while panning (a label stays glued to its bar; the ladder only
/// changes when the visible high/low does), yet each was laid out from scratch on every frame -
/// the largest single cost of a frame at normal zoom. Painters are only ever painted, never
/// mutated, so sharing them is safe.
class _TextCache {
  static final Map<String, TextPainter> _m = {};
  static const int _cap = 1500;

  /// Keep the cache bounded by dropping only the least recently used quarter. The old wholesale
  /// clear() threw away the price ladder, time axis and every other still-live label with the
  /// stale ones, so a chart with many trades (whose P/L labels change constantly) re-laid out
  /// everything in a single frame every few seconds.
  static void _trim() {
    if (_m.length < _cap) return;
    final drop = _m.keys.take(_cap ~/ 4).toList();
    for (final k in drop) {
      _m.remove(k);
    }
  }

  static TextPainter get(String text, double size, Color color, [FontWeight weight = FontWeight.normal, double? spacing]) {
    final key = '$size|${weight.index}|$spacing|${color.toARGB32()}|$text';
    final hit = _m.remove(key);
    if (hit != null) return _m[key] = hit; // re-insert: most recently used goes last
    _trim();
    return _m[key] = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(text: text, style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: color, fontSize: size, fontWeight: weight, letterSpacing: spacing)),
    )..layout();
  }

  /// A laid-out rich-text label, kept while its inputs are unchanged (the key must name every input).
  static TextPainter rich(String key, InlineSpan Function() span, {double? maxWidth}) {
    final k = 'r|${maxWidth?.round()}|$key';
    final hit = _m.remove(k);
    if (hit != null) return _m[k] = hit;
    _trim();
    return _m[k] = TextPainter(textDirection: TextDirection.ltr, text: span())..layout(maxWidth: maxWidth ?? double.infinity);
  }

  /// Width only (the axis-width probe): colour does not affect it.
  static double width(String text, double size, FontWeight weight, [double? spacing]) => get(text, size, const Color(0xFF000000), weight, spacing).width;
}

/// Which axis a single-finger drag that started on an axis strip is zooming.
enum _AxisDrag { price, time }

class _CandleChartState extends State<CandleChart> with SingleTickerProviderStateMixin {
  /// iPhone light theme with no user-picked background: MT5 iOS paints the chart pure white.
  bool _iosWhite(BuildContext context) => iosGlass && Theme.of(context).brightness == Brightness.light;

  double _perScreen = 80; // visible candle count (zoom)
  // Candles scrolled back from the latest. 0 = newest bar flush at the axis
  // (default); negative = dragged forward into the right-margin headroom.
  double _rightOffset = 0;

  /// Empty slots the newest bar may be dragged in from the right edge at the current zoom.
  double _headroomSlots = _kRightPad;
  double _lastScale = 1.0;
  double _chartW = 1;

  // ── Continuous pan / fling ──────────────────────────────────────────────────────────────
  // One controller drives both the fling after a swipe and the ease-back from the blank margin.
  late final AnimationController _motion = AnimationController.unbounded(vsync: this)
    ..addListener(_onMotionTick)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed || s == AnimationStatus.dismissed) {
        _flinging = false;
        _settleSoon();
      }
    });
  Timer? _settleTimer;
  double _slotPx = 1; // candle slot width, refreshed every build; converts finger px <-> bars
  int _total = 0; // candle count at the last build, for clamps outside build()
  double _panCarryX = 0, _panCarryY = 0; // finger travel the gesture slop swallowed, to catch up on
  bool _panning = false, _gestureZoomed = false, _tapStoppedFling = false, _flinging = false;
  bool _prefetchQueued = false;
  bool _panCarryPending = false;
  int _lastPointerCount = 0;

  /// Fingers currently on the chart, and whether a two-finger pinch is under way. When one finger of a pinch
  /// lifts, Flutter ends the pinch and starts a NEW one-finger gesture with the finger that is left: treating
  /// that as a pan slid the chart (and could start a fling) after the zoom. Until every finger is up, that
  /// left-over finger is ignored.
  int _pointers = 0;
  bool _pinchHold = false;

  /// iPhone step zoom: the pinch scale at the last step taken, and whether the zoom was snapped to a step yet.
  double _stepBaseScale = 1.0;

  /// iPhone (MT5 iOS): the price scale is held still while two fingers pinch, so the chart does not jump up and
  /// down at every step; once the fingers lift it glides to fit the visible candles ([_releaseFrom] -> fit).
  ({double hi, double lo})? _pinchRange;
  ({double hi, double lo})? _shownRange;
  ({double hi, double lo})? _releaseFrom;
  double _releaseT = 1;
  Timer? _releaseTimer;

  ({double hi, double lo}) _blendRange(({double hi, double lo}) fit) {
    final from = _releaseFrom;
    if (from == null) return fit;
    final k = Curves.easeOutCubic.transform(_releaseT.clamp(0.0, 1.0));
    return (hi: from.hi + (fit.hi - from.hi) * k, lo: from.lo + (fit.lo - from.lo) * k);
  }

  void _holdRangeForPinch() {
    if (!appIsIos || _pinchRange != null) return;
    _releaseTimer?.cancel();
    _releaseFrom = null;
    _pinchRange = _shownRange;
  }

  void _releasePinchRange() {
    final held = _pinchRange;
    if (held == null || !mounted) return;
    _pinchRange = null;
    _releaseFrom = held;
    _releaseT = 0;
    _releaseTimer?.cancel();
    _releaseTimer = Timer.periodic(const Duration(milliseconds: 16), (t) {
      if (!mounted) return t.cancel();
      setState(() {
        _releaseT += 16 / 260;
        if (_releaseT >= 1) {
          _releaseFrom = null;
          t.cancel();
        }
      });
    });
  }
  bool _iosZoomSnapped = false;
  double _flingTarget = 0;

  // Finger travel before a scale gesture is recognised is not reported (Flutter hands over only the
  // per-event delta once it starts), so a stock detector makes the chart lag the finger by the slop.
  // A smaller slop (8 px -> pan starts after 16) plus the catch-up above keeps it 1:1.
  static const DeviceGestureSettings _chartGesture = DeviceGestureSettings(touchSlop: 8);

  /// Furthest the view may scroll back: the oldest loaded bar at the left edge...
  double get _hardMax => math.max(0.0, _total - _perScreen);

  /// ...or, while older history may still arrive, up to ~one screen of blank margin past it so the
  /// movement never hits a wall.
  double get _softMax {
    final more = widget.onNeedOlder != null && !(widget.olderExhausted?.call() ?? false);
    return _hardMax + (more ? _perScreen * 0.85 : 0);
  }

  double _clampOffset(double v) => v.clamp(-_headroomSlots, _softMax).toDouble();

  void _onMotionTick() {
    final v = _motion.value;
    final c = _clampOffset(v);
    setState(() => _rightOffset = c);
    if (c != v) {
      // Ran into the live edge or the end of the margin.
      _motion.stop();
      _flinging = false;
      _settleSoon();
    }
  }

  void _stopMotion() {
    if (_motion.isAnimating) _motion.stop();
    _flinging = false;
    _settleTimer?.cancel();
  }

  void _startFling(double vxPx) {
    final slot = _slotPx;
    if (slot <= 0) return;
    final vPx = vxPx.clamp(-9000.0, 9000.0);
    if (vPx.abs() < 120) return;
    final sim = FrictionSimulation(0.135, _rightOffset, vPx / slot, tolerance: const Tolerance(velocity: 0.02, distance: 0.001));
    _flingTarget = sim.finalX;
    _flinging = true;
    _motion.animateWith(sim);
  }

  /// If the view is parked in the blank margin, wait for the older bars that are on their way
  /// (they fill it in place) and ease back to the real edge only if none arrive.
  void _settleSoon() {
    _settleTimer?.cancel();
    if (!mounted || _rightOffset <= _hardMax + 0.001) return;
    var waited = 0;
    _settleTimer = Timer.periodic(const Duration(milliseconds: 100), (t) {
      waited += 100;
      if (!mounted || _rightOffset <= _hardMax + 0.001) {
        t.cancel();
        return;
      }
      final pending = widget.olderPending?.call() ?? false;
      final exhausted = widget.olderExhausted?.call() ?? false;
      if (exhausted || (!pending && waited >= 600) || waited >= 5000) {
        t.cancel();
        _motion.value = _rightOffset;
        _motion.animateTo(_hardMax, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);
      }
    });
  }

  double _oscFraction = 0.32; // share of chart height taken by the osc region
  bool _oscCollapsed = false;

  // Drawing selection + drag. During a drag the moved anchor is held locally
  // (_dragAnchor) so only this widget repaints; the provider is updated once on
  // release, avoiding a full screen rebuild (indicator recompute) per frame.
  String? _selectedDrawingId;
  int? _dragAnchorIndex;

  /// A drawing is being placed: select it as soon as it arrives, so its style bar shows (MT5).
  bool _selectNewDrawing = false;

  /// This long-press landed on a drawing (opened its actions), so it is not a crosshair.
  bool _longPressOnDrawing = false;

  /// The drawing whose style bar is open: only after the long-press popup's Style (MT5), never on its own.
  String? _styleBarId;
  DrawingAnchor? _dragAnchor;

  /// The true touch-down point. A scale gesture only reports its start after the finger has moved past
  /// the touch slop, so drag-to-create / drag-to-move begin from THIS, not from the first scale update.
  Offset? _downPos;

  /// Live anchors while a multi-point tool is being drag-created (null otherwise).
  List<DrawingAnchor>? _createAnchors;
  Offset? _createFromPx;
  Offset? _createToPx;

  /// Live anchors while an existing drawing is being dragged as a whole (null otherwise).
  String? _moveId;
  List<DrawingAnchor>? _moveAnchors;
  Offset? _moveStartPx;
  List<Offset>? _moveOrigPx;

  Offset? _cross; // crosshair local position (null = off)

  // MT5-style round chart menu: tap empty chart space to open, tap anywhere
  // (a wedge, or empty space) to act/close — see [RadialChartMenu].
  bool _radialOpen = false;

  /// True for a moment after the round menu closes. A tap landing in that window is the tail of the
  /// menu interaction itself (the tap that picked a tool / dismissed it), not a new chart tap, so it
  /// must neither place a drawing point nor reopen the menu.
  bool _justClosedRadial = false;
  Timer? _radialGuard;
  static const Duration _kMenuTapGuard = Duration(milliseconds: 300);

  void _closeRadial() {
    _justClosedRadial = true;
    _radialGuard?.cancel();
    _radialGuard = Timer(_kMenuTapGuard, () => _justClosedRadial = false);
    setState(() => _radialOpen = false);
  }

  // Vertical pan as a fraction of the visible price range (0 = auto-fitted).
  // Together with the horizontal offset this lets the chart be dragged freely in
  // every direction; "Auto fit" / double-tap puts it back.
  double _vShift = 0;

  // Independent vertical/price-axis zoom (1 = auto-fitted). Set only by
  // dragging the right-hand price ladder — see `_AxisDrag.price` below —
  // deliberately never touched by the body pan/pinch gesture, so "zoom the
  // price scale" and "pan the price scale" (`_vShift`) can never fight.
  double _priceZoom = 1;
  Offset? _doubleTapAt; // where the second tap of a double tap went down

  // Which axis (if any) the CURRENT single-finger drag is zooming, decided
  // once in onScaleStart from where the finger went down. Kept separate from
  // `_dragLevelKey`/`_dragAnchorIndex`, which are always checked first, so a
  // drag that starts on a draggable SL/TP/pending line is never reinterpreted
  // as an axis-zoom just because it happens to be near an axis.
  _AxisDrag? _axisDrag;

  // A level being dragged: held locally so only the chart repaints per frame; the
  // owner is told once on release.
  String? _dragLevelKey;
  ChartLevel? _dragLevel;
  double? _dragLevelPrice;

  String _levelKey(ChartLevel l) => '${l.kind.name}:${l.id ?? l.label}';

  double _chartH = 1;

  // Zoom survives the chart being rebuilt from scratch (e.g. a spinner while a
  // not-yet-cached timeframe loads) via the page's storage bucket.
  static const _kZoomKey = 'candle_chart_zoom';

  /// A zoom asked for from outside (see [chartZoomRequests]); applied on the next build, where the bar limits are known.
  double? _pendingZoom;

  void _onZoomRequest() {
    if (!mounted) return;
    setState(() => _pendingZoom = (_pendingZoom ?? 1.0) * chartZoomRequests.value.$2);
  }

  @override
  void initState() {
    super.initState();
    final saved = PageStorage.maybeOf(context)?.readState(context, identifier: _kZoomKey);
    if (saved is double && saved > 0) _perScreen = saved;
    chartZoomRequests.addListener(_onZoomRequest);
    _syncCountdownTimer();
  }

  /// Ticks once a second while "Countdown to bar close" is on, so the time left counts down between quotes.
  Timer? _countdownTimer;

  void _syncCountdownTimer() {
    if (widget.countdown) {
      _countdownTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _countdownTimer?.cancel();
      _countdownTimer = null;
    }
  }

  /// The time left in the forming bar ("04:12", "1:04:12", "2d 03:10"), or null when the last bar on the chart is
  /// not the current one (market closed, feed paused) or the setting is off.
  String? _countdownText() {
    if (!widget.countdown || widget.candles.isEmpty) return null;
    final now = serverNowMs() ~/ 1000;
    final off = serverUtcOffsetSec;
    if (widget.candles.last.t != widget.tf.bucketStart(now, brokerOffsetSec: off)) return null;
    final left = widget.tf.nextBucketStart(now, brokerOffsetSec: off) - now;
    if (left <= 0) return null;
    String two(int v) => v.toString().padLeft(2, '0');
    final d = left ~/ 86400, h = (left % 86400) ~/ 3600, m = (left % 3600) ~/ 60, sec = left % 60;
    if (d > 0) return '${d}d ${two(h)}:${two(m)}';
    if (h > 0) return '$h:${two(m)}:${two(sec)}';
    return '${two(m)}:${two(sec)}';
  }

  // deactivate, not dispose: ancestors (the storage bucket) can still be looked up here.
  @override
  void deactivate() {
    PageStorage.maybeOf(context)?.writeState(context, _perScreen, identifier: _kZoomKey);
    super.deactivate();
  }

  @override
  void dispose() {
    chartZoomRequests.removeListener(_onZoomRequest);
    _countdownTimer?.cancel();
    _settleTimer?.cancel();
    _releaseTimer?.cancel();
    _motion.dispose();
    _radialGuard?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CandleChart old) {
    super.didUpdateWidget(old);
    if (old.countdown != widget.countdown) _syncCountdownTimer();
    // Auto-scale: any vertical shift made while Free chart movement was on is dropped, the scale fits the bars again.
    if (!widget.freeMovement && _vShift != 0) _vShift = 0;
    if (old.tf != widget.tf || old.viewKey != widget.viewKey) {
      _rightOffset = 0;
      _vShift = 0;
      _priceZoom = 1;
      _cross = widget.crosshairMode ? _cross : null;
      _selectedDrawingId = null;
      _dragLevelKey = null;
      _dragLevel = null;
      _dragLevelPrice = null;
      _dragAnchorIndex = null;
      _dragAnchor = null;
      _createAnchors = null;
      _moveAnchors = null;
      _moveId = null;
      _radialOpen = false;
    }
    if (old.tf == widget.tf &&
        old.viewKey == widget.viewKey &&
        _rightOffset > 0 &&
        old.candles.isNotEmpty &&
        widget.candles.isNotEmpty) {
      // MT5: when scrolled back, a newly formed bar must not drag the view along - the bars you are
      // looking at stay where they are. (At the live edge the view keeps following the newest bar.)
      final oldLast = old.candles.last.t;
      var added = 0;
      for (var i = widget.candles.length - 1; i >= 0 && widget.candles[i].t > oldLast; i--) {
        added++;
      }
      if (added > 0) _rightOffset += added;
    }
    if (_selectNewDrawing && widget.drawings.length > old.drawings.length) {
      final before = {for (final d in old.drawings) d.id};
      for (final d in widget.drawings) {
        if (!before.contains(d.id)) {
          _selectedDrawingId = d.id;
          _styleBarId = d.id; // a just-placed drawing opens its style bar once (MT5)
          _selectNewDrawing = false;
          break;
        }
      }
    }
    if (widget.activeTool != null && old.activeTool != widget.activeTool) _selectNewDrawing = true;
    if (_selectedDrawingId != null && !widget.drawings.any((d) => d.id == _selectedDrawingId)) {
      _selectedDrawingId = null; // deleted, or hidden on this timeframe
    }
    if (old.crosshairMode != widget.crosshairMode) {
      // On: start in the middle of the price pane (MT5); off: remove it.
      _cross = widget.crosshairMode ? Offset(_chartW / 2, _chartH / 2) : null;
    }
  }

  void _resetView() => setState(() {
        _stopMotion();
        _perScreen = 60;
        _rightOffset = 0;
        _vShift = 0;
        _priceZoom = 1;
        if (!widget.crosshairMode) _cross = null;
      });


  /// Right price-ladder width, sized to what it will actually display: the
  /// widest ladder tick (hi/lo of the visible range) and the widest live
  /// Bid/Ask tag, both at this symbol's real digit count — never a fixed
  /// constant, so a 2-digit symbol (e.g. gold) doesn't carry the same margin
  /// as a 5-digit one (e.g. a forex pair), and the axis never clips either way.
  double _computeAxisWidth(double hi, double lo, int digits, double? bid, double? ask) {
    double widthFor(String text, double fontSize, FontWeight weight, [double? spacing]) => _TextCache.width(text, fontSize, weight, spacing);

    var ladder = 0.0;
    for (final p in [hi, lo]) {
      ladder = math.max(ladder, widthFor(p.toStringAsFixed(digits), _kPriceFont, _kPriceWeight, _kPriceSpacing));
    }
    var tag = 0.0;
    for (final p in [bid, ask]) {
      if (p == null) continue;
      tag = math.max(tag, widthFor(p.toStringAsFixed(digits), _kPriceFont, appW800));
    }
    // Ladder labels sit past an 8px gap from the axis line; tags sit in a
    // rounded pill with ~5px of padding each side — see the painter's `_tag`
    // and the ladder-label loop below.
    return math.max(ladder + 12, tag + 10).clamp(40.0, 110.0);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.candles.length;
    if (total == 0) return const SizedBox.shrink();

    final oscs = _oscCollapsed ? const <ComputedIndicator>[] : widget.oscillators;

    return LayoutBuilder(builder: (_, c) {
      _chartH = c.maxHeight.isFinite ? c.maxHeight : 1;
      // Guard the zoom bounds when there are very few candles (e.g. history is
      // still rebuilding): the lower bound must never exceed the upper bound.
      // iPhone: the widest step (kIosZoomSlots.last) sets how few bars fit; elsewhere the old floor.
      final minPer = math.min(
          appIsIos && _chartW > 1 ? _chartW / kIosZoomSlots.last : kMinBarsOnScreen, total.toDouble());
      final maxPer = c.maxWidth.isFinite
          ? math.max(minPer, math.min(total.toDouble(), c.maxWidth / kMinSlotW))
          : total.toDouble();
      final askedZoom = _pendingZoom;
      if (askedZoom != null) {
        _pendingZoom = null;
        _perScreen = (_perScreen * askedZoom).clamp(minPer, maxPer);
      }
      if (appIsIos && !_iosZoomSnapped && _chartW > 1) {
        // Start on one of the nine steps (the saved / default zoom is the nearest step).
        _iosZoomSnapped = true;
        _perScreen = (_chartW / kIosZoomSlots[iosZoomIndexFor(_chartW / _perScreen)]).clamp(minPer, maxPer);
      }
      final per = _perScreen.clamp(minPer, maxPer);
      final perI = per.round();
      _total = total;
      // Ichimoku projects its cloud into the future - reserve that many empty slots on the right so
      // the projection is visible (0 when no Ichimoku).
      final futureSlots = widget.overlays.fold<int>(0, (m, o) => math.max(m, o.futureShift));

      // Pixel-continuous layout. `_rightOffset` (bars scrolled back from the newest, fractional) is
      // never rounded: the bars overlapping the viewport are drawn at a fractional pixel shift, so the
      // chart moves exactly as far as the finger did. The window needs no pixel sizes, so it can be
      // chosen before the price axis (which depends on the window) is measured.
      _headroomSlots = math.max(_kRightPad, per * _kMaxHeadroomFraction);
      final off = _rightOffset;
      final start = (total - per - off).floor().clamp(0, total - 1);
      final dataEnd = (total - off + futureSlots).ceil().clamp(start + 1, total);
      final window = widget.candles.sublist(start, dataEnd);
      if (dataEnd == total) window.last = barAtLivePrice(window.last, widget.livePrice, widget.liveBucket);
      final trailingGap = 0;

      // Keep ~3 screens of history buffered to the left of the viewport (scaled by the zoom, not a
      // fixed count) and look ahead by whatever a fling is about to cover, so the oldest loaded bar
      // is never reached: the user just keeps dragging. The loader runs silently in the background.
      final bufferBars = total - per - off;
      final ahead = _flinging ? math.max(0.0, _flingTarget - _rightOffset) : 0.0;
      if (widget.onNeedOlder != null && !_prefetchQueued && bufferBars - ahead < math.max(150, perI * 3)) {
        _prefetchQueued = true;
        final urgent = bufferBars - ahead < perI;
        final want = perI + ahead.round();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _prefetchQueued = false;
          if (mounted) widget.onNeedOlder?.call(want, urgent);
        });
      }
      final overlayExtra = overlayValuesInWindow(widget.overlays, start, dataEnd);
      final shownRange = _pinchRange ?? _blendRange(chartRange(window, widget.levels, extra: overlayExtra, vShift: _vShift, priceZoom: _priceZoom));
      _shownRange = shownRange;

      // Right price-ladder width, measured from the labels it will actually
      // show (not a fixed constant) — a symbol/timeframe with fewer price
      // digits gets a narrower axis and hands the freed width to the candles,
      // instead of every chart reserving the same generous margin regardless
      // of screen size or content (MT5 keeps this strip tight).
      final axisRange = shownRange;
      final axisW = _computeAxisWidth(axisRange.hi, axisRange.lo, widget.digits, widget.livePrice, widget.askPrice);
      _chartW = (c.maxWidth - axisW).clamp(1, double.infinity);
      final slotPx = _chartW / (per + futureSlots);
      _slotPx = slotPx;
      // Where window[0] starts, in px (-slot..0 normally; positive while the blank margin is showing).
      final xShift = (per + off - (total - start)) * slotPx;
      widget.debugViewport?.value = (offset: off, slot: slotPx);

      // Vertical geometry: reserve the osc region from the bottom (above the
      // time axis). Kept in sync with the painter so the resize handle lands on
      // the boundary line.
      final metrics = _paneMetrics(c.maxHeight, oscs.length);

      void handlePriceTap(Offset pos) {
        if (widget.onPriceTap == null || pos.dx < _chartW) return; // axis region only
        // Only the price pane's axis trades; taps on an oscillator pane's axis
        // don't map to a tradeable price.
        if (pos.dy > metrics.priceTop + metrics.priceH) return;
        final r = shownRange;
        final price = r.hi - (pos.dy - metrics.priceTop) / metrics.priceH * (r.hi - r.lo);
        if (price > 0) widget.onPriceTap!(price);
      }

      // Placement mode: a tap on the price pane becomes a drawing anchor. The
      // time snaps to the nearest visible bar; the price is exact.
      void handlePlacementTap(Offset pos) {
        if (widget.onAnchor == null || window.isEmpty) return;
        if (pos.dx < 0 || pos.dx >= _chartW) return;
        if (pos.dy < metrics.priceTop || pos.dy > metrics.priceTop + metrics.priceH) return;
        final r = shownRange;
        var price = r.hi - (pos.dy - metrics.priceTop) / metrics.priceH * (r.hi - r.lo);
        final t = snapTimeAtX(window, pos.dx, xShift, slotPx);
        // Magnet (MT5): a tap close to the bar's open / high / low / close lands exactly on it.
        if (widget.activeTool != DrawingType.verticalLine && (r.hi - r.lo) > 0) {
          for (final k in window) {
            if (k.t != t) continue;
            var best = _kMagnetPx;
            for (final v in [k.o, k.h, k.l, k.c]) {
              final d = ((r.hi - v) / (r.hi - r.lo) * metrics.priceH + metrics.priceTop - pos.dy).abs();
              if (d < best) {
                best = d;
                price = v;
              }
            }
            break;
          }
        }
        widget.onAnchor!(DrawingAnchor(t, price));
      }

      void zoom(double factor) => setState(() {
            _perScreen = (_perScreen * factor).clamp(minPer, maxPer);
            _rightOffset = _clampOffset(_rightOffset);
          });

      // ── Chart-space ↔ pixel mapping for drawing hit-testing / dragging. ──
      final slotB = slotPx;
      final r = shownRange;
      final priceSpan = (r.hi - r.lo) == 0 ? 1.0 : (r.hi - r.lo);
      double pyForPrice(double p) => metrics.priceTop + (r.hi - p) / priceSpan * metrics.priceH;
      double priceAtY(double dy) =>
          r.hi - (dy.clamp(metrics.priceTop, metrics.priceTop + metrics.priceH) - metrics.priceTop) / metrics.priceH * priceSpan;
      double pxForTime(int t) => xForTimeInWindow(window, t, slotB) + xShift;
      int timeAtX(double dx) => snapTimeAtX(window, dx, xShift, slotB);

      // Inverse of [xForTimeInWindow] WITHOUT clamping to the visible bars: interpolates between
      // bars and extrapolates past the edges, so a drawing dragged partly off-screen keeps its shape.
      int timeAtXFree(double dx) {
        final n = window.length;
        if (n < 2) return window.isEmpty ? 0 : window.first.t;
        final f = (dx - xShift) / slotB - 0.5; // fractional bar index
        if (f <= 0) return (window.first.t + f * (window[1].t - window[0].t)).round();
        if (f >= n - 1) return (window.last.t + (f - (n - 1)) * (window[n - 1].t - window[n - 2].t)).round();
        final i = f.floor();
        return (window[i].t + (f - i) * (window[i + 1].t - window[i].t)).round();
      }

      double priceAtYFree(double dy) => r.hi - (dy - metrics.priceTop) / metrics.priceH * priceSpan;

      // A touch point as a drawing anchor: time snapped to the nearest visible bar, price exact —
      // the same rule as a placement tap — clamped into the price pane so a drag may leave it.
      DrawingAnchor? anchorAtPx(Offset pos) {
        if (window.isEmpty) return null;
        final dx = pos.dx.clamp(0.0, _chartW - 0.01).toDouble();
        return DrawingAnchor(timeAtX(dx), priceAtY(pos.dy));
      }

      // MT5 magnet: a point within a few pixels of its bar's open / high / low / close snaps onto that price, so a
      // line drawn by finger touches the high or low exactly. Further away the finger's own price is kept.
      DrawingAnchor magnet(DrawingAnchor a) {
        for (final k in window) {
          if (k.t != a.t) continue;
          final y = pyForPrice(a.price);
          var best = _kMagnetPx;
          double? snapped;
          for (final v in [k.o, k.h, k.l, k.c]) {
            final d = (pyForPrice(v) - y).abs();
            if (d < best) {
              best = d;
              snapped = v;
            }
          }
          return snapped == null ? a : DrawingAnchor(a.t, snapped);
        }
        return a;
      }

      DrawingObject? selected() {
        for (final d in widget.drawings) {
          if (d.id == _selectedDrawingId) return d;
        }
        return null;
      }

      double distToSeg(Offset p, Offset a, Offset b) {
        final ab = b - a, ap = p - a;
        final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
        final t = len2 == 0 ? 0.0 : ((ap.dx * ab.dx + ap.dy * ab.dy) / len2).clamp(0.0, 1.0);
        return (p - (a + ab * t)).distance;
      }

      bool inPricePane(Offset p) =>
          p.dx >= 0 && p.dx < _chartW && p.dy >= metrics.priceTop && p.dy <= metrics.priceTop + metrics.priceH;

      bool hitDrawing(DrawingObject d, Offset p) {
        if (!inPricePane(p)) return false;
        switch (d.type) {
          case DrawingType.horizontalLine:
            return (p.dy - pyForPrice(d.anchors.first.price)).abs() < 8;
          case DrawingType.verticalLine:
            return (p.dx - pxForTime(d.anchors.first.t)).abs() < 8;
          case DrawingType.trendline:
          case DrawingType.arrow:
            return distToSeg(p, Offset(pxForTime(d.anchors[0].t), pyForPrice(d.anchors[0].price)),
                    Offset(pxForTime(d.anchors[1].t), pyForPrice(d.anchors[1].price))) <
                9;
          case DrawingType.ray:
            final ra = Offset(pxForTime(d.anchors[0].t), pyForPrice(d.anchors[0].price));
            final rb = Offset(pxForTime(d.anchors[1].t), pyForPrice(d.anchors[1].price));
            final dir = rb - ra;
            final far = dir.distance == 0 ? rb : ra + dir / dir.distance * 4000;
            return distToSeg(p, ra, far) < 9;
          case DrawingType.rectangle:
          case DrawingType.ellipse:
            final a0 = Offset(pxForTime(d.anchors[0].t), pyForPrice(d.anchors[0].price));
            final b0 = Offset(pxForTime(d.anchors[1].t), pyForPrice(d.anchors[1].price));
            return Rect.fromPoints(a0, b0).inflate(8).contains(p);
          case DrawingType.fibRetracement:
            final a = d.anchors[0], b = d.anchors[1];
            if (p.dx < math.min(pxForTime(a.t), pxForTime(b.t)) - 4) return false;
            for (final lv in kFibLevels) {
              if ((p.dy - pyForPrice(a.price + lv * (b.price - a.price))).abs() < 7) return true;
            }
            return false;
          default:
            if (d.type.isSign || d.type == DrawingType.text) {
              final o = Offset(pxForTime(d.anchors.first.t), pyForPrice(d.anchors.first.price));
              final w = d.type == DrawingType.text ? math.max(24.0, (d.text ?? '').length * 7.5) : 22.0;
              return Rect.fromLTWH(o.dx - (d.type == DrawingType.text ? 6 : w / 2), o.dy - 16, w + 12, 30).contains(p);
            }
            final src = (d.type == DrawingType.regressionChannel || d.type == DrawingType.stdDevChannel) && d.anchors.length >= 2
                ? regressionAnchors(widget.candles, d.anchors[0].t, d.anchors[1].t, stdDev: d.type == DrawingType.stdDevChannel)
                : d.anchors;
            final shape = drawingShape(d.type, [for (final a in src) Offset(pxForTime(a.t), pyForPrice(a.price))], _chartW,
                metrics.priceTop, (_) => '');
            if (shape == null) return false;
            for (final (a, b) in shape.segs) {
              if (distToSeg(p, a, b) < 9) return true;
            }
            for (final (c, r, _, _) in shape.arcs) {
              if (((p - c).distance - r).abs() < 8) return true;
            }
            if (shape.fill != null && shape.fill!.contains(p)) return true;
            return false;
        }
      }

      // Which anchor handle (if any) a drag started on, for the selected drawing.
      int? grabAnchor(DrawingObject d, Offset p) {
        if (d.type == DrawingType.horizontalLine) {
          return (p.dy - pyForPrice(d.anchors.first.price)).abs() < 16 ? 0 : null;
        }
        if (d.type == DrawingType.verticalLine) {
          return (p.dx - pxForTime(d.anchors.first.t)).abs() < 16 ? 0 : null;
        }
        for (var i = 0; i < d.anchors.length; i++) {
          if ((p.dx - pxForTime(d.anchors[i].t)).abs() < 22 && (p.dy - pyForPrice(d.anchors[i].price)).abs() < 22) {
            return i;
          }
        }
        return null;
      }

      // Long-press / right-click on a drawing: select it and ask the caller for its actions popup.
      // The Copy position is the drawing moved 3 bars right and 24 px down, so the copy is easy to see.
      bool drawingActionsAt(Offset p) {
        if (widget.onDrawingActions == null || widget.activeTool != null) return false;
        DrawingObject? hit;
        for (final dr in widget.drawings.reversed) {
          if (hitDrawing(dr, p)) {
            hit = dr;
            break;
          }
        }
        if (hit == null) return false;
        final h = hit;
        final copy = [
          for (final a in h.anchors)
            DrawingAnchor(
              h.type == DrawingType.horizontalLine ? a.t : timeAtXFree(pxForTime(a.t) + slotB * 3),
              h.type == DrawingType.verticalLine ? a.price : priceAtYFree(pyForPrice(a.price) + 24),
            ),
        ];
        setState(() {
          _selectedDrawingId = h.id;
          _styleBarId = null;
          _cross = widget.crosshairMode ? _cross : null;
        });
        widget.onDrawingActions!(h, copy, () {
          if (mounted) setState(() => _styleBarId = h.id);
        });
        return true;
      }

      // Nearest interactive level under the touch. The visible line is thin; the
      // touch target is [kHitSlop] each side so it is easy to catch on a phone.
      ChartLevel? levelAt(Offset p, {required bool drag}) {
        if (!inPricePane(p) && !(p.dx >= _chartW - 44 && p.dx <= _chartW + 60 && p.dy >= metrics.priceTop && p.dy <= metrics.priceTop + metrics.priceH)) {
          return null;
        }
        ChartLevel? best;
        var bestD = kHitSlop + 1.0;
        for (final l in widget.levels) {
          if (l.price <= 0 || !(drag ? l.draggable : (l.tappable || l.draggable))) continue;
          final ly = pyForPrice(l.price);
          if (ly < metrics.priceTop || ly > metrics.priceTop + metrics.priceH) continue; // off-screen line
          final d = (p.dy - ly).abs();
          if (d < bestD) {
            bestD = d;
            best = l;
          }
        }
        return best;
      }

      // A tap on a trade-history marker (Chart Settings > Trade history): the entry or the exit arrow of a closed trade.
      // Uses the same time / price mapping as the painter, so what is tapped is what is drawn.
      (ChartTrade, bool)? tradeAt(Offset p) {
        if (widget.trades.isEmpty || widget.onTradeTap == null || !inPricePane(p)) return null;
        ChartTrade? best;
        var bestExit = false;
        var bestD = 24.0;
        final seenEntry = <String>{};
        for (final t in widget.trades) {
          final ex = xForTradeTime(window, t.openTime, slotB) + xShift;
          final xx = xForTradeTime(window, t.closeTime, slotB) + xShift;
          if (seenEntry.add(t.positionId)) {
            // The arrow body sits ~8 px away from the price it points at (below a BUY arrow, above a SELL one).
            final dEntry = (p - Offset(ex, pyForPrice(t.openPrice) + (t.isBuy ? 8 : -8))).distance;
            if (dEntry < bestD) {
              bestD = dEntry;
              best = t;
              bestExit = false;
            }
          }
          final dExit = (p - Offset(xx, pyForPrice(t.closePrice) + (t.isBuy ? -8 : 8))).distance;
          if (dExit < bestD) {
            bestD = dExit;
            best = t;
            bestExit = true;
          }
        }
        return best == null ? null : (best, bestExit);
      }

      void handleSelectOrTrade(Offset pos) {
        final lv = levelAt(pos, drag: false);
        if (lv != null && lv.tappable) {
          widget.onLevelTap?.call(lv);
          return;
        }
        final th = tradeAt(pos);
        if (th != null) {
          widget.onTradeTap!(th.$1, th.$2);
          return;
        }
        if (pos.dx >= _chartW) {
          handlePriceTap(pos);
          return;
        }
        String? hit;
        for (final d in widget.drawings) {
          if (hitDrawing(d, pos)) {
            hit = d.id;
            break;
          }
        }
        if (hit != null) {
          if (hit != _selectedDrawingId) {
            setState(() {
              _selectedDrawingId = hit;
              _styleBarId = null;
            });
          }
          return;
        }
        if (_selectedDrawingId != null) {
          // First tap off a selected drawing just deselects it (MT5-style);
          // the round menu opens on the next, now-empty tap.
          setState(() {
            _selectedDrawingId = null;
            _styleBarId = null;
          });
          return;
        }
        if (widget.onEmptyTap?.call() == true) return; // this tap only closed the order card
        if (widget.onOpenChartMenu != null) {
          widget.onOpenChartMenu!();
          return;
        }
        setState(() => _radialOpen = true);
      }

      return Stack(children: [
        MediaQuery(
          data: MediaQuery.of(context).copyWith(gestureSettings: _chartGesture),
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // iPhone: measure the pinch from finger-down, so the first ~18 px the recogniser needs before it starts
          // still count towards the zoom (otherwise a step needs a long spread). Pan already catches up its slop.
          dragStartBehavior: appIsIos ? DragStartBehavior.down : DragStartBehavior.start,
          onTapUp: (d) {
            if (_tapStoppedFling) {
              // This touch only stopped a coasting chart (MT5): it is not a chart tap.
              _tapStoppedFling = false;
              return;
            }
            if (_justClosedRadial) return; // tail of the menu tap, not a chart tap
            if (widget.activeTool != null) return handlePlacementTap(d.localPosition);
            if (widget.crosshairMode) {
              final lv = levelAt(d.localPosition, drag: false);
              if (lv != null && lv.tappable) {
                widget.onLevelTap?.call(lv);
              } else {
                setState(() => _cross = d.localPosition);
              }
              return;
            }
            handleSelectOrTrade(d.localPosition);
          },
          onScaleStart: (d) {
            _lastScale = 1.0;
            _stepBaseScale = 1.0;
            _stopMotion();
            _tapStoppedFling = false;
            _panning = false;
            _gestureZoomed = false;
            // The slop distance the finger covered before this callback fired - caught up in the first
            // few pan frames (see _chartGesture).
            _panCarryX = 0;
            _panCarryY = 0;
            _panCarryPending = _downPos != null && d.pointerCount == 1;
            _dragAnchorIndex = null;
            _dragAnchor = null;
            _axisDrag = null;
            _createAnchors = null;
            _moveAnchors = null;
            _moveId = null;
            if (_pinchHold && d.pointerCount < 2) {
              _panCarryPending = false;
              return; // the finger left over after a pinch: not a pan, not a grab
            }
            // MT5-style creation: with a multi-point tool armed, ONE touch-drag-release draws it. The
            // gesture starts where the finger first touched; the drag is never a pan. One-point tools
            // (H-Line / V-Line) keep their tap, and a two-finger gesture still pinches / zooms.
            final armed = widget.activeTool;
            if (armed != null && d.pointerCount == 1 && armed.anchorCount >= 2 && widget.onCreateDrawing != null) {
              final from = _downPos ?? d.localFocalPoint;
              final a0 = _justClosedRadial ? null : anchorAtPx(from);
              final a = a0 == null ? null : magnet(a0);
              if (a != null) {
                setState(() {
                  _createAnchors = [a, a];
                  _createFromPx = from;
                  _createToPx = from;
                });
              }
              return;
            }
            // Grab a draggable order level (SL / TP / pending) instead of panning.
            // This is checked FIRST and unconditionally, exactly as before — the new
            // axis-zoom strips below only ever apply when this found nothing to grab,
            // so a line sitting near an axis is still always grabbed, never zoomed.
            if (widget.activeTool == null && d.pointerCount == 1) {
              final lv = levelAt(d.localFocalPoint, drag: true);
              if (lv != null) {
                setState(() {
                  _dragLevelKey = _levelKey(lv);
                  _dragLevel = lv;
                  _dragLevelPrice = lv.price;
                });
                return;
              }
            }
            // Grab an anchor of the selected drawing to drag it (instead of panning).
            if (widget.activeTool == null) {
              final sel = selected();
              if (sel != null) {
                // From the true touch-down point (the focal point reported here is already past the slop).
                final gi = grabAnchor(sel, _downPos ?? d.localFocalPoint);
                if (gi != null) {
                  setState(() {
                    _dragAnchorIndex = gi;
                    _dragAnchor = sel.anchors[gi];
                  });
                  return;
                }
              }
            }
            // Grab an existing drawing by its body: select it and drag it as a whole (MT5: touch the
            // object, then drag). Order / SL / TP lines were checked above and win; a selected
            // drawing's own handles were checked just before this.
            if (widget.activeTool == null && d.pointerCount == 1) {
              final from = _downPos ?? d.localFocalPoint;
              DrawingObject? hit;
              final sel0 = selected();
              if (sel0 != null && hitDrawing(sel0, from)) {
                hit = sel0;
              } else {
                for (final dr in widget.drawings.reversed) {
                  if (hitDrawing(dr, from)) {
                    hit = dr;
                    break;
                  }
                }
              }
              if (hit != null && !_justClosedRadial) {
                final g = hit;
                setState(() {
                  _selectedDrawingId = g.id;
                  _moveId = g.id;
                  _moveAnchors = g.anchors;
                  _moveStartPx = from;
                  _moveOrigPx = [for (final a in g.anchors) Offset(pxForTime(a.t), pyForPrice(a.price))];
                });
                return;
              }
            }
            // A single finger starting ON the right-hand price ladder zooms the
            // price axis vertically (MT5-style "drag the axis to rescale"),
            // distinct from a body drag (which shifts, see onScaleUpdate).
            if (widget.activeTool == null &&
                d.pointerCount == 1 &&
                d.localFocalPoint.dx >= _chartW &&
                d.localFocalPoint.dy >= metrics.priceTop &&
                d.localFocalPoint.dy <= metrics.priceTop + metrics.priceH) {
              setState(() => _axisDrag = _AxisDrag.price);
              return;
            }
            // A single finger starting on the bottom time axis zooms time
            // horizontally, same idea, the other axis.
            if (widget.activeTool == null &&
                d.pointerCount == 1 &&
                d.localFocalPoint.dy >= c.maxHeight - _CandlePainter.timeAxisH) {
              setState(() => _axisDrag = _AxisDrag.time);
              return;
            }
          },
          onScaleUpdate: (d) {
            if (d.pointerCount >= 2) {
              _pinchHold = true;
              _holdRangeForPinch();
            } else if (_pinchHold) {
              return; // the finger left over after a pinch: the zoom is done, nothing moves
            }
            if (_createAnchors != null) {
              final a0 = anchorAtPx(d.localFocalPoint);
              final a = a0 == null ? null : magnet(a0);
              final tool = widget.activeTool;
              if (a != null) {
                // Tools with more than two points get the rest placed from this drag (MT5 does the same).
                final from = _createFromPx;
                final extra = tool == null || from == null || tool.anchorCount <= 2
                    ? const <Offset>[]
                    : seedAnchorPixels(tool, from, d.localFocalPoint).skip(2);
                setState(() {
                  _createAnchors = [
                    _createAnchors!.first,
                    a,
                    for (final o in extra) DrawingAnchor(timeAtXFree(o.dx), priceAtYFree(o.dy)),
                  ];
                  _createToPx = d.localFocalPoint;
                });
              }
              return;
            }
            if (_moveAnchors != null && _moveId != null) {
              final sel = selected();
              final start = _moveStartPx, orig = _moveOrigPx;
              if (sel == null || start == null || orig == null) return;
              final delta = d.localFocalPoint - start;
              setState(() {
                _moveAnchors = [
                  for (var i = 0; i < orig.length; i++)
                    DrawingAnchor(
                      // A horizontal line slides only in price, a vertical line only in time.
                      sel.type == DrawingType.horizontalLine ? sel.anchors[i].t : timeAtXFree(orig[i].dx + delta.dx),
                      sel.type == DrawingType.verticalLine ? sel.anchors[i].price : priceAtYFree(orig[i].dy + delta.dy),
                    ),
                ];
              });
              return;
            }
            if (_dragLevelKey != null) {
              final py = priceAtY(d.localFocalPoint.dy);
              setState(() => _dragLevelPrice = py > 0 ? py : _dragLevelPrice);
              return;
            }
            // Dragging a drawing anchor: update the local copy only (smooth; the
            // provider is written once on release).
            if (_dragAnchorIndex != null) {
              final sel = selected();
              if (sel == null) return;
              final p = d.localFocalPoint;
              // A horizontal line slides only in price, a vertical line only in time.
              final t = sel.type == DrawingType.horizontalLine ? sel.anchors.first.t : timeAtX(p.dx);
              final pr = sel.type == DrawingType.verticalLine ? sel.anchors.first.price : priceAtY(p.dy);
              final free = DrawingAnchor(t, pr);
              final snapOk = sel.type != DrawingType.horizontalLine && !sel.type.timeOnly;
              setState(() => _dragAnchor = snapOk ? magnet(free) : free);
              return;
            }
            if (_axisDrag == _AxisDrag.price) {
              // Drag up = zoom in (compress the range); drag down = zoom out.
              setState(() {
                final factor = 1 + d.focalPointDelta.dy * 0.0045;
                _priceZoom = (_priceZoom * factor).clamp(0.3, 4.0);
              });
              return;
            }
            if (_axisDrag == _AxisDrag.time) {
              // Drag left = more candles visible (zoom out); drag right = zoom in.
              setState(() {
                final factor = 1 - d.focalPointDelta.dx * 0.006;
                _perScreen = (_perScreen * factor).clamp(minPer, maxPer);
                _rightOffset = _clampOffset(_rightOffset);
              });
              return;
            }
            // Crosshair tool: one finger moves the crosshair rather than the chart.
            if (widget.crosshairMode && d.pointerCount == 1) {
              setState(() => _cross = d.localFocalPoint);
              return;
            }
            setState(() {
              final s = d.scale / _lastScale;
              _lastScale = d.scale;
              final perBefore = _perScreen.clamp(minPer, maxPer);
              var zoomChanged = false;
              if (appIsIos && d.pointerCount >= 2) {
                // MT5 iOS: the zoom moves in whole steps. Each further 12% spread or pinch takes one step.
                final rel = d.scale / _stepBaseScale;
                if (rel >= kIosZoomStepScale || rel <= 1 / kIosZoomStepScale) {
                  final from = iosZoomIndexFor(_chartW / perBefore);
                  final to = (from + (rel > 1 ? 1 : -1)).clamp(0, kIosZoomSlots.length - 1);
                  _stepBaseScale = d.scale;
                  if (to != from) {
                    _perScreen = (_chartW / kIosZoomSlots[to]).clamp(minPer, maxPer);
                    zoomChanged = _perScreen != perBefore;
                    // A very light tap of the phone on every step (iOS selection haptic).
                    if (zoomChanged) HapticFeedback.selectionClick();
                  }
                }
              } else if ((s - 1).abs() > 0.001) {
                _perScreen = (_perScreen / s).clamp(minPer, maxPer);
                zoomChanged = true;
              }
              if (zoomChanged) {
                if (d.pointerCount >= 2) {
                  // Keep the candle under the fingers under the fingers: only the bars to the RIGHT of the
                  // focal point may change, in proportion to their share of the plot. (A focal point at the right
                  // edge leaves the offset alone, which is the old newest-bar-anchored zoom.)
                  // iPhone (MT5 iOS): the zoom keeps the right edge (newest bar) still, so the chart never slides
                  // sideways under the fingers.
                  final fx = appIsIos ? 1.0 : (d.localFocalPoint.dx / _chartW).clamp(0.0, 1.0);
                  _rightOffset += (perBefore - _perScreen) * (1 - fx);
                }
                _gestureZoomed = true;
              }
              _panning = true;
              _lastPointerCount = d.pointerCount;
              var dx = d.focalPointDelta.dx, dy = d.focalPointDelta.dy;
              if (_panCarryPending) {
                // Flutter reports only the recognising event's own delta; everything the finger covered
                // since touch-down before that event is the distance to catch up on.
                _panCarryPending = false;
                final down = _downPos;
                if (down != null && d.pointerCount == 1) {
                  _panCarryX = (d.localFocalPoint.dx - down.dx) - dx;
                  _panCarryY = (d.localFocalPoint.dy - down.dy) - dy;
                }
              }
              if (_panCarryX.abs() > 0.5) {
                final step = _panCarryX * 0.4;
                dx += step;
                _panCarryX -= step;
              } else {
                dx += _panCarryX;
                _panCarryX = 0;
              }
              if (_panCarryY.abs() > 0.5) {
                final step = _panCarryY * 0.4;
                dy += step;
                _panCarryY -= step;
              } else {
                dy += _panCarryY;
                _panCarryY = 0;
              }
              // 1:1 with the finger, in whole pixels (fractional bars); no rounding anywhere.
              // iPhone: a two-finger pinch only zooms; finger wobble must not pan the chart.
              if (!(appIsIos && d.pointerCount >= 2)) _rightOffset = _clampOffset(_rightOffset + dx / _slotPx);
              // Free vertical movement too (single-finger drag), bounded so the
              // candles can never be pushed completely out of view.
              if (widget.freeMovement && d.pointerCount == 1 && metrics.priceH > 0) {
                _vShift = (_vShift + dy / metrics.priceH).clamp(-1.5, 1.5);
              }
              if (_cross != null) _cross = _cross!.translate(d.focalPointDelta.dx, d.focalPointDelta.dy);
            });
          },
          onScaleEnd: (e) {
            if (e.pointerCount == 0) {
              _pinchHold = false;
              _releasePinchRange();
            }
            final wasPan = _panning;
            final zoomed = _gestureZoomed;
            _panning = false;
            _gestureZoomed = false;
            if (wasPan && !zoomed && _lastPointerCount == 1) _startFling(e.velocity.pixelsPerSecond.dx);
            _settleSoon();
            if (_createAnchors != null) {
              final pts = _createAnchors!;
              final tool = widget.activeTool;
              final from = _createFromPx, to = _createToPx;
              setState(() {
                _createAnchors = null;
                _createFromPx = null;
                _createToPx = null;
              });
              // A drag that went (almost) nowhere is not a drawing: keep the tool armed.
              final dragged = from != null && to != null && (to - from).distance >= 6;
              if (tool != null && dragged && pts.length >= 2 && (pts[0].t != pts[1].t || pts[0].price != pts[1].price)) {
                // The finger may lift before the first move event of a many-point tool: fill the rest in now.
                var full = pts;
                if (pts.length < tool.anchorCount) {
                  full = [
                    pts[0],
                    pts[1],
                    for (final o in seedAnchorPixels(tool, from, to).skip(2)) DrawingAnchor(timeAtXFree(o.dx), priceAtYFree(o.dy)),
                  ];
                }
                widget.onCreateDrawing?.call(tool, full);
              }
              return;
            }
            if (_moveAnchors != null && _moveId != null) {
              final id = _moveId!, pts = _moveAnchors!;
              setState(() {
                _moveId = null;
                _moveAnchors = null;
                _moveStartPx = null;
                _moveOrigPx = null;
              });
              widget.onMoveDrawing?.call(id, pts);
              return;
            }
            if (_axisDrag != null) {
              setState(() => _axisDrag = null);
              return;
            }
            if (_dragLevelKey != null) {
              final lv = _dragLevel, pr = _dragLevelPrice;
              setState(() {
                _dragLevelKey = null;
                _dragLevel = null;
                _dragLevelPrice = null;
              });
              if (lv != null && pr != null) widget.onLevelDragEnd?.call(lv, pr);
              return;
            }
            if (_dragAnchorIndex != null && _dragAnchor != null) {
              widget.onMoveAnchor?.call(_selectedDrawingId!, _dragAnchorIndex!, _dragAnchor!);
            }
            if (_dragAnchorIndex != null) {
              setState(() {
                _dragAnchorIndex = null;
                _dragAnchor = null;
              });
            }
          },
          onLongPressStart: (d) {
            if (drawingActionsAt(d.localPosition)) {
              _longPressOnDrawing = true;
              return;
            }
            _longPressOnDrawing = false;
            setState(() => _cross = d.localPosition);
          },
          onLongPressMoveUpdate: (d) {
            if (_longPressOnDrawing) return;
            setState(() => _cross = d.localPosition);
          },
          onLongPressEnd: (_) {
            if (_longPressOnDrawing) {
              _longPressOnDrawing = false;
              return;
            }
            if (!widget.crosshairMode) setState(() => _cross = null);
          },
          // Web / desktop: a right-click on a drawing opens the same actions.
          onSecondaryTapUp: (d) {
            if (!drawingActionsAt(d.localPosition)) widget.onContextMenu?.call(d.globalPosition);
          },
          // iOS (the glass chart menu): no double-tap Auto fit, so a tap opens the menu at once instead of
          // waiting ~300 ms to rule out a second tap. Android / web keep it.
          onDoubleTapDown: widget.onOpenChartMenu != null ? null : (d) => _doubleTapAt = d.localPosition,
          // MT5: a double tap on the price scale gives the price axis back its auto fit (the time zoom stays);
          // anywhere else it resets the whole view, as before.
          onDoubleTap: widget.onOpenChartMenu != null
              ? null
              : () {
                  final at = _doubleTapAt;
                  _doubleTapAt = null;
                  if (at != null && at.dx >= _chartW) {
                    setState(() {
                      _priceZoom = 1;
                      _vShift = 0;
                    });
                  } else {
                    _resetView();
                  }
                },
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              _pointers++;
              if (_pointers == 1) _pinchHold = false;
              _downPos = e.localPosition;
              // A touch while the chart is coasting stops it (and is not a tap).
              _tapStoppedFling = _motion.isAnimating && _flinging;
              _stopMotion();
            },
            onPointerUp: (_) {
              _pointers = math.max(0, _pointers - 1);
              if (_pointers == 0) {
                _pinchHold = false;
                _releasePinchRange();
              }
              _settleSoon();
            },
            onPointerCancel: (_) {
              _pointers = math.max(0, _pointers - 1);
              if (_pointers == 0) {
                _pinchHold = false;
                _releasePinchRange();
              }
            },
            child: CustomPaint(
            size: Size.infinite,
            painter: _CandlePainter(
              dpr: MediaQuery.devicePixelRatioOf(context),
              candles: window,
              allCandles: widget.candles,
              winStart: start,
              trailingGap: trailingGap,
              slotW: slotPx,
              xShift: xShift,
              totalBars: total,
              futureSlots: futureSlots,
              digits: widget.digits,
              tf: widget.tf,
              livePrice: widget.livePrice,
              askPrice: widget.askPrice,
              type: widget.type,
              periodSeparators: widget.periodSeparators,
              countdown: _countdownText(),
              closedFrame: widget.closedFrame,
              trades: widget.trades,
              prevT: start > 0 ? widget.candles[start - 1].t : null,
              levels: widget.levels,
              overlays: widget.overlays,
              oscillators: oscs,
              oscFraction: _oscFraction,
              drawings: widget.drawings,
              pendingAnchors: _createAnchors ?? widget.pendingAnchors,
              previewType: widget.activeTool,
              moveAnchors: _moveAnchors,
              selectedId: _selectedDrawingId,
              dragIndex: _dragAnchorIndex,
              dragAnchor: _dragAnchor,
              cross: _cross,
              // Precision guide while a point is being placed or dragged: dashed lines to both axes with the price
              // and time on them (MT5 shows the same while you draw).
              guide: () {
                DrawingAnchor? g;
                if (_createAnchors != null && _createAnchors!.length >= 2) {
                  g = _createAnchors![1];
                } else if (_dragAnchor != null) {
                  g = _dragAnchor;
                }
                if (g == null) return null;
                return Offset(pxForTime(g.t), pyForPrice(g.price));
              }(),
              guideTime: _createAnchors != null && _createAnchors!.length >= 2 ? _createAnchors![1].t : _dragAnchor?.t,
              vShift: _vShift,
              priceZoom: _priceZoom,
              dragLevelKey: _dragLevelKey,
              dragLevelPrice: _dragLevelPrice,
              up: widget.palette[ChartColorKey.bullCandle] ?? chartDefault(ChartColorKey.bullCandle, Theme.of(context).brightness),
              down: widget.palette[ChartColorKey.bearCandle] ?? chartDefault(ChartColorKey.bearCandle, Theme.of(context).brightness),
              barUp: widget.palette[ChartColorKey.barUp] ?? chartDefault(ChartColorKey.barUp, Theme.of(context).brightness),
              barDown: widget.palette[ChartColorKey.barDown] ?? chartDefault(ChartColorKey.barDown, Theme.of(context).brightness),
              bid: widget.palette[ChartColorKey.bidLine] ?? chartDefault(ChartColorKey.bidLine, Theme.of(context).brightness),
              ask: widget.palette[ChartColorKey.askLine] ?? chartDefault(ChartColorKey.askLine, Theme.of(context).brightness),
              grid: widget.palette[ChartColorKey.grid] ??
                  chartDefaultColor(ChartColorKey.grid, Theme.of(context).brightness) ??
                  const Color(0xFF363A45), // dark chart
              drawGrid: widget.showGrid, // MT5 "Show grid" (on by default)
              // Default foreground (client colour) on a light chart; a dark chart keeps the hint grey.
              text: widget.palette[ChartColorKey.foreground] ??
                  chartDefaultColor(ChartColorKey.foreground, Theme.of(context).brightness) ??
                  Theme.of(context).hintColor, // dark chart
              line: widget.palette[ChartColorKey.chartLine] ?? Theme.of(context).colorScheme.primary,
              // iPhone light theme (MT5 iOS): a pure white chart unless the user picked a background.
              surface: widget.palette[ChartColorKey.background] ?? (_iosWhite(context) ? Colors.white : Theme.of(context).colorScheme.surface),
              background: widget.palette[ChartColorKey.background] ?? (_iosWhite(context) ? Colors.white : null),
              volumeColor: widget.palette[ChartColorKey.volumes],
              onSurface: widget.palette[ChartColorKey.foreground] ?? Theme.of(context).colorScheme.onSurface,
              rangeOverride: _pinchRange != null || _releaseFrom != null ? shownRange : null,
              axisW: axisW,
            ),
          )),
        )),
        // Trade lines on their OWN repaint layer: they only change with the levels or the price scale,
        // not with a horizontal pan, so a chart with dozens of trades no longer re-records and
        // re-rasterises hundreds of dashed lines and labels on every pan frame.
        if (window.isNotEmpty && widget.levels.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  size: Size.infinite,
                  isComplex: true,
                  willChange: false,
                  painter: _LevelsPainter(
                    levels: widget.levels,
                    contentKey: _levelsKey(widget.levels),
                    hi: _levelsRange(window, start, oscs).hi,
                    lo: _levelsRange(window, start, oscs).lo,
                    digits: widget.digits,
                    axisW: axisW,
                    oscCount: oscs.length,
                    oscFraction: _oscFraction,
                    dragLevelKey: _dragLevelKey,
                    dragLevelPrice: _dragLevelPrice,
                    surface: Theme.of(context).colorScheme.surface,
                  ),
                ),
              ),
            ),
          ),
        // MT5-style round chart menu: tap anywhere on the chart to open it (see
        // handleSelectOrTrade above), tap any wedge — or empty space — to close.
        // Centred on the price pane so it never clips against the axes.
        if (_radialOpen)
          Positioned.fill(
            child: Builder(builder: (_) {
              final menuCenter = Offset(_chartW / 2, metrics.priceTop + metrics.priceH / 2);
              final maxR = math.min(_chartW, metrics.priceH) / 2 * 0.85;
              final outerR = maxR.clamp(64.0, 165.0);
              final innerR = outerR * 0.42;
              return RadialChartMenu(
                center: menuCenter,
                outerRadius: outerR,
                innerRadius: innerR,
                activeTool: widget.activeTool,
                showObjects: widget.onOpenObjects != null,
                onSelectTool: (t) {
                  _closeRadial();
                  widget.onSelectTool?.call(t);
                },
                onDuplicate: () {
                  _closeRadial();
                  widget.onDuplicate?.call();
                },
                onObjects: () {
                  _closeRadial();
                  widget.onOpenObjects?.call();
                },
                onIndicators: () {
                  _closeRadial();
                  widget.onOpenIndicators?.call();
                },
                onDismiss: _closeRadial,
                onSettings: widget.onOpenSettings == null
                    ? null
                    : () {
                        _closeRadial();
                        widget.onOpenSettings!();
                      },
              );
            }),
          ),
        // MT5: the selected drawing's style bar at the bottom of the chart - colour, width, line style.
        if (widget.activeTool == null &&
            widget.onUpdateDrawing != null &&
            selected() != null &&
            _styleBarId == _selectedDrawingId)
          Positioned(
            left: 8,
            right: 8,
            bottom: _CandlePainter.timeAxisH + 6,
            child: Center(
              child: DrawingStyleBar(
                key: const ValueKey('drawing-style-bar'),
                drawing: selected()!,
                onChanged: widget.onUpdateDrawing!,
              ),
            ),
          ),
        // Draggable divider to resize the oscillator region + collapse toggle.
        if (widget.oscillators.isNotEmpty)
          Positioned(
            left: 0,
            right: axisW,
            top: metrics.priceTop + metrics.priceH - 8,
            height: 16,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: _oscCollapsed
                  ? null
                  : (d) => setState(() {
                        final avail = c.maxHeight - _CandlePainter.padV - _CandlePainter.timeAxisH;
                        _oscFraction = (_oscFraction - d.delta.dy / avail).clamp(0.15, 0.6);
                      }),
              child: Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Theme.of(context).hintColor.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ),
        if (widget.oscillators.isNotEmpty)
          Positioned(
            right: axisW + 2,
            top: metrics.priceTop + metrics.priceH - 11,
            child: _MiniIconButton(
              icon: _oscCollapsed ? Icons.unfold_more : Icons.unfold_less,
              onTap: () => setState(() => _oscCollapsed = !_oscCollapsed),
            ),
          ),
        // Older history loads silently in the background (like MT5): no indicator on the chart.
      ]);
    });
  }

  /// Split the canvas height into the price pane + N stacked oscillator panes.
  // Content fingerprint of the level list, so a rebuilt-but-identical list (every quote tick builds a
  // new one) does not repaint the level layer. Cached per list instance.
  List<ChartLevel>? _keyedLevels;
  int _keyedHash = 0;
  int _levelsKey(List<ChartLevel> lv) {
    if (identical(lv, _keyedLevels)) return _keyedHash;
    var h = lv.length;
    for (final l in lv) {
      h = Object.hash(h, l.price, l.color.toARGB32(), l.label, l.kind, l.boxed, l.draggable, l.dashed, l.plColor?.toARGB32(), l.textColor?.toARGB32(), l.id);
    }
    _keyedLevels = lv;
    return _keyedHash = h;
  }

  // The price range the candle painter itself uses (same inputs), so both layers share one scale.
  List<Candle>? _rangeWindow;
  ({double hi, double lo})? _rangeVal;
  double _rangeV = 0, _rangeZ = 1;
  List<ChartLevel>? _rangeLevels;
  ({double hi, double lo}) _levelsRange(List<Candle> window, int start, List<dynamic> oscs) {
    final held = _pinchRange != null || _releaseFrom != null ? _shownRange : null;
    if (held != null) return held;
    final cached = _rangeVal;
    if (cached != null && identical(window, _rangeWindow) && identical(widget.levels, _rangeLevels) && _rangeV == _vShift && _rangeZ == _priceZoom) return cached;
    _rangeWindow = window;
    _rangeLevels = widget.levels;
    _rangeV = _vShift;
    _rangeZ = _priceZoom;
    return _rangeVal = chartRange(window, widget.levels, extra: overlayValuesInWindow(widget.overlays, start, start + window.length), vShift: _vShift, priceZoom: _priceZoom);
  }

  _PaneMetrics _paneMetrics(double h, int nOsc) => _computePaneMetrics(
        h,
        nOsc,
        _oscFraction,
        _CandlePainter.padV,
        _CandlePainter.timeAxisH,
      );
}

/// Vertical layout of the price pane and stacked oscillator panes. Pure so the
/// widget and the painter compute identical geometry.
class _PaneMetrics {
  final double priceTop;
  final double priceH;
  final double oscTop; // top of the first oscillator pane
  final double paneH; // height of a single oscillator pane
  const _PaneMetrics(this.priceTop, this.priceH, this.oscTop, this.paneH);
}

const double _oscGap = 10;

_PaneMetrics _computePaneMetrics(double h, int nOsc, double oscFraction, double padV, double timeAxisH) {
  final avail = h - padV - timeAxisH;
  if (nOsc <= 0) return _PaneMetrics(padV, avail, padV + avail, 0);
  final oscTotal = (avail * oscFraction).clamp(60.0, math.max(60.0, avail - 90.0));
  final priceH = avail - oscTotal - _oscGap;
  final paneH = (oscTotal - _oscGap * (nOsc - 1)) / nOsc;
  return _PaneMetrics(padV, priceH, padV + priceH + _oscGap, paneH);
}

/// Entry / SL / TP / pending lines, their axis tags and inline labels. Own layer (see the overlay in
/// [_CandleChartState.build]); repaints only when the levels, the price scale or a drag change.
///
/// Cost is kept flat however many trades are open:
///  * a dashed line is ONE rectangle filled with a repeating dash gradient (not ~50 separate segments);
///  * a label / axis tag that would land on top of another is skipped for that paint (the LINE is
///    always drawn). Which one wins is decided by priority - a line being edited, then an entry (its
///    P/L), then SL, then TP - and everything is measured in pixels each paint, so a hidden label
///    comes back by itself as soon as there is room (zoom, scale change, a neighbouring trade closing).
class _LevelsPainter extends CustomPainter {
  _LevelsPainter({
    required this.levels,
    required this.contentKey,
    required this.hi,
    required this.lo,
    required this.digits,
    required this.axisW,
    required this.oscCount,
    required this.oscFraction,
    required this.dragLevelKey,
    required this.dragLevelPrice,
    required this.surface,
  });
  final List<ChartLevel> levels;
  final int contentKey;
  final double hi, lo;
  final int digits;
  final double axisW;
  final int oscCount;
  final double oscFraction;
  final String? dragLevelKey;
  final double? dragLevelPrice;
  final Color surface;

  /// Lower paints first and wins an overlap.
  static int _priority(ChartLevel l, bool dragging) {
    if (dragging || l.draggable) return 0;
    return switch (l.kind) {
      LevelKind.draft => 0,
      LevelKind.entry || LevelKind.pending || LevelKind.limit => 1,
      LevelKind.sl => 2,
      LevelKind.tp => 3,
    };
  }

  @override
  void paint(Canvas canvas, Size size) {
    final chartW = size.width - axisW;
    final m = _computePaneMetrics(size.height, oscCount, oscFraction, _CandlePainter.padV, _CandlePainter.timeAxisH);
    final priceTop = m.priceTop, chartH = m.priceH;
    final range = (hi - lo) == 0 ? 1 : (hi - lo);
    double y(double p) => priceTop + (hi - p) / range * chartH;

    final shown = <(ChartLevel, double, double, bool)>[];
    for (final lv in levels) {
      if (lv.price <= 0) continue;
      final dragging = dragLevelKey != null && '${lv.kind.name}:${lv.id ?? lv.label}' == dragLevelKey && dragLevelPrice != null;
      final price = dragging ? dragLevelPrice! : lv.price;
      final yy = y(price);
      if (yy < priceTop - 1 || yy > priceTop + chartH + 1) continue; // off-screen line
      shown.add((lv, price, yy, dragging));
    }
    if (shown.isEmpty) return;

    // The dashed lines: 3 px on / 4 px off from x = 0, stopping short of the price axis, as before -
    // one gradient-filled rectangle per line.
    final end = chartW - 3;
    final shaders = <int, Paint>{};
    for (final (lv, _, yy, dragging) in shown) {
      if (iosGlass && (lv.kind == LevelKind.sl || lv.kind == LevelKind.tp) && (lv.draggable || dragging)) {
        // MT5 iOS, while a position / order is being modified: its SL / TP are SOLID lines with a round dot to drag
        // them by. At rest they are plain dashed lines with no dot (below), as MT5.
        // Full colour: the line matches its label text ("SL, -15.20 USD, -152 points") and price box, as MT5.
        final c = lv.color;
        canvas.drawRect(Rect.fromLTRB(0, yy - 0.5, chartW, yy + 0.5), Paint()..color = c);
        canvas.drawCircle(Offset(chartW / 2, yy), 4.5, Paint()..color = c);
        continue;
      }
      // iPhone: full colour, so a line and its label read as the same colour (MT5); elsewhere a little faded as before.
      final color = iosGlass ? lv.color : lv.color.withValues(alpha: dragging ? 0.95 : 0.7);
      final width = dragging ? 1.0 : kLevelStroke;
      final paint = shaders.putIfAbsent(
          Object.hash(color.toARGB32(), width),
          () => Paint()
            ..shader = ui.Gradient.linear(
              Offset.zero,
              const Offset(7, 0),
              [color, color, color.withValues(alpha: 0), color.withValues(alpha: 0)],
              const [0, 3 / 7, 3 / 7, 1],
              TileMode.repeated,
            ));
      canvas.drawRect(Rect.fromLTRB(0, yy - width / 2, end, yy + width / 2), paint);
    }

    // Axis tags and inline labels, in priority order; one that would overlap an already placed one
    // of its own kind is skipped.
    final order = [for (var i = 0; i < shown.length; i++) i]
      ..sort((a, b) {
        final c = _priority(shown[a].$1, shown[a].$4).compareTo(_priority(shown[b].$1, shown[b].$4));
        return c != 0 ? c : a.compareTo(b);
      });
    final labelH = _TextCache.get('Ag', _kLevelLabelFont, Colors.black, _kLevelLabelWeight).height;
    final tags = _Occupied(), labels = _Occupied();
    for (final i in order) {
      final (lv, price, yy, _) = shown[i];
      if (tags.tryTake(yy - 8, yy + 8)) _tag(canvas, chartW, yy, price.toStringAsFixed(digits), lv.color);
      final labelText = lv.labelFor?.call(price) ?? lv.label;
      if (lv.boxed) {
        if (labels.tryTake(yy - 8, yy + 8)) {
          final lt = _TextCache.rich('b|$labelText', () => TextSpan(text: ' $labelText ', style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)));
          final rr = Rect.fromLTWH(2, yy - 8, lt.width, 16);
          canvas.drawRRect(RRect.fromRectAndRadius(rr, const Radius.circular(3)), Paint()..color = lv.color);
          lt.paint(canvas, Offset(2, yy - 6));
        }
      } else if (labels.tryTake(yy - labelH - 1, yy)) {
        // Inline MT5 label: coloured text sitting just above its own line, no box. A soft halo in the
        // chart background keeps the text readable over candles.
        final labelStyle = TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: lv.textColor ?? lv.color, fontSize: _kLevelLabelFont, fontWeight: _kLevelLabelWeight, letterSpacing: _kLevelLabelSpacing, shadows: [Shadow(color: surface, blurRadius: 3), Shadow(color: surface, blurRadius: 3)]);
        final split = lv.plColor == null ? -1 : labelText.lastIndexOf(', ');
        final it = _TextCache.rich(
          'i|$_kLevelLabelFont|${lv.color.toARGB32()}|${lv.textColor?.toARGB32()}|${surface.toARGB32()}|${lv.plColor?.toARGB32()}|$split|$labelText',
          () => split < 0
              ? TextSpan(text: labelText, style: labelStyle)
              : TextSpan(style: labelStyle, children: [
                  TextSpan(text: labelText.substring(0, split + 2)),
                  TextSpan(text: labelText.substring(split + 2), style: labelStyle.copyWith(color: lv.plColor)),
                ]),
          maxWidth: math.max(10, chartW - 8),
        );
        it.paint(canvas, Offset(3, yy - it.height - 1));
      }
      if (lv.draggable) {
        // Grab handle at the right end — shows the line can be moved.
        final hc = Offset(chartW - 16, yy);
        canvas.drawCircle(hc, 8, Paint()..color = lv.color);
        canvas.drawCircle(hc, 8, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 1);
        for (final dy in const [-2.0, 2.0]) {
          canvas.drawLine(Offset(hc.dx - 3.5, hc.dy + dy), Offset(hc.dx + 3.5, hc.dy + dy), Paint()..color = Colors.white..strokeWidth = 1.2);
        }
      }
    }
  }

  void _tag(Canvas c, double chartW, double yy, String txt, Color color) {
    if (iosGlass) {
      // MT5 iOS: an outlined box on the chart background with the price in the line's colour.
      final t = _TextCache.get(txt, _kTagFont, color, FontWeight.w500);
      final rect = Rect.fromLTWH(chartW + 1.5, yy - t.height / 2 - 1.5, axisW - 3, t.height + 3);
      c.drawRect(rect, Paint()..color = surface);
      c.drawRect(rect, Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1);
      t.paint(c, Offset(chartW + 5, yy - t.height / 2));
      return;
    }
    final t = _TextCache.get(txt, _kTagFont, Colors.white, FontWeight.w600);
    // The pill fits the text (+1.5 px above and below), centred on the price.
    final rect = Rect.fromLTWH(chartW + 1, yy - t.height / 2 - 1.5, axisW - 2, t.height + 3);
    c.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), Paint()..color = color);
    t.paint(c, Offset(chartW + 5, yy - t.height / 2));
  }

  @override
  bool shouldRepaint(covariant _LevelsPainter old) =>
      old.contentKey != contentKey ||
      old.hi != hi ||
      old.lo != lo ||
      old.digits != digits ||
      old.axisW != axisW ||
      old.oscCount != oscCount ||
      old.oscFraction != oscFraction ||
      old.dragLevelKey != dragLevelKey ||
      old.dragLevelPrice != dragLevelPrice ||
      old.surface != surface;
}

/// Vertical spans already taken by labels (or tags) of one paint.
class _Occupied {
  final List<double> _from = [], _to = [];

  /// Reserves [from, to) unless it overlaps a span already taken; returns whether it was free.
  bool tryTake(double from, double to) {
    for (var i = 0; i < _from.length; i++) {
      if (from < _to[i] && to > _from[i]) return false;
    }
    _from.add(from);
    _to.add(to);
    return true;
  }
}

class _CandlePainter extends CustomPainter {
  _CandlePainter({
    required this.dpr,
    required this.candles,
    required this.allCandles,
    required this.winStart,
    required this.trailingGap,
    required this.slotW,
    required this.xShift,
    required this.totalBars,
    required this.futureSlots,
    required this.digits,
    required this.tf,
    required this.livePrice,
    required this.askPrice,
    required this.type,
    this.periodSeparators = false,
    this.countdown,
    this.closedFrame = false,
    this.trades = const [],
    this.prevT,
    required this.levels,
    required this.overlays,
    required this.oscillators,
    required this.oscFraction,
    required this.drawings,
    required this.pendingAnchors,
    required this.previewType,
    required this.moveAnchors,
    required this.selectedId,
    required this.dragIndex,
    required this.dragAnchor,
    required this.cross,
    this.guide,
    this.guideTime,
    required this.vShift,
    required this.priceZoom,
    required this.dragLevelKey,
    required this.dragLevelPrice,
    required this.up,
    required this.down,
    required this.barUp,
    required this.barDown,
    this.background,
    this.drawGrid = false,
    this.volumeColor,
    required this.bid,
    required this.ask,
    required this.grid,
    required this.text,
    required this.line,
    required this.surface,
    required this.onSurface,
    required this.axisW,
    this.rangeOverride,
  });

  final List<Candle> candles;
  final List<Candle> allCandles; // the whole series (regression channels read bars off-screen too)
  final int winStart; // index in the full series of candles[0]
  final double dpr; // device pixels per logical pixel
  final double slotW; // candle slot width in px (fractional; same for every bar)
  final double xShift; // px offset of candles[0]'s slot from the left edge
  final int totalBars; // length of the full series (labels are anchored to the global bar index)
  final int trailingGap; // empty candle-slots reserved on the right edge
  final int futureSlots; // extra right-side slots for Ichimoku's forward cloud
  final int digits;
  final Timeframe tf;
  final double? livePrice;
  final double? askPrice;
  final ChartType type;

  /// MT5 "Show period separators": dashed vertical lines at the higher-timeframe borders (see [periodSeparatorKey]).
  /// Time left in the forming bar, drawn just above the Bid line at the right edge of the chart; null = none.
  final String? countdown;
  final bool periodSeparators;

  /// MT5 box: the top frame line stops at the price axis (┐), like the bottom one (┘), instead of running on
  /// across the price labels. Used when the toolbar is directly above the chart (trading panel at the bottom).
  final bool closedFrame;
  final List<ChartTrade> trades;
  /// Open time (epoch s) of the bar just before [candles] — so the first visible bar knows whether it starts a new period.
  final int? prevT;
  final List<ChartLevel> levels;
  final List<ComputedIndicator> overlays;
  final List<ComputedIndicator> oscillators;
  final double oscFraction;
  final List<DrawingObject> drawings;
  final List<DrawingAnchor> pendingAnchors;

  /// The tool being placed (draws the live preview in its own shape) and, while a whole drawing is
  /// being dragged, its live anchors.
  final DrawingType? previewType;
  final List<DrawingAnchor>? moveAnchors;
  final String? selectedId;
  final int? dragIndex;
  final DrawingAnchor? dragAnchor;
  final Offset? cross;
  final Offset? guide; // the point being placed / dragged, in pixels
  final int? guideTime; // its time (epoch seconds), for the time-axis tag
  final double vShift;
  final double priceZoom;
  final String? dragLevelKey;
  final double? dragLevelPrice;
  final Color up, down, grid, text, line, surface, onSurface;
  final Color bid, ask;

  /// Colour of the OHLC bars (separate from the candles'), the chart background, the single colour of volume bars,
  /// and whether to draw grid lines (only once a scheme or the user chose a grid colour: today's chart has none).
  final Color barUp, barDown;
  final Color? background, volumeColor;
  final bool drawGrid;

  /// Right price-ladder width — measured from the actual label text each
  /// build (see [_CandleChartState._computeAxisWidth]) so a symbol with fewer
  /// price digits doesn't carry the same fixed margin as one with more.
  /// The price range to use instead of fitting the candles (iPhone: held still during a pinch, see
  /// [_CandleChartState._pinchRange]).
  final ({double hi, double lo})? rangeOverride;
  final double axisW;
  static const double padV = 2; // top padding (reduced empty space above candles)
  static const double timeAxisH = 21; // bottom time-axis height (fits the 12 px MT5-size labels; was 18)
  /// MT5 spacing: one price label (and grid row) about every 34 px, so a tall chart gets more
  /// prices and smaller grid boxes instead of a fixed 8 rows.
  // iPhone: MT5 iOS spaces its (larger) scale figures about 40 pt apart; Android / web keep 34.
  static double get priceRowPx => iosGlass ? 40 : 34;

  @override
  void paint(Canvas canvas, Size size) {
    if (candles.isEmpty) return;
    // Chart Settings > Colors > Background (otherwise the page's own background shows through, as always).
    if (background != null) canvas.drawRect(Offset.zero & size, Paint()..color = background!);
    final chartW = size.width - axisW;
    final m = _computePaneMetrics(size.height, oscillators.length, oscFraction, padV, timeAxisH);
    final priceTop = m.priceTop, chartH = m.priceH;

    final r = rangeOverride ?? chartRange(candles, levels, extra: overlayValuesInWindow(overlays, winStart, winStart + candles.length), vShift: vShift, priceZoom: priceZoom);
    final hi = r.hi, lo = r.lo;
    final range = (hi - lo) == 0 ? 1 : (hi - lo);
    double y(double p) => priceTop + (hi - p) / range * chartH;
    // Divide the width across the visible candles PLUS the reserved right-margin
    // slots and any Ichimoku future-projection slots, so the newest bar sits
    // `trailingGap` slots left of the price axis and the cloud has room ahead.
    final slot = slotW;

    // ── Price scale: separator line + tick marks + price labels (MT5 look). ──
    // MT5 frames the plot: a line along the top, one down the price scale and one
    // above the time scale, clearly stronger than the grid.
    final framePaint = Paint()
      ..color = text.withValues(alpha: 0.3)
      ..strokeWidth = 1;
    final plotBottom = size.height - timeAxisH;
    canvas.drawLine(const Offset(0, 0.5), Offset(closedFrame ? chartW : size.width, 0.5), framePaint);
    canvas.drawLine(Offset(chartW, 0), Offset(chartW, plotBottom), framePaint);
    // Ends at the price-axis line (┘), it does not run on under the price numbers.
    canvas.drawLine(Offset(0, plotBottom), Offset(chartW, plotBottom), framePaint);
    final tickPaint = Paint()
      ..color = text
      ..strokeWidth = 0.8;
    final gridPath = drawGrid ? Path() : null;
    final priceRows = (chartH / priceRowPx).floor().clamp(4, 30);
    for (var i = 0; i <= priceRows; i++) {
      final p = hi - range * i / priceRows;
      final yy = y(p);
      if (gridPath != null && yy > 2 && yy < plotBottom - 2) {
        for (double gx = 0; gx < chartW; gx += 6) {
          gridPath.moveTo(gx, yy);
          gridPath.lineTo(math.min(gx + 3, chartW), yy);
        }
      }
      // No tick where the price lands on the frame's top / bottom edge — it would poke out
      // past the corner (the frame line itself already marks that position).
      if (!iosGlass && yy > 2 && yy < plotBottom - 2) canvas.drawLine(Offset(chartW, yy), Offset(chartW + 4, yy), tickPaint);
      // Keep the first / last ladder price fully inside the frame instead of letting the
      // top / bottom rule strike through it.
      final lp = _TextCache.get(p.toStringAsFixed(digits), _kPriceFont, text, _kPriceWeight, _kPriceSpacing);
      lp.paint(canvas, Offset(chartW + 8, (yy - lp.height / 2).clamp(3.0, plotBottom - lp.height - 1)));
    }

    // ── Time scale: labels along the bottom (no vertical gridlines). ──
    // MT5 style: date + time on server time, spaced by their real width (see layoutTimeAxis), anchored to the
    // global bar index so a label stays on its bar while panning. The crosshair bar (or, without one, the
    // newest bar while it is in view) gets a highlighted tag.
    final axisY = size.height - timeAxisH + 3;
    final newestOffset = totalBars - winStart - candles.length;
    final crossIdx = cross == null ? null : ((cross!.dx.clamp(0, chartW) - xShift) / slot).floor().clamp(0, candles.length - 1);
    // MT5 vertical grid: square boxes - a line every k bars, k chosen so the column width is about the
    // price-row height; anchored to the global bar index so lines move with the bars while panning.
    if (gridPath != null && slot > 0) {
      final rowH = chartH / priceRows;
      final k = math.max(1, (rowH / slot).round());
      // Runs past the newest bar into the empty space up to the price scale, as MT5 does.
      for (var i = 0; xShift + slot * i + slot / 2 < chartW; i++) {
        if ((winStart + i) % k != 0) continue;
        final gx = xShift + slot * i + slot / 2;
        if (gx <= 0) continue;
        for (double gy = padV; gy < plotBottom; gy += 6) {
          gridPath.moveTo(gx, gy);
          gridPath.lineTo(gx, math.min(gy + 3, plotBottom));
        }
      }
    }
    for (final l in layoutTimeAxis(
      count: candles.length,
      newestOffset: newestOffset,
      slot: slot,
      centerX: (i) => xShift + slot * i + slot / 2,
      text: (i) => chartTimeLabel(candles[i].date, tf),
      measure: (s) => _TextCache.width(s, _kTimeFont, FontWeight.normal),
      width: chartW,
      tagIndex: crossIdx ?? (newestOffset == 0 ? candles.length - 1 : null),
    )) {
      if (l.tag) {
        final box = Rect.fromLTWH(l.left, plotBottom + 1, l.width, timeAxisH - 2);
        final rr = RRect.fromRectAndRadius(box, const Radius.circular(3));
        if (crossIdx != null) {
          canvas.drawRRect(rr, Paint()..color = onSurface);
          _TextCache.get(l.text, _kTimeFont, surface).paint(canvas, Offset(l.left + 4, axisY));
        } else {
          canvas.drawRRect(rr, Paint()..color = surface);
          canvas.drawRRect(rr, Paint()
            ..color = text
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.8);
          _TextCache.get(l.text, _kTimeFont, onSurface).paint(canvas, Offset(l.left + 4, axisY));
        }
      } else {
        _TextCache.get(l.text, _kTimeFont, text).paint(canvas, Offset(l.left, axisY));
        if (gridPath != null) {
        }
      }
    }
    if (gridPath != null) {
      canvas.drawPath(
          gridPath,
          Paint()
            ..color = grid
            ..strokeWidth = 0.7
            ..style = PaintingStyle.stroke);
    }

    // ── Period separators (MT5): dashed vertical lines at the higher-timeframe borders, under the candles. ──
    if (periodSeparators) _paintPeriodSeparators(canvas, chartW, plotBottom, slot);

    // ── Drawings set to "Draw as background" (MT5): under the candles. ──
    _paintDrawings(canvas, chartW, priceTop, chartH, slot, y, background: true);

    // ── Price series (candles / line). Clipped to the price pane. ──
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, chartW, priceTop + chartH));
    canvas.translate(xShift, 0);
    if (type == ChartType.line) {
      final path = Path();
      for (var i = 0; i < candles.length; i++) {
        final cx = slot * i + slot / 2;
        final yy = y(candles[i].c);
        i == 0 ? path.moveTo(cx, yy) : path.lineTo(cx, yy);
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = line
            ..strokeWidth = 1.6
            ..style = PaintingStyle.stroke);
    } else if (type == ChartType.bar) {
      // MT5 bar chart: a vertical high–low stroke, a tick to the LEFT at the open and one to the RIGHT at the
      // close. Up bars (close >= open) and down bars each go into one path, so it is two draw calls.
      final tick = (slot * 0.35).clamp(1.0, 6.0);
      final upPath = Path();
      final downPath = Path();
      for (var i = 0; i < candles.length; i++) {
        final k = candles[i];
        final cx = slot * i + slot / 2;
        final p = k.c >= k.o ? upPath : downPath;
        p.moveTo(cx, y(k.h));
        p.lineTo(cx, y(k.l));
        final yo = y(k.o);
        final yc = y(k.c);
        p.moveTo(cx - tick, yo);
        p.lineTo(cx, yo);
        p.moveTo(cx, yc);
        p.lineTo(cx + tick, yc);
      }
      final barPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (slot * 0.18).clamp(1.0, 1.6);
      canvas.drawPath(upPath, barPaint..color = barUp);
      canvas.drawPath(downPath, barPaint..color = barDown);
    } else {
      // MT5: the body keeps growing with the zoom, in whole device pixels, with a clear gap to the next candle
      // (see candleWidthsPx). The edges sit on pixels, so the gap is never blurred away.
      final w = candleWidthsPx(slot * dpr, dpr);
      final bodyW = w.body / dpr;
      final wickPaint = Paint()..strokeWidth = w.wick / dpr;
      final bodyPaint = Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = false;
      for (var i = 0; i < candles.length; i++) {
        final k = candles[i];
        final left = ((slot * i + slot / 2 + xShift) * dpr - w.body / 2).round() / dpr - xShift;
        final cx = left + bodyW / 2;
        final isUp = k.c >= k.o;
        final color = isUp ? up : down;
        // Wick (high–low shadow): thinner and cleaner. Bodies are untouched.
        canvas.drawLine(Offset(cx, y(k.h)), Offset(cx, y(k.l)), wickPaint..color = color);
        // Body.
        final top = y(isUp ? k.c : k.o);
        final bot = y(isUp ? k.o : k.c);
        final rect = Rect.fromLTRB(left, top, left + bodyW, bot == top ? top + 1 : math.max(bot, top + 1 / dpr));
        canvas.drawRect(rect, bodyPaint..color = color);
      }
    }

    // ── Indicator overlays (moving averages, Bollinger, Ichimoku). ──
    for (final ind in overlays) {
      // Ichimoku Kumo: fill between Senkou A (lines[2]) and Senkou B (lines[3])
      // under the lines.
      if (ind.ichimokuCloud && ind.lines.length >= 4) {
        _paintCloud(canvas, ind.lines[2], ind.lines[3], slot, y);
      }
      for (final ln in ind.lines) {
        _paintSeriesLine(canvas, ln, slot, y);
      }
    }
    if (trades.isNotEmpty) _paintTrades(canvas, chartW, slot, y);
    canvas.restore();

    // ── Live Bid / Ask price lines (MT5-style) ──
    // Pinned to their TRUE position on the price scale, so they travel with the
    // candles when panned (leaving the view when their price does) instead of
    // being clamped to the edge. Bid keeps the candle-price line's historical
    // role (server bars are bid-based, so it stays continuous with the
    // candles); Ask is the same live quote's ask leg. Colour-coded like the
    // SELL / BUY panels so the two read apart at a glance, with the gap
    // between them tracking the real spread live.
    // MT5 Android look: thin SOLID lines, flat square price boxes with regular-weight text,
    // Ask painted first so the Bid box sits on top of it when the spread is tight.
    final askPx = askPrice;
    if (askPx != null) {
      final askY = y(askPx);
      if (askY >= priceTop && askY <= priceTop + chartH) {
        // iPhone (MT5 iOS): Ask is a fine dotted line too, like Bid, in the Ask colour.
        if (iosGlass) {
          _hlineDotted(canvas, askY, chartW, ask);
        } else {
          _hline(canvas, askY, chartW, ask, width: 0.65);
        }
        _quoteTag(canvas, chartW, askY, askPx.toStringAsFixed(digits), ask);
      }
    }
    final bidPx = livePrice ?? candles.last.c;
    final bidY = y(bidPx);
    if (bidY >= priceTop && bidY <= priceTop + chartH) {
      // iPhone (MT5 iOS): the Bid line is a fine red dotted line (in the user's colour if they picked one), the
      // price box stays in the Bid colour.
      if (iosGlass) {
        _hlineDotted(canvas, bidY, chartW, bid == kDefaultChartColors[ChartColorKey.bidLine] ? const Color(0xFFB4504C) : bid);
      } else {
        _hline(canvas, bidY, chartW, bid, width: 0.65);
      }
      _quoteTag(canvas, chartW, bidY, bidPx.toStringAsFixed(digits), bid);
      final cd = countdown;
      if (cd != null) {
        final t = _TextCache.get(cd, _kPriceFont, bid, FontWeight.w700);
        // Above the line, or below it when the line is at the very top of the chart.
        final above = bidY - t.height - 3 >= priceTop;
        t.paint(canvas, Offset(chartW - t.width - 4, above ? bidY - t.height - 3 : bidY + 3));
      }
    }

    // Order lines (entry / SL / TP / pending / draft) are painted by [_LevelsPainter], on their own
    // layer above this one, so panning the candles does not repaint every trade line each frame.

    // ── User drawings (horizontal line / trendline / Fibonacci). ──
    _paintDrawings(canvas, chartW, priceTop, chartH, slot, y, background: false);

    // ── Oscillator sub-panes (stacked below the price pane). ──
    for (var pi = 0; pi < oscillators.length; pi++) {
      final paneTop = m.oscTop + pi * (m.paneH + _oscGap);
      _paintOscPane(canvas, oscillators[pi], paneTop, m.paneH, chartW, slot);
    }

    // Placement guide (not while the crosshair already shows its own lines).
    final g = guide;
    if (g != null && cross == null) {
      final gp = Paint()
        ..color = onSurface.withValues(alpha: 0.55)
        ..strokeWidth = 0.7;
      final gx = g.dx.clamp(0, chartW).toDouble();
      final gy = g.dy.clamp(priceTop, priceTop + chartH).toDouble();
      _dash(canvas, Offset(gx, padV), Offset(gx, size.height - timeAxisH), gp);
      _dash(canvas, Offset(0, gy), Offset(chartW, gy), gp);
      _tag(canvas, chartW, gy, (hi - (gy - priceTop) / chartH * range).toStringAsFixed(digits), onSurface);
      if (guideTime != null) {
        final tp = TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
            text: chartTimeLabel(DateTime.fromMillisecondsSinceEpoch(guideTime! * 1000), tf),
            style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: surface, fontSize: 10, fontWeight: FontWeight.w600),
          ),
        )..layout();
        final left = (gx - tp.width / 2 - 4).clamp(0.0, math.max(0.0, chartW - tp.width - 8)).toDouble();
        final box = Rect.fromLTWH(left, size.height - timeAxisH + 2, tp.width + 8, tp.height + 4);
        canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(3)), Paint()..color = onSurface);
        tp.paint(canvas, Offset(left + 4, box.top + 2));
      }
    }

    // Crosshair.
    if (cross != null) {
      final cx = cross!.dx.clamp(0, chartW).toDouble();
      final ch = Paint()
        ..color = onSurface.withValues(alpha: 0.5)
        ..strokeWidth = 0.7;
      // Vertical line spans every pane; horizontal + readout stay in the price pane.
      _dash(canvas, Offset(cx, padV), Offset(cx, size.height - timeAxisH), ch);
      final cy = cross!.dy.clamp(priceTop, priceTop + chartH).toDouble();
      _dash(canvas, Offset(0, cy), Offset(chartW, cy), ch);
      final idx = ((cx - xShift) / slot).floor().clamp(0, candles.length - 1);
      final k = candles[idx];
      final priceAt = hi - (cy - priceTop) / chartH * range;
      _tag(canvas, chartW, cy, priceAt.toStringAsFixed(digits), onSurface);
      final info = 'O ${k.o.toStringAsFixed(digits)}  H ${k.h.toStringAsFixed(digits)}\n'
          'L ${k.l.toStringAsFixed(digits)}  C ${k.c.toStringAsFixed(digits)}\n'
          '${chartTimeLabel(k.date, tf)}';
      final ip = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(text: info, style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: onSurface, fontSize: 10, height: 1.3)),
      )..layout();
      // Below the symbol caption (top-left), so the two never overlap.
      final box = Rect.fromLTWH(6, 66, ip.width + 12, ip.height + 8);
      canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)), Paint()..color = surface.withValues(alpha: 0.92));
      canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(4)),
          Paint()
            ..color = grid
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.5);
      ip.paint(canvas, const Offset(12, 70));
    }
  }

  /// Draw one indicator line over the visible window, mapping through [toY] and
  /// breaking the path across null (warm-up) gaps. Dot-style lines (e.g. PSAR)
  /// are drawn as discrete points rather than a connected path.
  void _paintSeriesLine(Canvas canvas, ComputedLine ln, double slot, double Function(double) toY) {
    if (ln.dots) {
      final dot = Paint()
        ..color = Color(ln.colorArgb)
        ..style = PaintingStyle.fill;
      final r = (ln.width * 0.7).clamp(1.0, 2.6);
      for (var i = 0; i < candles.length; i++) {
        final v = ln.values[winStart + i];
        if (v == null) continue;
        canvas.drawCircle(Offset(slot * (i + ln.shift) + slot / 2, toY(v)), r, dot);
      }
      return;
    }
    final paint = Paint()
      ..color = Color(ln.colorArgb)
      ..strokeWidth = ln.width
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    var pen = false;
    for (var i = 0; i < candles.length; i++) {
      final v = ln.values[winStart + i];
      if (v == null) {
        pen = false;
        continue;
      }
      final cx = slot * (i + ln.shift) + slot / 2;
      final yy = toY(v);
      if (!pen) {
        path.moveTo(cx, yy);
        pen = true;
      } else {
        path.lineTo(cx, yy);
      }
    }
    canvas.drawPath(path, paint);
  }

  /// Fill the Ichimoku Kumo between two spans (same shift), per segment, tinted
  /// green where Senkou A ≥ B (bullish) and red where A < B (bearish).
  void _paintCloud(Canvas canvas, ComputedLine a, ComputedLine b, double slot, double Function(double) toY) {
    final shift = a.shift;
    for (var i = 0; i < candles.length - 1; i++) {
      final a0 = a.values[winStart + i], a1 = a.values[winStart + i + 1];
      final b0 = b.values[winStart + i], b1 = b.values[winStart + i + 1];
      if (a0 == null || a1 == null || b0 == null || b1 == null) continue;
      final x0 = slot * (i + shift) + slot / 2;
      final x1 = slot * (i + 1 + shift) + slot / 2;
      final path = Path()
        ..moveTo(x0, toY(a0))
        ..lineTo(x1, toY(a1))
        ..lineTo(x1, toY(b1))
        ..lineTo(x0, toY(b0))
        ..close();
      final bullish = (a0 + a1) >= (b0 + b1);
      canvas.drawPath(path, Paint()..color = (bullish ? up : down).withValues(alpha: 0.16));
    }
  }

  double _xForTime(int t, double slot) => xForTimeInWindow(candles, t, slot) + xShift;

  void _paintDrawings(Canvas canvas, double chartW, double priceTop, double chartH, double slot, double Function(double) y,
      {required bool background}) {
    if (drawings.isEmpty && (background || pendingAnchors.isEmpty)) return;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, priceTop, chartW, priceTop + chartH));
    for (final d in drawings) {
      if (d.background != background) continue;
      // Apply the live drag override to the selected drawing while it's moving.
      var anchors = d.anchors;
      if (d.id == selectedId && dragIndex != null && dragAnchor != null) {
        anchors = d.withAnchor(dragIndex!, dragAnchor!).anchors;
      }
      if (d.id == selectedId && moveAnchors != null) anchors = moveAnchors!;
      _paintOneDrawing(canvas, d.type, anchors, Color(d.colorArgb), chartW, slot, y,
          style: d.lineStyle, width: d.width, fill: d.fill, text: d.text, priceTop: priceTop);
      // Selection handles.
      if (d.id == selectedId) {
        final fill = Paint()..color = Color(d.colorArgb);
        final ring = Paint()
          ..color = surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5;
        for (final a in anchors) {
          final o = Offset(_xForTime(a.t, slot), y(a.price));
          // Big enough to see under a finger (MT5's handles are about this size).
          canvas.drawCircle(o, 7, fill);
          canvas.drawCircle(o, 7, ring);
        }
      }
    }
    // Placement preview: the anchors tapped so far as small rings.
    if (!background && pendingAnchors.isNotEmpty) {
      final c = Color(previewType?.defaultColor ?? (pendingAnchors.length < 2 ? 0xFFFFB74D : 0xFF42A5F5));
      _paintOneDrawing(canvas, previewType ?? DrawingType.trendline, pendingAnchors, c, chartW, slot, y, priceTop: priceTop);
      for (final a in pendingAnchors) {
        canvas.drawCircle(Offset(_xForTime(a.t, slot), y(a.price)), 4,
            Paint()..color = c..style = PaintingStyle.stroke..strokeWidth = 1.5);
      }
    }
    canvas.restore();
  }

  void _paintOneDrawing(Canvas canvas, DrawingType type, List<DrawingAnchor> anchors, Color color, double chartW, double slot, double Function(double) y,
      {DrawingLineStyle style = DrawingLineStyle.solid, int width = 1, bool fill = true, String? text, double priceTop = 0}) {
    if (anchors.isEmpty) return;
    final stroke = Paint()
      ..color = color
      // Width 1 keeps the old 1.4 px look; each step adds 1 px (MT5 width 1..5).
      ..strokeWidth = 1.4 + (width.clamp(1, 5) - 1) * 1.0
      ..style = PaintingStyle.stroke;
    // A line in the drawing's style (solid / dashed / dotted).
    void line(Offset a, Offset b) => style == DrawingLineStyle.solid
        ? canvas.drawLine(a, b, stroke)
        : canvas.drawPath(_dashPath(Path()..moveTo(a.dx, a.dy)..lineTo(b.dx, b.dy), style, stroke.strokeWidth), stroke);
    void path(Path p) => canvas.drawPath(style == DrawingLineStyle.solid ? p : _dashPath(p, style, stroke.strokeWidth), stroke);
    switch (type) {
      case DrawingType.horizontalLine:
        final yy = y(anchors.first.price);
        line(Offset(0, yy), Offset(chartW, yy));
        _drawTag(canvas, chartW, yy, anchors.first.price.toStringAsFixed(digits), color);
        break;
      case DrawingType.verticalLine:
        final xv = _xForTime(anchors.first.t, slot);
        line(Offset(xv, 0), Offset(xv, 4000));
        break;
      case DrawingType.trendline:
        if (anchors.length < 2) break;
        line(
          Offset(_xForTime(anchors[0].t, slot), y(anchors[0].price)),
          Offset(_xForTime(anchors[1].t, slot), y(anchors[1].price)),
        );
        break;
      case DrawingType.ray:
        if (anchors.length < 2) break;
        final ra = Offset(_xForTime(anchors[0].t, slot), y(anchors[0].price));
        final rb = Offset(_xForTime(anchors[1].t, slot), y(anchors[1].price));
        final rd = rb - ra;
        // Runs from the first point through the second, off the edge of the plot.
        line(ra, rd.distance == 0 ? rb : ra + rd / rd.distance * 4000);
        break;
      case DrawingType.arrow:
        if (anchors.length < 2) break;
        final aa = Offset(_xForTime(anchors[0].t, slot), y(anchors[0].price));
        final ab = Offset(_xForTime(anchors[1].t, slot), y(anchors[1].price));
        line(aa, ab);
        final ad = ab - aa;
        if (ad.distance > 0) {
          final u = ad / ad.distance;
          final n = Offset(-u.dy, u.dx);
          final head = Path()
            ..moveTo(ab.dx, ab.dy)
            ..lineTo((ab - u * 11 + n * 5).dx, (ab - u * 11 + n * 5).dy)
            ..lineTo((ab - u * 11 - n * 5).dx, (ab - u * 11 - n * 5).dy)
            ..close();
          canvas.drawPath(head, Paint()..color = color);
        }
        break;
      case DrawingType.rectangle:
      case DrawingType.ellipse:
        if (anchors.length < 2) break;
        final box = Rect.fromPoints(
          Offset(_xForTime(anchors[0].t, slot), y(anchors[0].price)),
          Offset(_xForTime(anchors[1].t, slot), y(anchors[1].price)),
        );
        final fillPaint = Paint()..color = color.withValues(alpha: 0.14);
        if (type == DrawingType.rectangle) {
          if (fill) canvas.drawRect(box, fillPaint);
          path(Path()..addRect(box));
        } else {
          if (fill) canvas.drawOval(box, fillPaint);
          path(Path()..addOval(box));
        }
        break;
      case DrawingType.fibRetracement:
        if (anchors.length < 2) break;
        final a = anchors[0], b = anchors[1];
        final xa = _xForTime(a.t, slot), xb = _xForTime(b.t, slot);
        final left = math.min(xa, xb);
        final tpF = TextPainter(textDirection: TextDirection.ltr);
        for (final lv in kFibLevels) {
          final p = a.price + lv * (b.price - a.price);
          final yy = y(p);
          final lp = Paint()
            ..color = color.withValues(alpha: lv == 0 || lv == 1 ? 0.9 : 0.55)
            ..strokeWidth = 1.0 + (width.clamp(1, 5) - 1) * 1.0
            ..style = PaintingStyle.stroke;
          final lpath = Path()..moveTo(left, yy)..lineTo(chartW, yy);
          canvas.drawPath(style == DrawingLineStyle.solid ? lpath : _dashPath(lpath, style, lp.strokeWidth), lp);
          tpF.text = TextSpan(
            text: '${(lv * 100).toStringAsFixed(1)}  ${p.toStringAsFixed(digits)}',
            style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: color, fontSize: 8.5),
          );
          tpF.layout();
          tpF.paint(canvas, Offset(left + 2, yy - 10));
        }
        // Trend leg connecting the two anchors.
        canvas.drawLine(Offset(xa, y(a.price)), Offset(xb, y(b.price)),
            Paint()..color = color.withValues(alpha: 0.5)..strokeWidth = 1);
        break;
      case DrawingType.text:
        final o = Offset(_xForTime(anchors.first.t, slot), y(anchors.first.price));
        final tp = TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
            text: (text == null || text.isEmpty) ? 'Text' : text,
            style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: color, fontSize: 10.0 + width.clamp(1, 5) * 2, fontWeight: FontWeight.w600),
          ),
        )..layout(maxWidth: math.max(40, chartW - o.dx));
        tp.paint(canvas, o - Offset(0, tp.height / 2));
        break;
      default:
        if (type.isSign) {
          final o = Offset(_xForTime(anchors.first.t, slot), y(anchors.first.price));
          final icon = switch (type) {
            DrawingType.arrowUp => Icons.arrow_upward_rounded,
            DrawingType.arrowDown => Icons.arrow_downward_rounded,
            DrawingType.thumbsUp => Icons.thumb_up_alt_rounded,
            DrawingType.thumbsDown => Icons.thumb_down_alt_rounded,
            DrawingType.checkSign => Icons.check_rounded,
            _ => Icons.block_rounded,
          };
          final tp = TextPainter(
            textDirection: TextDirection.ltr,
            text: TextSpan(
              text: String.fromCharCode(icon.codePoint),
              style: TextStyle(fontSize: 14.0 + width.clamp(1, 5) * 3, fontFamily: icon.fontFamily, package: icon.fontPackage, color: color),
            ),
          )..layout();
          // An up arrow sits under its price (pointing at it), a down arrow above it; the others are centred.
          final dy = type == DrawingType.arrowUp ? 0.0 : (type == DrawingType.arrowDown ? -tp.height : -tp.height / 2);
          tp.paint(canvas, o + Offset(-tp.width / 2, dy));
          break;
        }
        final src = (type == DrawingType.regressionChannel || type == DrawingType.stdDevChannel) && anchors.length >= 2
            ? regressionAnchors(allCandles, anchors[0].t, anchors[1].t, stdDev: type == DrawingType.stdDevChannel)
            : anchors;
        final pts = [for (final a in (src.isEmpty ? anchors : src)) Offset(_xForTime(a.t, slot), y(a.price))];
        final shape = drawingShape(type, pts, chartW, priceTop, (py) => _priceAtPx(py, y).toStringAsFixed(digits));
        if (shape == null) break;
        if (fill && shape.fill != null) canvas.drawPath(shape.fill!, Paint()..color = color.withValues(alpha: 0.10));
        for (final (a, b) in shape.segs) {
          line(a, b);
        }
        for (final (c, r, start, sweep) in shape.arcs) {
          path(Path()..addArc(Rect.fromCircle(center: c, radius: r), start, sweep));
        }
        if (shape.labels.isNotEmpty) {
          final tpL = TextPainter(textDirection: TextDirection.ltr);
          for (final (at, txt) in shape.labels) {
            tpL.text = TextSpan(text: txt, style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: color, fontSize: 8.5));
            tpL.layout();
            tpL.paint(canvas, at);
          }
        }
        break;
    }
  }

  /// The price at pixel [py], from the painter's price→y map (it is linear, so two samples fix it).
  static double _priceAtPx(double py, double Function(double) y) {
    final y0 = y(0), y1 = y(1);
    if (y1 == y0) return 0;
    return (py - y0) / (y1 - y0);
  }

  /// [p] cut into dashes (MT5 "dash") or dots (MT5 "dot"), scaled with the line width.
  static Path _dashPath(Path p, DrawingLineStyle style, double w) {
    final on = style == DrawingLineStyle.dashed ? 7.0 + w * 2 : math.max(1.2, w);
    final off = style == DrawingLineStyle.dashed ? 4.0 + w : 2.0 + w;
    final out = Path();
    for (final m in p.computeMetrics()) {
      var d = 0.0;
      // A 4000 px off-screen line would be thousands of dashes; the plot is never that wide, so stop at 3000.
      final len = math.min(m.length, 3000.0);
      while (d < len) {
        out.addPath(m.extractPath(d, math.min(d + on, len)), Offset.zero);
        d += on + off;
      }
    }
    return out;
  }

  /// Right-axis price tag for a drawing (mirrors the position-level tag).
  void _drawTag(Canvas canvas, double chartW, double yy, String txt, Color color) =>
      _tag(canvas, chartW, yy, txt, color);

  void _paintOscPane(Canvas canvas, ComputedIndicator ind, double top, double h, double chartW, double slot) {
    // Top separator across the pane.
    canvas.drawLine(Offset(0, top), Offset(chartW, top), Paint()
      ..color = grid
      ..strokeWidth = 1);

    // Pane vertical range.
    double lo, hi;
    if (ind.fixedRange != null) {
      lo = ind.fixedRange!.lo;
      hi = ind.fixedRange!.hi;
    } else {
      double mn = double.infinity, mx = double.negativeInfinity;
      for (var i = winStart; i < winStart + candles.length; i++) {
        for (final ln in ind.lines) {
          final v = ln.values[i];
          if (v != null) {
            if (v < mn) mn = v;
            if (v > mx) mx = v;
          }
        }
        for (final hs in [ind.histogram, ind.histogram2]) {
          if (hs == null) continue;
          final v = hs.values[i];
          if (v != null) {
            if (v < mn) mn = v;
            if (v > mx) mx = v;
          }
        }
      }
      if (mn == double.infinity) {
        mn = 0;
        mx = 1;
      }
      if (ind.zeroLine) {
        final a = math.max(mx.abs(), mn.abs());
        mn = -a;
        mx = a;
      }
      final pad = (mx - mn) * 0.12;
      lo = mn - pad;
      hi = mx + pad;
    }
    if (ind.volumeBars) lo = 0; // volume rises from a zero baseline
    final range = (hi - lo) == 0 ? 1 : (hi - lo);
    double yy(double v) => top + (hi - v.clamp(lo, hi)) / range * h;

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, top, chartW, top + h));

    // Guide levels (RSI 30/70, Stoch 20/80).
    for (final g in ind.guides) {
      if (g < lo || g > hi) continue;
      final gy = yy(g);
      _hlineFaint(canvas, gy, chartW, text);
      final gt = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(text: g.toStringAsFixed(0), style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: text, fontSize: 8)),
      )..layout();
      gt.paint(canvas, Offset(chartW + 2, gy - 5));
    }
    // Zero baseline (MACD).
    if (ind.zeroLine && 0 >= lo && 0 <= hi) {
      canvas.drawLine(Offset(0, yy(0)), Offset(chartW, yy(0)), Paint()
        ..color = text.withValues(alpha: 0.5)
        ..strokeWidth = 0.8);
    }

    canvas.translate(xShift, 0); // bars / lines below move with the chart; guides above span the pane
    // Histogram bars: MACD sign-coloured with the theme up/down; Awesome / Accelerator / Gator green when the bar
    // rose from the previous one and red when it fell (MT5); OsMA / Bears / Bulls Power in their own colour.
    for (final hist in [ind.histogram, ind.histogram2]) {
      if (hist == null) continue;
      final zeroY = (0 >= lo && 0 <= hi) ? yy(0) : top + h;
      final bw = (slot * 0.6).clamp(1.0, 9.0);
      for (var i = 0; i < candles.length; i++) {
        final v = hist.values[winStart + i];
        if (v == null) continue;
        final Color c;
        switch (ind.histColoring) {
          case HistColoring.sign:
            c = v >= 0 ? up : down;
          case HistColoring.fixed:
            c = Color(hist.colorArgb);
          case HistColoring.change:
            final k = winStart + i;
            final prev = k > 0 ? hist.values[k - 1] : null;
            // Gator's lower half grows downwards: there a bar further from zero is "rising".
            final rising = prev == null || (identical(hist, ind.histogram2) ? v.abs() >= prev.abs() : v >= prev);
            c = rising ? const Color(0xFF26A69A) : (iosGlass ? kIosSystemRed : const Color(0xFFEF5350));
        }
        final cx = slot * i + slot / 2;
        final vy = yy(v);
        final rect = Rect.fromLTRB(cx - bw / 2, math.min(vy, zeroY), cx + bw / 2, math.max(vy, zeroY));
        canvas.drawRect(rect, Paint()..color = c.withValues(alpha: 0.7));
      }
    }

    // Volume bars as MT5's Volumes: rising from zero, the indicator's "up" colour when the volume is higher than the
    // previous bar's, its "down" colour otherwise, and as wide as its Width setting (1 = a thin line). Otherwise the
    // regular oscillator lines.
    if (ind.volumeBars && ind.lines.isNotEmpty) {
      final line = ind.lines.first;
      final vals = line.values;
      final upC = Color(line.colorArgb);
      final downC = ind.lines.length > 1 ? Color(ind.lines[1].colorArgb) : upC;
      final zeroY = yy(0);
      final bw = line.width.clamp(1.0, math.max(1.0, slot - 1));
      for (var i = 0; i < candles.length; i++) {
        final k = winStart + i;
        final v = vals[k];
        if (v == null) continue;
        final prev = k > 0 ? vals[k - 1] : null;
        final c = prev == null || v > prev ? upC : downC;
        final cx = slot * i + slot / 2;
        canvas.drawRect(Rect.fromLTRB(cx - bw / 2, yy(v), cx + bw / 2, zeroY), Paint()..color = c);
      }
    } else {
      for (final ln in ind.lines) {
        _paintSeriesLine(canvas, ln, slot, yy);
      }
    }
    canvas.restore();

    // Pane header label.
    final ht = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(text: ind.label.isEmpty ? ind.type.shortName : ind.label, style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: text, fontSize: 9.5, fontWeight: FontWeight.w600)),
    )..layout();
    ht.paint(canvas, Offset(4, top + 2));

    // Right-axis: hi / lo (fixed-range panes also show the midpoint).
    final tp = TextPainter(textDirection: TextDirection.ltr);
    void axisLabel(double v, double atY) {
      tp.text = TextSpan(text: ind.volumeBars ? v.round().toString() : _oscNum(v), style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: text, fontSize: 8));
      tp.layout();
      tp.paint(canvas, Offset(chartW + 4, atY - 4));
    }
    axisLabel(hi, top + 4);
    axisLabel(lo, top + h - 8);
  }

  String _oscNum(double v) {
    final a = v.abs();
    if (a >= 100) return v.toStringAsFixed(0);
    if (a >= 1) return v.toStringAsFixed(2);
    return v.toStringAsFixed(4);
  }

  /// MT5 trade history on the chart: an arrow at each trade's entry and at its exit (the opposite deal), joined by a
  /// dashed line, in the BUY / SELL panel colours. Runs inside the series' translate + clip, so x is relative to the
  /// first visible bar. A position closed in several steps shows its entry once.
  void _paintTrades(Canvas canvas, double chartW, double slot, double Function(double) y) {
    final seenEntry = <String>{};
    final line = Paint()
      ..strokeWidth = 0.9
      ..style = PaintingStyle.stroke;
    final fill = Paint()..style = PaintingStyle.fill;
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = surface.withValues(alpha: 0.9);
    void arrow(Offset tip, bool up, Color color) {
      const w = 5.0, h = 7.0, stem = 4.0;
      final d = up ? 1.0 : -1.0; // the body extends away from the price: below an up arrow, above a down one
      final p = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(tip.dx - w, tip.dy + d * h)
        ..lineTo(tip.dx - w / 2, tip.dy + d * h)
        ..lineTo(tip.dx - w / 2, tip.dy + d * (h + stem))
        ..lineTo(tip.dx + w / 2, tip.dy + d * (h + stem))
        ..lineTo(tip.dx + w / 2, tip.dy + d * h)
        ..lineTo(tip.dx + w, tip.dy + d * h)
        ..close();
      canvas.drawPath(p, fill..color = color);
      canvas.drawPath(p, edge);
    }

    for (final t in trades) {
      final x0 = xForTradeTime(candles, t.openTime, slot);
      final x1 = xForTradeTime(candles, t.closeTime, slot);
      // Visible x range in this (translated) space; a trade wholly outside it costs nothing.
      final xl = -xShift - 20, xr = chartW - xShift + 20;
      if (math.max(x0, x1) < xl || math.min(x0, x1) > xr) continue;
      final y0 = y(t.openPrice), y1 = y(t.closePrice);
      final side = t.isBuy ? ask : bid; // BUY panel colour / SELL panel colour
      final exitSide = t.isBuy ? bid : ask;
      _dashClipped(canvas, Offset(x0, y0), Offset(x1, y1), line..color = side.withValues(alpha: 0.75), xl, xr);
      if (seenEntry.add(t.positionId) && x0 >= xl && x0 <= xr) arrow(Offset(x0, y0), t.isBuy, side);
      if (x1 >= xl && x1 <= xr) arrow(Offset(x1, y1), !t.isBuy, exitSide);
    }
  }

  /// [_dash] limited to x in [xl, xr], with the dash pattern anchored at [a] so it does not shimmer as the chart
  /// pans (and a line that starts far off-screen costs only its visible part).
  void _dashClipped(Canvas c, Offset a, Offset b, Paint p, double xl, double xr) {
    final total = (b - a).distance;
    if (total == 0) return;
    final dir = (b - a) / total;
    var d0 = 0.0, d1 = total;
    if (dir.dx.abs() < 1e-9) {
      if (a.dx < xl || a.dx > xr) return;
    } else {
      final e1 = (xl - a.dx) / dir.dx, e2 = (xr - a.dx) / dir.dx;
      d0 = math.max(d0, math.min(e1, e2));
      d1 = math.min(d1, math.max(e1, e2));
      if (d0 >= d1) return;
    }
    for (var d = (d0 / 6).floor() * 6.0; d < d1; d += 6) {
      c.drawLine(a + dir * d, a + dir * math.min(d + 3, total), p);
    }
  }

  void _paintPeriodSeparators(Canvas canvas, double chartW, double plotBottom, double slot) {
    var prev = prevT == null ? null : periodSeparatorKey(serverTime(DateTime.fromMillisecondsSinceEpoch(prevT! * 1000)), tf);
    final path = Path();
    const dash = 3.0, gap = 3.0;
    for (var i = 0; i < candles.length; i++) {
      final key = periodSeparatorKey(serverTime(candles[i].date), tf);
      if (prev != null && key != prev) {
        // The left edge of the first bar of the new period: clear of that bar's body.
        final x = xShift + slot * i;
        if (x >= 0 && x <= chartW) {
          for (double yy = padV; yy < plotBottom; yy += dash + gap) {
            path.moveTo(x, yy);
            path.lineTo(x, math.min(yy + dash, plotBottom));
          }
        }
      }
      prev = key;
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = onSurface.withValues(alpha: 0.30)
          ..strokeWidth = 0.8
          ..style = PaintingStyle.stroke);
  }

  void _hline(Canvas c, double yy, double w, Color color, {bool dashed = false, double width = 1, double dash = 4, double gap = 3}) {
    final p = Paint()
      ..color = color
      ..strokeWidth = width;
    if (dashed) {
      // MT5 dash: short dashes with small gaps, stopping a few px short of the price
      // axis so the line never runs into the axis rule or the price tag.
      final end = w - 3;
      for (double x = 0; x < end; x += dash + gap) {
        c.drawLine(Offset(x, yy), Offset(math.min(x + dash, end), yy), p);
      }
    } else {
      c.drawLine(Offset(0, yy), Offset(w, yy), p);
    }
  }

  void _hlineDotted(Canvas c, double yy, double w, Color color) {
    final p = Paint()
      ..color = color.withValues(alpha: 0.85)
      ..strokeWidth = 0.9;
    for (double x = 0; x < w; x += 4) {
      c.drawLine(Offset(x, yy), Offset(math.min(x + 1.5, w), yy), p);
    }
  }

  void _hlineFaint(Canvas c, double yy, double w, Color color) {
    final p = Paint()
      ..color = color.withValues(alpha: 0.35)
      ..strokeWidth = 0.7;
    for (double x = 0; x < w; x += 8) {
      c.drawLine(Offset(x, yy), Offset(x + 4, yy), p);
    }
  }

  void _dash(Canvas c, Offset a, Offset b, Paint p) {
    final total = (b - a).distance;
    if (total == 0) return;
    final dir = (b - a) / total;
    for (double d = 0; d < total; d += 6) {
      c.drawLine(a + dir * d, a + dir * (d + 3), p);
    }
  }

  void _tag(Canvas c, double chartW, double yy, String txt, Color color, {bool bold = false}) {
    final t = _TextCache.get(txt, _kTagFont, Colors.white, bold ? FontWeight.w700 : FontWeight.w600);
    final rect = Rect.fromLTWH(chartW + 1, yy - t.height / 2 - 1.5, axisW - 2, t.height + 3);
    c.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), Paint()..color = color);
    t.paint(c, Offset(chartW + 5, yy - t.height / 2));
  }

  /// MT5-style live quote box on the price axis: flat, square, filled with the line colour,
  /// white regular-weight price, spanning the whole axis width.
  void _quoteTag(Canvas c, double chartW, double yy, String txt, Color color) {
    final t = _TextCache.get(txt, _kTagFont, Colors.white, FontWeight.w500);
    final rect = Rect.fromLTWH(chartW, yy - t.height / 2 - 1.5, axisW, t.height + 3);
    c.drawRect(rect, Paint()..color = color);
    t.paint(c, Offset(chartW + 4, yy - t.height / 2));
  }

  @override
  bool shouldRepaint(covariant _CandlePainter old) =>
      old.rangeOverride != rangeOverride ||
      old.candles != candles ||
      old.winStart != winStart ||
      old.dpr != dpr ||
      old.slotW != slotW ||
      old.xShift != xShift ||
      old.totalBars != totalBars ||
      old.trailingGap != trailingGap ||
      old.futureSlots != futureSlots ||
      old.cross != cross ||
      old.guide != guide ||
      old.type != type ||
      old.periodSeparators != periodSeparators ||
      old.countdown != countdown ||
      old.closedFrame != closedFrame ||
      old.trades != trades ||
      old.up != up ||
      old.down != down ||
      old.barUp != barUp ||
      old.barDown != barDown ||
      old.bid != bid ||
      old.ask != ask ||
      old.grid != grid ||
      old.drawGrid != drawGrid ||
      old.text != text ||
      old.line != line ||
      old.surface != surface ||
      old.onSurface != onSurface ||
      old.background != background ||
      old.volumeColor != volumeColor ||
      old.prevT != prevT ||
      old.levels != levels ||
      old.overlays != overlays ||
      old.oscillators != oscillators ||
      old.oscFraction != oscFraction ||
      old.drawings != drawings ||
      old.pendingAnchors != pendingAnchors ||
      old.previewType != previewType ||
      old.moveAnchors != moveAnchors ||
      old.selectedId != selectedId ||
      old.dragIndex != dragIndex ||
      old.dragAnchor != dragAnchor ||
      old.livePrice != livePrice ||
      old.askPrice != askPrice ||
      old.vShift != vShift ||
      old.priceZoom != priceZoom ||
      old.dragLevelKey != dragLevelKey ||
      old.dragLevelPrice != dragLevelPrice;
}

/// Small circular zoom button overlaid on the chart.
class _ZoomButton extends StatelessWidget {
  const _ZoomButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
      shape: CircleBorder(side: BorderSide(color: Theme.of(context).dividerColor)),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurface),
        ),
      ),
    );
  }
}

/// Tiny square icon button used for the oscillator collapse toggle.
class _MiniIconButton extends StatelessWidget {
  const _MiniIconButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(5),
        side: BorderSide(color: Theme.of(context).dividerColor),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(icon, size: 16, color: Theme.of(context).colorScheme.onSurface),
        ),
      ),
    );
  }
}
