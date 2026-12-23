import 'dart:async';

import 'package:caldo/services/app_startup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const normal = [
    'recover settings',
    'initialize reminders',
    'take reminder launch',
    'listen to keyboard',
    'enable updates',
    'bind foreground',
    'enable account',
    'enable dispatches',
    'enable device calendars',
    'prepare attachments',
    'sweep attachments',
  ];
  const trial = [
    'listen to keyboard',
    'bind foreground',
    'enable device calendars',
    'prepare attachments',
  ];

  test('normal launch binds foreground before account and dispatch', () async {
    final calls = <String>[];
    final opening = Completer<void>();
    final entered = Completer<void>();
    final sweeping = Completer<void>();
    final startup = _app(
      calls,
      open: () {
        entered.complete();
        return opening.future;
      },
      sweep: () => sweeping.future,
    );

    final ready = startup.beforeFirstFrame(trial: false);
    await entered.future;
    expect(calls, normal.take(7));
    opening.complete();
    await ready;
    expect(calls, normal);
    expect(sweeping.isCompleted, isFalse);
    sweeping.complete();
  });

  test('trial opens the shell before acceptance and effects', () async {
    final calls = <String>[];
    final startup = _app(calls);
    final acceptance = Completer<void>();

    await startup.beforeFirstFrame(trial: true);
    final ready = startup.afterTrialAcceptance(acceptance.future);
    expect(calls, trial);

    acceptance.complete();
    await ready;
    expect(calls, [
      ...trial,
      'recover settings',
      'initialize reminders',
      'refresh agenda',
      'enable updates',
      'check updates',
      'enable account',
      'enable dispatches',
      'sweep attachments',
    ]);
  });

  test('a rejected trial never starts effects before a fresh launch', () async {
    final calls = <String>[];
    final startup = _app(calls);

    await startup.beforeFirstFrame(trial: true);
    await expectLater(
      startup.afterTrialAcceptance(Future.error(StateError('rejected'))),
      throwsStateError,
    );
    expect(calls, trial);
    calls.clear();

    await _app(calls).beforeFirstFrame(trial: false);
    expect(calls, normal);
  });

  test('failed account setup cannot start dispatches or the sweep', () async {
    final calls = <String>[];
    final startup = _app(calls, open: () async => throw StateError('account'));

    await expectLater(startup.beforeFirstFrame(trial: false), throwsStateError);
    expect(calls, normal.take(7));
  });

  test('background jobs retry reminders and reload settings per job', () async {
    final calls = <String>[];
    var reminderAttempts = 0;
    final startup = BackgroundStartup(
      prepareEngine: () async => calls.add('prepare engine'),
      initReminders: () async {
        calls.add('initialize reminders');
        if (++reminderAttempts == 1) throw StateError('reminders');
      },
      reloadSettings: () async => calls.add('reload settings'),
    );

    await expectLater(startup.prepare(), throwsStateError);
    await startup.prepare();
    await startup.prepare();
    expect(calls, [
      'prepare engine',
      'initialize reminders',
      'initialize reminders',
      'reload settings',
      'initialize reminders',
      'reload settings',
    ]);
  });
}

AppStartup _app(
  List<String> calls, {
  Future<void> Function()? open,
  Future<void> Function()? sweep,
}) => AppStartup(
  recoverSettings: () async => calls.add('recover settings'),
  initReminders: () async => calls.add('initialize reminders'),
  takeReminderLaunch: () async => calls.add('take reminder launch'),
  listenToKeyboard: () => calls.add('listen to keyboard'),
  enableUpdates: () => calls.add('enable updates'),
  bindForeground: () => calls.add('bind foreground'),
  enableAccount: () async {
    calls.add('enable account');
    await open?.call();
  },
  enableTaskDispatches: () => calls.add('enable dispatches'),
  enableDeviceCalendars: () => calls.add('enable device calendars'),
  prepareAttachments: () async => calls.add('prepare attachments'),
  sweepAttachments: () async {
    calls.add('sweep attachments');
    await sweep?.call();
  },
  refreshAgenda: () => calls.add('refresh agenda'),
  checkUpdates: () => calls.add('check updates'),
);
