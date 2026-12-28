import 'dart:async';
import 'dart:convert';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/worker_setup.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/sealing.dart';
import 'package:caldo/services/worker_pairing.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart' show SHA256Digest;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the Linux worker can locate and open an invitation', () {
    final code = WorkerPairing('23456789ABCDEFGHJKLM');
    expect(
      code.locator,
      '55e7fd5ab7470c98923b3a23860ef59397cb5993791b049061f91a4cab7d5162',
    );
    final key = SHA256Digest().process(
      utf8.encode('caldo-worker-v1/key/${code.code}'),
    );
    const fixture =
        'AAAAAAAAAAAAAAAADY3MTqdHHvH7bXmoQzYunhXueNAolFWZxA/7NBxOrg==';
    expect(
      Sealing.openText(key, fixture, bound: code.locator),
      'fixture-refresh',
    );
    expect(
      Sealing.openText(key, code.seal('fresh'), bound: code.locator),
      'fresh',
    );
    expect(
      WorkerPairing.generate().code,
      matches(RegExp(r'^[2-9A-HJ-NP-Z]{20}$')),
    );
  });

  testWidgets('setup is reachable before and after the first worker', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final agents = Agents.instance
      ..signedInForTest = true
      ..loaded = true;
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..workers = const []
        ..loaded = false;
    });
    final s = S.forCode('en');
    Future<void> open(Widget home) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          localizationsDelegates: const [S.delegate],
          theme: AppTheme.dark(AppAccent.presets.first),
          home: home,
        ),
      );
      await tester.pumpAndSettle();
    }

    await open(const AgentsScreen());
    await tester.tap(find.text(s.workerSetup));
    await tester.pumpAndSettle();
    expect(find.byType(WorkerSetup), findsOneWidget);
    agents.workers = [
      AgentWorker.fromJson({
        'id': 'desk',
        'name': 'Desk',
        'seen_at': DateTime.now().toIso8601String(),
      }),
    ];
    await open(const WorkersScreen());
    await tester.tap(find.text(s.agentWorkers));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(s.workerSetup));
    await tester.pumpAndSettle();
    expect(find.byType(WorkerSetup), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'pairing clears the password, reports failure and expires on a small phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final s = S.forCode('en');
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [S.delegate],
          theme: AppTheme.dark(AppAccent.presets.first),
          home: WorkerSetup(
            offer: (secret) async {
              expect(secret, 'password');
              if (++attempts == 1) throw StateError('offline');
              return WorkerPairing('23456789ABCDEFGHJKLM');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> submit() async {
        await tester.enterText(find.byType(TextField), 'password');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      await submit();
      expect(find.text(s.workerPairFailed), findsOneWidget);
      expect(find.text('password'), findsNothing);
      await submit();
      expect(find.text('2345'), findsOneWidget);
      await tester.pump(const Duration(minutes: 3));
      await tester.pumpAndSettle();
      expect(find.text('2345'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    },
  );
  const channel = MethodChannel('caldo/workerBluetooth');
  const code = '23456789ABCDEFGHJKLM';
  const address = '01:23:45:67:89:AB';
  final words = S.forCode('en');

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> openPairing(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) handle,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handle);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: WorkerSetup(offer: (_) async => WorkerPairing(code)),
      ),
    );
    await tester.enterText(find.byType(TextField), 'private');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'choose a paired computer and confirm before sending just the code',
    (tester) async {
      final calls = <String>[];
      await openPairing(tester, (call) async {
        calls.add(call.method);
        if (call.method == 'devices') return {address: 'Desk', 'other': 'Desk'};
        expect(call.arguments, {'address': address, 'code': code});
        return true;
      });
      expect(calls, isEmpty);
      await tap(tester, words.workerBluetooth);
      await tap(tester, address);
      expect(calls, ['devices']);
      await tap(tester, words.workerSendCode);
      expect(calls, ['devices', 'send']);
      expect(find.text(words.workerPaired), findsOneWidget);
      expect(find.text('2345'), findsNothing);
      await tester.pump(const Duration(minutes: 4));
      expect(find.text(words.workerPaired), findsOneWidget);
    },
  );

  testWidgets(
    'denied permission or lost confirmation leaves manual pairing available',
    (tester) async {
      var denied = true;
      await openPairing(tester, (call) async {
        if (denied) throw PlatformException(code: 'permission');
        return call.method == 'devices' ? {address: 'Desk'} : false;
      });
      await tap(tester, words.workerBluetooth);
      expect(find.text(words.workerBluetoothFailed), findsOneWidget);
      expect(find.text('2345'), findsOneWidget);
      denied = false;
      await tap(tester, words.workerBluetooth);
      await tap(tester, address);
      await tap(tester, words.workerSendCode);
      expect(find.text(words.workerBluetoothFailed), findsOneWidget);
      expect(find.text('2345'), findsOneWidget);
      await tester.pump(const Duration(minutes: 3));
      await tester.pumpAndSettle();
      expect(find.text('2345'), findsNothing);
    },
  );

  testWidgets('expiry closes pending Bluetooth send and ignores a late reply', (
    tester,
  ) async {
    final pending = Completer<bool>();
    var cancelled = false;
    await openPairing(tester, (call) async {
      if (call.method == 'devices') return {address: 'Desk'};
      if (call.method == 'send') return pending.future;
      cancelled = call.method == 'cancel';
      return null;
    });
    await tap(tester, words.workerBluetooth);
    await tap(tester, address);
    await tap(tester, words.workerSendCode);
    await tester.pump(const Duration(minutes: 3));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text(words.workerPaired), findsNothing);
  });
}
