import 'dart:async';

/// Orders foreground startup effects around the desktop updater's trial.
/// The platform adapters own plugin setup and the sync engine's session lease.
class AppStartup {
  const AppStartup({
    required this.recoverSettings,
    required this.initReminders,
    required this.takeReminderLaunch,
    required this.listenToKeyboard,
    required this.enableUpdates,
    required this.bindForeground,
    required this.enableAccount,
    required this.enableTaskDispatches,
    required this.enableDeviceCalendars,
    required this.prepareAttachments,
    required this.sweepAttachments,
    required this.refreshAgenda,
    required this.checkUpdates,
  });

  final Future<void> Function() recoverSettings;
  final Future<void> Function() initReminders;
  final Future<void> Function() takeReminderLaunch;
  final void Function() listenToKeyboard;
  final void Function() enableUpdates;
  final void Function() bindForeground;
  final Future<void> Function() enableAccount;
  final void Function() enableTaskDispatches;
  final void Function() enableDeviceCalendars;
  final Future<void> Function() prepareAttachments;
  final Future<void> Function() sweepAttachments;
  final void Function() refreshAgenda;
  final void Function() checkUpdates;

  Future<void> beforeFirstFrame({required bool trial}) async {
    if (!trial) {
      await _prepareReminders();
      await takeReminderLaunch();
    }
    listenToKeyboard();
    if (!trial) enableUpdates();
    bindForeground();
    if (!trial) await _enableSync();
    enableDeviceCalendars();
    await prepareAttachments();
    if (!trial) unawaited(sweepAttachments());
  }

  Future<void> afterTrialAcceptance(Future<void> acceptance) async {
    await acceptance;
    await _prepareReminders();
    // The shell may already have read the agenda while reminders were off.
    refreshAgenda();
    enableUpdates();
    checkUpdates();
    await _enableSync();
    await sweepAttachments();
  }

  Future<void> _prepareReminders() async {
    await recoverSettings();
    await initReminders();
  }

  Future<void> _enableSync() async {
    await enableAccount();
    enableTaskDispatches();
  }
}

/// Prepares a background isolate once, then reloads the alarm settings for
/// each job. Foreground services and session ownership belong to the caller.
class BackgroundStartup {
  BackgroundStartup({
    required this.prepareEngine,
    required this.initReminders,
    required this.reloadSettings,
  });

  final Future<void> Function() prepareEngine;
  final Future<void> Function() initReminders;
  final Future<void> Function() reloadSettings;
  bool _prepared = false;

  Future<void> prepare() async {
    if (!_prepared) {
      await prepareEngine();
      _prepared = true;
    }
    await initReminders();
    await reloadSettings();
  }
}
