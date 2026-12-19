/// The four forex trading sessions, each 08:00-17:00 (Sydney 07:00-16:00) in its own city's local time, so the
/// hours follow each city's daylight-saving switch. Information for the client only: it decides nothing about
/// trading (whether a symbol can be traded is the symbol's own session, as before).
library;

class ForexSession {
  const ForexSession(this.name, this.openLocal, this.closeLocal, this.utcOffset);
  final String name;

  /// Opening and closing hour in the city's local time.
  final int openLocal;
  final int closeLocal;

  /// The city's UTC offset (hours) at a given instant, daylight saving included.
  final double Function(DateTime utc) utcOffset;

  /// This session's current or next window [open, close) in UTC, as seen at [utc].
  (DateTime, DateTime) windowAt(DateTime utc) {
    // The window that opens on the city's local "today", else the previous or next day's.
    for (final dayShift in const [-1, 0, 1]) {
      final local = utc.add(Duration(minutes: (utcOffset(utc) * 60).round()));
      final day = DateTime.utc(local.year, local.month, local.day + dayShift);
      final open = _toUtc(day, openLocal);
      final close = _toUtc(day, closeLocal);
      if (utc.isBefore(close)) return (open, close);
    }
    final local = utc.add(Duration(minutes: (utcOffset(utc) * 60).round()));
    final day = DateTime.utc(local.year, local.month, local.day + 2);
    return (_toUtc(day, openLocal), _toUtc(day, closeLocal));
  }

  DateTime _toUtc(DateTime localDay, int hour) {
    final naive = DateTime.utc(localDay.year, localDay.month, localDay.day, hour);
    // Offset of that local moment (evaluated near it, good on every day but the switch hour itself).
    return naive.subtract(Duration(minutes: (utcOffset(naive) * 60).round()));
  }

  bool isOpenAt(DateTime utc) {
    if (forexWeekendAt(utc)) return false;
    final (o, c) = windowAt(utc);
    return !utc.isBefore(o) && utc.isBefore(c);
  }
}

/// nth (1-based) Sunday of [month] in [year] (UTC date), or the last one when [n] is 0.
DateTime _sunday(int year, int month, int n) {
  if (n == 0) {
    final last = DateTime.utc(year, month + 1, 0);
    return DateTime.utc(year, month, last.day - (last.weekday % 7));
  }
  final first = DateTime.utc(year, month, 1);
  final toSunday = (7 - first.weekday % 7) % 7;
  return DateTime.utc(year, month, 1 + toSunday + (n - 1) * 7);
}

/// London: GMT, BST (+1) from the last Sunday of March 01:00 UTC to the last Sunday of October 01:00 UTC.
double londonOffset(DateTime utc) {
  final start = _sunday(utc.year, 3, 0).add(const Duration(hours: 1));
  final end = _sunday(utc.year, 10, 0).add(const Duration(hours: 1));
  return !utc.isBefore(start) && utc.isBefore(end) ? 1 : 0;
}

/// New York: EST (-5), EDT (-4) from the 2nd Sunday of March 02:00 local to the 1st Sunday of November 02:00 local.
double newYorkOffset(DateTime utc) {
  final start = _sunday(utc.year, 3, 2).add(const Duration(hours: 7)); // 02:00 EST
  final end = _sunday(utc.year, 11, 1).add(const Duration(hours: 6)); // 02:00 EDT
  return !utc.isBefore(start) && utc.isBefore(end) ? -4 : -5;
}

/// Sydney: AEST (+10), AEDT (+11) from the 1st Sunday of October 02:00 local to the 1st Sunday of April 03:00 local.
double sydneyOffset(DateTime utc) {
  final endThisYear = _sunday(utc.year, 4, 1).subtract(const Duration(hours: 16)); // 03:00 AEDT
  final startThisYear = _sunday(utc.year, 10, 1).subtract(const Duration(hours: 8)); // 02:00 AEST (day before, UTC)
  return utc.isBefore(endThisYear) || !utc.isBefore(startThisYear) ? 11 : 10;
}

double tokyoOffset(DateTime _) => 9;

final kForexSessions = <ForexSession>[
  ForexSession('Sydney', 7, 16, sydneyOffset),
  ForexSession('Tokyo', 9, 18, tokyoOffset),
  ForexSession('London', 8, 17, londonOffset),
  ForexSession('New York', 8, 17, newYorkOffset),
];

/// The forex week closes Friday 17:00 New York time and opens again Sunday 17:00 New York time.
bool forexWeekendAt(DateTime utc) {
  final ny = utc.add(Duration(hours: newYorkOffset(utc).round()));
  return switch (ny.weekday) {
    DateTime.saturday => true,
    DateTime.friday => ny.hour >= 17,
    DateTime.sunday => ny.hour < 17,
    _ => false,
  };
}

/// "3h 10m", "42 min", "1 min".
String shortDuration(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return '1 min';
  if (m < 60) return '$m min';
  final h = m ~/ 60, r = m % 60;
  if (h >= 24) return '${h ~/ 24}d ${h % 24}h';
  return r == 0 ? '${h}h' : '${h}h ${r}m';
}
