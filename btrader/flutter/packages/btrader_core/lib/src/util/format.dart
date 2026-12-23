import 'package:intl/intl.dart';

final _money = NumberFormat('#,##0.00');
final _dt = DateFormat('MMM d, HH:mm');
final _hms = DateFormat('HH:mm:ss');

String money(num v) => _money.format(v);

/// MT5 groups thousands with a space ("2 918.89"), not a comma.
String mt5Money(num v) => money(v).replaceAll(',', ' ');
String price(num v, int digits) => v.toStringAsFixed(digits);
String pct(num v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(2)}%';
/// The trade server's UTC offset in seconds (the gateway's `BROKER_UTC_OFFSET_SEC`), set by
/// `brokerOffsetSecProvider` once known. Every time shown to a user is on this clock, 24-hour, as
/// MT5 shows it — never the phone's time zone or 12-hour setting, so all users see the same times.
int serverUtcOffsetSec = 0;

/// The server's clock minus this device's clock (ms), measured against the gateway (`/market/clock`); null until measured.
/// A phone whose clock is wrong must not decide which candles are missing.
int? serverClockSkewMs;

/// Server time now (epoch ms): this device's clock corrected by [serverClockSkewMs].
int serverNowMs() => DateTime.now().millisecondsSinceEpoch + (serverClockSkewMs ?? 0);

/// [d] as a wall-clock time on the trade server (fields read as server time; the value is UTC-flagged).
DateTime serverTime(DateTime d) => d.toUtc().add(Duration(seconds: serverUtcOffsetSec));

String dateTime(DateTime d) => _dt.format(serverTime(d));
String hms(DateTime d) => _hms.format(serverTime(d));

/// MT5's date and time: 2026.12.21 17:18:29, server time.
String mt5DateTime(DateTime d) {
  final t = serverTime(d);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}.${two(t.month)}.${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

/// MT5 "big figure" price split: the bulk of the number is normal-size, the two
/// pip digits are enlarged, and (for 3/5-digit fractional-pip symbols) the last
/// digit is a small superscript. e.g. 1.10379 → normal "1.10", big "37", sup "9".
class BigFigure {
  final String normal;
  final String big;
  final String sup;
  const BigFigure(this.normal, this.big, this.sup);
}

BigFigure mt5Price(num value, int digits) {
  final s = value.toStringAsFixed(digits);
  final hasSup = digits == 3 || digits == 5; // fractional-pip brokers
  final sup = hasSup ? s.substring(s.length - 1) : '';
  final head = hasSup ? s.substring(0, s.length - 1) : s;
  final big = head.length >= 2 ? head.substring(head.length - 2) : head;
  final normal = head.length >= 2 ? head.substring(0, head.length - 2) : '';
  return BigFigure(normal, big, sup);
}
