import 'package:caldo_worker/mcp/usage.dart';
import 'package:caldo/widgets/chat_usage.dart';
import 'package:caldo/widgets/limit_ring.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final from = DateTime(2026, 11, 30, 12);
  final until = DateTime(2026, 11, 30, 17);

  test('the ring closes as the limit\'s window goes by', () {
    // A five-hour window ending at 17:00 began at 12:00.
    const five = Duration(hours: 5);
    final at = DateTime(2026, 11, 30, 13);
    expect(LimitRing.shareOf(at, until, from, span: five), 0);
    expect(
      LimitRing.shareOf(at, until, DateTime(2026, 11, 30, 13), span: five),
      closeTo(0.2, 1e-9),
    );
    // Not started over when the chat is stamped again while held.
    expect(
      LimitRing.shareOf(
        DateTime(2026, 11, 30, 16),
        until,
        DateTime(2026, 11, 30, 16, 30),
        span: five,
      ),
      closeTo(0.9, 1e-9),
    );
    // Whole once the time has come, and never past it or before nothing.
    expect(LimitRing.shareOf(at, until, DateTime(2026, 11, 30, 18)), 1);
    expect(LimitRing.shareOf(at, until, DateTime(2026, 11, 30, 11)), 0);
    // Open while nothing says when; whole if it was due when it stopped.
    expect(LimitRing.shareOf(from, null, until), 0);
    expect(LimitRing.shareOf(until, from, until), 1);
  });

  test(
    'an unknown window is five hours if the reset was near, else a week',
    () {
      expect(
        LimitRing.shareOf(DateTime(2026, 11, 30, 15), until, from),
        closeTo(0, 1e-9),
      );
      // Stopped two days before a weekly reset, at 1 day 12 hours left:
      // five and a half of seven days have gone.
      final weekly = DateTime(2026, 12, 7, 12);
      expect(
        LimitRing.shareOf(
          DateTime(2026, 12, 5, 12),
          weekly,
          DateTime(2026, 12, 6),
        ),
        closeTo(5.5 / 7, 1e-9),
      );
    },
  );

  test('the reset is the worker\'s word, else the spent limit\'s', () {
    final usage = ChatUsage.of({
      'limits': [
        {'name': 'five_hour', 'used': 1.0, 'resets': 1800000000},
        {'name': 'seven_day', 'used': 0.4, 'resets': 1800500000},
      ],
    });
    expect(
      limitLifts(usage),
      DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000),
    );
    expect(limitLifts(usage, resets: until), until);
    expect(limitLifts(null), isNull);
    expect(limitSpan(usage), const Duration(hours: 5));
    // The worker's word for another time names some other window.
    expect(limitSpan(usage, resets: until), isNull);
    expect(limitSpan(null), isNull);
  });
}
