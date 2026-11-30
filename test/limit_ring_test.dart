import 'package:caldo/mcp/usage.dart';
import 'package:caldo/widgets/chat_usage.dart';
import 'package:caldo/widgets/limit_ring.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final from = DateTime(2026, 11, 30, 12);
  final until = DateTime(2026, 11, 30, 17);

  test('the ring closes as the wait for the reset goes by', () {
    expect(LimitRing.shareOf(from, until, from), 0);
    expect(
      LimitRing.shareOf(from, until, DateTime(2026, 11, 30, 13)),
      closeTo(0.2, 1e-9),
    );
    expect(
      LimitRing.shareOf(from, until, DateTime(2026, 11, 30, 16, 30)),
      closeTo(0.9, 1e-9),
    );
    // Whole once the time has come, and never past it or before nothing.
    expect(LimitRing.shareOf(from, until, DateTime(2026, 11, 30, 18)), 1);
    expect(LimitRing.shareOf(from, until, DateTime(2026, 11, 30, 11)), 0);
    // Open while nothing says when; whole if it was due when it stopped.
    expect(LimitRing.shareOf(from, null, until), 0);
    expect(LimitRing.shareOf(until, from, until), 1);
  });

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
  });
}
