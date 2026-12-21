import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Trade P/L Live Activity on iPhone (Dynamic Island and Lock Screen; ios/LiveActivity). On only in builds made with
/// `--dart-define=LIVE_ACTIVITY=true` (Codemagic LIVE_ACTIVITY), which are also the only builds that carry the native
/// part. Everywhere else (web, Android, older builds) nothing here runs.
const bool kLiveActivityEnabled = bool.fromEnvironment('LIVE_ACTIVITY');

bool get liveActivityPlatform => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && kLiveActivityEnabled;

/// One open trade, as the activity shows it.
class LaTrade {
  const LaTrade({required this.symbol, required this.side, required this.volume, required this.pl});
  final String symbol;
  final String side;
  final double volume;
  final double pl;
}

double _r2(double v) => (v * 100).roundToDouble() / 100;

/// The activity's figures. Same shape and the same rules as the server's push (btrader
/// apps/trading-engine/src/live-activity.logic.ts buildLaState) and ContentState in Swift (BxTradeAttributes.swift):
/// total P/L, equity, number of trades, and up to three lines (symbol + side, largest P/L either way first). The
/// symbol is shown without the group suffix (XAUUSD.p -> XAUUSD), as the server sends it.
Map<String, Object> liveActivityState({
  required double equity,
  required String currency,
  required List<LaTrade> trades,
}) {
  var pl = 0.0;
  final bySym = <String, List<Object>>{}; // key -> [symbol, side, lots, pl]
  for (final t in trades) {
    final pnl = t.pl.isFinite ? t.pl : 0.0;
    pl += pnl;
    final side = t.side.toUpperCase() == 'SELL' ? 'SELL' : 'BUY';
    final sym = t.symbol.split('.').first;
    final k = '$sym|$side';
    final line = bySym.putIfAbsent(k, () => [sym, side, 0.0, 0.0]);
    line[2] = (line[2] as double) + (t.volume.isFinite ? t.volume : 0.0);
    line[3] = (line[3] as double) + pnl;
  }
  final lines = bySym.values.toList()..sort((a, b) => (b[3] as double).abs().compareTo((a[3] as double).abs()));
  return {
    'pl': _r2(pl),
    'equity': _r2(equity),
    'currency': currency.isEmpty ? 'USD' : currency,
    'count': trades.length,
    'lines': [
      for (final l in lines.take(3)) {'s': l[0], 'd': l[1], 'v': _r2(l[2] as double), 'p': _r2(l[3] as double)},
    ],
  };
}

/// The native side (channel `bx/live_activity`, ios/LiveActivity/BxLiveActivityBridge.swift). Every call is
/// best-effort: a failure only means no Live Activity, never an error on screen.
class LiveActivityChannel {
  LiveActivityChannel({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('bx/live_activity') {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'token' && call.arguments is Map) {
        final a = call.arguments as Map;
        final login = '${a['login'] ?? ''}';
        final token = '${a['token'] ?? ''}';
        if (login.isNotEmpty && token.isNotEmpty) _tokens.add((login: login, token: token));
      }
      return null;
    });
  }

  final MethodChannel _ch;
  final _tokens = StreamController<({String login, String token})>.broadcast();

  /// The activity's push token, whenever iOS gives or changes it.
  Stream<({String login, String token})> get tokens => _tokens.stream;

  Future<bool> supported() async {
    try {
      return await _ch.invokeMethod<bool>('supported') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> start(String login, Map<String, Object> state) => _call('start', {'login': login, 'state': state});
  Future<void> update(Map<String, Object> state) => _call('update', {'state': state});
  Future<void> end([Map<String, Object>? state]) => _call('end', {if (state != null) 'state': state});

  Future<void> _call(String method, Map<String, Object> args) async {
    try {
      await _ch.invokeMethod<void>(method, args);
    } catch (e) {
      debugPrint('[live-activity] $method: $e');
    }
  }
}
