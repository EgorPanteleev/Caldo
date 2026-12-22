import 'package:caldo_chat/caldo_chat.dart';
import 'package:test/test.dart';

void main() {
  test('a weekly Codex primary drops the stale secondary week', () {
    const snapshot = {
      'limits': [
        {'name': 'primary', 'used': 0.42, 'minutes': 10080},
        {'name': 'secondary', 'used': 0.3, 'minutes': 10080},
      ],
    };

    final limits = ChatUsage.of(snapshot)!.limits;
    expect(limits.map((limit) => limit.name), ['primary']);
    expect(limits.single.used, 0.42);
    expect(limits.single.span, 10080);
  });

  test('complete and partial account snapshots preserve their wire rules', () {
    final prior = [
      limitRow('primary', 0.4, minutes: 300),
      limitRow('secondary', 0.3, minutes: 10080),
    ];
    final current = [limitRow('primary', 0.42, minutes: 10080)];
    final fast = limitRow('five_hour', 0.6);
    final slow = limitRow('seven_day', 0.2);

    expect(mergeAccountLimits('codex', prior, current), current);
    expect(mergeAccountLimits('codex', current, prior), prior);
    expect(
      mergeAccountLimits('claude', [fast, limitRow('seven_day', 0.1)], [slow]),
      [fast, slow],
    );
  });

  test('an older snapshot merges without losing unknown wire fields', () {
    const before = {
      'input': 4,
      'working': 50,
      'model': 'old',
      'extra': true,
      'limits': [
        {'name': 'five_hour', 'used': 0.1},
        {'name': 'seven_day', 'used': 'unavailable'},
      ],
    };
    final merged = ChatUsage.merged(
      before,
      set: {'model': null, 'limitsAt': 1234},
      add: {'input': 2, 'working': 25, 'extra': 1},
    );
    final usage = ChatUsage.of(merged)!;

    expect(merged['extra'], isTrue);
    expect(usage.model, 'old');
    expect(usage.tokens, 6);
    expect(usage.working, const Duration(milliseconds: 75));
    expect(usage.limitsAt?.millisecondsSinceEpoch, 1234);
    expect(usage.limits.single.span, 300);
    expect(ChatUsage.of(before)!.limitsAt, isNull);
    expect(ChatUsage.of(null), isNull);
  });

  test('expired windows do not contribute usage or a future reset', () {
    final now = DateTime.now();
    final past = now.subtract(const Duration(days: 1));
    final future = now.add(const Duration(days: 1));
    final pastRow = limitRow(
      'five_hour',
      1.0,
      resets: past.millisecondsSinceEpoch / 1000,
    );
    final futureRow = limitRow(
      'seven_day',
      1.0,
      resets: future.millisecondsSinceEpoch / 1000,
    );
    final expired = UsageLimit.of(pastRow)!;
    final active = UsageLimit.of(futureRow)!;

    expect((expired.passed, expired.usedNow), (true, 0));
    expect((active.passed, active.usedNow), (false, 1));
    expect(liftedOf([pastRow], now), isNull);
    expect(liftedOf([pastRow, futureRow], now), active.resets);
  });
}
