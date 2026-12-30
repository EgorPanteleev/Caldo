import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Run with the isolated Android benchmark package and tool/perf.sh.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android activity channels answer Flutter calls', (tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    const backups = MethodChannel('caldo/backup');
    const calendars = MethodChannel('caldo/calendars');
    const updates = MethodChannel('caldo/updates');
    const widget = MethodChannel('caldo/widget');
    const reminders = MethodChannel('caldo/reminder');
    const sync = MethodChannel('caldo/sync');
    const push = MethodChannel('caldo/push');
    const carry = MethodChannel('caldo/carry');
    const ime = EventChannel('caldo/ime');

    final cache = await backups.invokeMethod<String>('cache');
    expect(cache, isNotEmpty);
    expect(await calendars.invokeMethod<bool>('permitted'), isA<bool>());
    expect(await calendars.invokeListMethod<Object?>('calendars'), isA<List>());
    final events = await calendars.invokeListMethod<Object?>('events', {
      'from': 0,
      'to': 0,
    });
    expect(events, isEmpty);

    final info = await updates.invokeMapMethod<String, Object?>('info');
    expect(info, containsPair('dir', '$cache/updates'));
    expect(
      await updates.invokeMapMethod<String, String>('takeUpdateAction'),
      isNull,
    );
    expect(await widget.invokeMethod<Object?>('take'), isNull);
    expect(await reminders.invokeMethod<bool>('covered'), isFalse);
    expect(await reminders.invokeMethod<bool>('canFullScreen'), isA<bool>());
    expect(await sync.invokeMethod<bool>('foregroundReady'), isTrue);
    // Caldo no longer handles chat visibility.
    await expectLater(
      push.invokeMethod<void>('looking'),
      throwsA(isA<MissingPluginException>()),
    );
    expect(await carry.invokeMethod<Object?>('disarm'), isNull);

    final insets = await ime.receiveBroadcastStream().first.timeout(
      const Duration(seconds: 5),
    );
    expect(insets, containsPair('carries', true));
    expect(insets, containsPair('reach', isA<num>()));
    await expectLater(
      backups.invokeMethod<void>('unknown'),
      throwsA(isA<MissingPluginException>()),
    );

    binding.reportData = {'android_channels': 'passed'};
  });
}
