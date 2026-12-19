import 'package:burjex_portal/state/market_sessions.dart';
import 'package:flutter_test/flutter_test.dart';

ForexSession _s(String n) => kForexSessions.firstWhere((s) => s.name == n);

void main() {
  test('daylight saving switches', () {
    // 2026: UK 29 Mar - 25 Oct; US 8 Mar - 1 Nov; Sydney ends 5 Apr, starts 4 Oct.
    expect(londonOffset(DateTime.utc(2026, 3, 29, 0, 59)), 0);
    expect(londonOffset(DateTime.utc(2026, 3, 29, 1)), 1);
    expect(londonOffset(DateTime.utc(2026, 10, 25, 0, 59)), 1);
    expect(londonOffset(DateTime.utc(2026, 10, 25, 1)), 0);
    expect(newYorkOffset(DateTime.utc(2026, 3, 8, 6, 59)), -5);
    expect(newYorkOffset(DateTime.utc(2026, 3, 8, 7)), -4);
    expect(newYorkOffset(DateTime.utc(2026, 11, 1, 5, 59)), -4);
    expect(newYorkOffset(DateTime.utc(2026, 11, 1, 6)), -5);
    expect(sydneyOffset(DateTime.utc(2026, 1, 15)), 11);
    expect(sydneyOffset(DateTime.utc(2026, 6, 15)), 10);
    expect(sydneyOffset(DateTime.utc(2026, 12, 15)), 11);
  });

  test('London opens 08:00 London time, summer and winter', () {
    expect(_s('London').windowAt(DateTime.utc(2026, 12, 15, 6)).$1, DateTime.utc(2026, 12, 15, 8));
    expect(_s('London').windowAt(DateTime.utc(2026, 7, 15, 6)).$1, DateTime.utc(2026, 7, 15, 7));
  });

  test('New York 08:00-17:00 local = 13:00-22:00 UTC in winter', () {
    final (o, c) = _s('New York').windowAt(DateTime.utc(2026, 12, 15, 14));
    expect((o, c), (DateTime.utc(2026, 12, 15, 13), DateTime.utc(2026, 12, 15, 22)));
    expect(_s('New York').isOpenAt(DateTime.utc(2026, 12, 15, 14)), isTrue);
    expect(_s('New York').isOpenAt(DateTime.utc(2026, 12, 15, 22)), isFalse);
  });

  test('Sydney crosses midnight UTC', () {
    // Tue 15 Dec 2026, AEDT (+11): 07:00-16:00 local = Mon 20:00 - Tue 05:00 UTC.
    final (o, c) = _s('Sydney').windowAt(DateTime.utc(2026, 12, 14, 23));
    expect((o, c), (DateTime.utc(2026, 12, 14, 20), DateTime.utc(2026, 12, 15, 5)));
    expect(_s('Sydney').isOpenAt(DateTime.utc(2026, 12, 14, 23)), isTrue);
    expect(_s('Tokyo').isOpenAt(DateTime.utc(2026, 12, 15, 1)), isTrue);
    expect(_s('London').isOpenAt(DateTime.utc(2026, 12, 15, 1)), isFalse);
  });

  test('the next window when closed', () {
    final (o, _) = _s('London').windowAt(DateTime.utc(2026, 12, 15, 18));
    expect(o, DateTime.utc(2026, 12, 16, 8));
  });

  test('weekend: Friday 17:00 to Sunday 17:00 New York', () {
    // Fri 18 Dec 2026, EST: 17:00 NY = 22:00 UTC.
    expect(forexWeekendAt(DateTime.utc(2026, 12, 18, 21, 59)), isFalse);
    expect(forexWeekendAt(DateTime.utc(2026, 12, 18, 22)), isTrue);
    expect(forexWeekendAt(DateTime.utc(2026, 12, 19, 12)), isTrue);
    expect(forexWeekendAt(DateTime.utc(2026, 12, 20, 21, 59)), isTrue);
    expect(forexWeekendAt(DateTime.utc(2026, 12, 20, 22)), isFalse);
    expect(_s('London').isOpenAt(DateTime.utc(2026, 12, 19, 12)), isFalse, reason: 'Saturday');
  });

  test('short durations', () {
    expect(shortDuration(const Duration(seconds: 20)), '1 min');
    expect(shortDuration(const Duration(minutes: 42)), '42 min');
    expect(shortDuration(const Duration(minutes: 190)), '3h 10m');
    expect(shortDuration(const Duration(hours: 2)), '2h');
    expect(shortDuration(const Duration(hours: 50)), '2d 2h');
  });
}
