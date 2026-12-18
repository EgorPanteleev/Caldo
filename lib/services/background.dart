import 'dart:convert';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse;
import 'package:intl/date_symbol_data_local.dart';

import '../db/database.dart';
import '../models/task.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../utils/platform.dart';
import 'account.dart';
import 'attachments.dart';
import 'reminders.dart';
import 'sync.dart';
import 'today_widget.dart';
import 'updates.dart';

/// Changes made to a task from outside the app's screens: a reminder's
/// buttons, a tick on the home-screen widget, and a sync round run while the
/// app is closed.
///
/// Both run in an isolate of their own, which may be the only one there is —
/// the point of either is not having to open the app. So each does the whole
/// of what a change needs for itself: writes the task, puts its one alarm
/// right, and redraws the widget. If the app is open after all, it is told,
/// and reads its lists back.
class Background {
  Background._();

  static const _port = 'caldo/changed';

  /// Bumped in the app's own isolate when a task was changed from outside
  /// it. `TaskProvider` listens.
  static final changed = ValueNotifier<int>(0);

  /// Starts listening for changes made elsewhere. From `main`, and only
  /// there: a name registered twice is refused, and the widget tests never
  /// have anything to hear.
  static void listen() {
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_port);
    IsolateNameServer.registerPortWithName(port.sendPort, _port);
    port.listen((_) => changed.value++);
  }

  static bool _prepared = false;

  /// What a fresh isolate needs before it can touch a task: plugins, the
  /// alarm service, and the settings that decide what an alarm says and
  /// when. Settings are read again every time, since this isolate can
  /// outlive a change made to them in the app.
  static Future<void> _prepare() async {
    // A desktop answers a reminder's buttons in the app itself, where all
    // of this was done as it started — and where registering the plugins a
    // second time swaps the one that shows notifications for one that was
    // never started: every reminder after the first button pressed was
    // dropped without a word.
    if (onDesktop) return;
    if (!_prepared) {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      await initializeDateFormatting();
      TodayWidget.enable();
      _prepared = true;
    }
    // A previous attempt may have prepared the engine but failed to book
    // reminders. The next background job can retry initialization.
    await Reminders.instance.init();
    await SettingsProvider.prime();
  }

  /// Has [change] write the task with [id], when there still is one, and
  /// follows it through: its alarm, the widget, and the app if it is open.
  /// [change] returns the task as it now stands.
  static Future<void> _change(
    int id,
    Future<Task?> Function(AppDatabase db, Task task) change,
  ) async {
    await _prepare();
    final db = AppDatabase.instance;
    final task = await db.getTask(id);
    final tasks = TaskProvider();
    await tasks.loadLists();
    // Read first, so a snoozed task comes back lit in its group's colour.
    Reminders.instance.lists = tasks.lists;
    if (task == null) {
      await Reminders.instance.dismiss(id);
    } else {
      final fresh = await change(db, task) ?? await db.getTask(id);
      if (fresh == null) {
        await Reminders.instance.dismiss(id);
      } else {
        await Reminders.instance.reset(fresh);
      }
    }
    await tasks.readAgenda();
    await TodayWidget.publish(tasks.agenda);
    // It listens for changes made outside the app for as long as it lives,
    // which on a desktop, where this runs in the app, would be for good.
    tasks.dispose();
    IsolateNameServer.lookupPortByName(_port)?.send(null);
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  /// A reminder's Done: ticks the task off, unless it already is.
  static Future<void> complete(int id, {String? occurrence}) =>
      _change(id, (db, _) => db.setDone(id, occurrence, done: true, now: _now));

  /// A reminder's Snooze: announces the task again [minutes] from now.
  static Future<void> snooze(int id, int minutes) =>
      _change(id, (db, task) async {
        if (task.done) return task;
        final snoozed = task.copyWith(
          snoozedUntil: DateTime.now()
              .add(Duration(minutes: minutes))
              .millisecondsSinceEpoch,
        );
        await db.update(snoozed);
        return snoozed;
      });

  /// A tick on the widget, which takes a tick back as well as making one —
  /// the widget has no Undo, and a second tap is how a slip is put right.
  ///
  /// [done] is what the widget's box now shows, where it is a box (Android
  /// 12 on): the task is made to match it rather than turned over, so two
  /// taps in quick succession end where the box ended, whatever order their
  /// writes land in.
  static Future<void> toggle(int id, {bool? done, String? occurrence}) =>
      _change(
        id,
        (db, task) =>
            db.setDone(id, occurrence, done: done ?? !task.done, now: _now),
      );

  /// A sync round with the app closed (`DailySync.kt`); says whether the
  /// server was reached, so Android tries again soon if not. [attachments]
  /// is where the files attached to tasks are kept, for carrying them too.
  ///
  /// What came down is followed through as a tick is: the alarm of each
  /// task it touched, one by one — a full re-set would take down every
  /// notification showing — and the widget.
  static Future<bool> sync({String? attachments}) async {
    await _prepare();
    Attachments.instance.dir ??= attachments;
    final store = Sync.instance.store..touchedTasks.clear();
    final (:reached, :changed) = await Account.instance.syncOnce();
    final touched = {...store.touchedTasks};
    store.touchedTasks.clear();
    if (!changed) return reached;
    final db = AppDatabase.instance;
    final tasks = TaskProvider();
    await tasks.loadLists();
    Reminders.instance.lists = tasks.lists;
    for (final id in touched) {
      final task = await db.getTask(id);
      if (task == null) {
        await Reminders.instance.dismiss(id);
      } else {
        await Reminders.instance.reset(task);
      }
    }
    await tasks.readAgenda();
    await TodayWidget.publish(tasks.agenda);
    tasks.dispose();
    return reached;
  }

  /// Android changed zones while Caldo may be closed. Rebuild the alarm
  /// times and widget from the same civil dates in the new zone.
  static Future<bool> refreshDates() async {
    await _prepare();
    if (await Reminders.instance.refreshZone() == null) return false;
    final tasks = TaskProvider();
    final bool booked;
    try {
      await tasks.loadLists();
      booked = await tasks.start(rebookPending: true);
    } finally {
      tasks.dispose();
    }
    IsolateNameServer.lookupPortByName(_port)?.send(null);
    return booked;
  }
}

/// What a reminder's buttons call, on the notification plugin's own isolate.
@pragma('vm:entry-point')
Future<void> onReminderAction(NotificationResponse response) async {
  final id = response.id;
  if (id == null) return;
  final action = response.actionId;
  try {
    // Dismiss has nothing to write: the notification is gone by the time
    // this runs, and the task stays as it was.
    if (action == Reminders.done) {
      await Background.complete(
        id,
        occurrence: _reminderOccurrence(response.payload),
      );
    } else if (Reminders.snoozes[action] case final minutes?) {
      await Background.snooze(id, minutes);
    }
  } catch (error, stack) {
    debugPrint('Reminder action $action on $id failed: $error\n$stack');
  }
}

String? _reminderOccurrence(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  try {
    final words = jsonDecode(payload);
    return words is Map && words['occurrence'] is String
        ? words['occurrence'] as String
        : null;
  } on FormatException {
    return null;
  }
}

/// Where Android's headless engine begins. It answers the widget, syncs,
/// and checks for releases while the app is closed.
/// It answers one request at a time, in the order they were made: a second
/// tap landing while the first is still being written would otherwise
/// redraw the widget from a read taken before the first was done.
@pragma('vm:entry-point')
Future<void> widgetMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('caldo/headless');
  var queue = Future<void>.value();
  channel.setMethodCallHandler((call) {
    Object? answer;
    final answered = queue.then((_) async {
      final args = call.arguments as Map;
      if (call.method == 'toggle') {
        await Background.toggle(
          args['id'] as int,
          done: args['done'] as bool?,
          occurrence: args['occurrence'] as String?,
        );
      } else if (call.method == 'sync') {
        answer = await Background.sync(
          attachments: args['attachments'] as String?,
        );
      } else if (call.method == 'refreshDates') {
        answer = await Background.refreshDates();
      } else if (call.method == 'updateNotice') {
        await SettingsProvider.prime();
        answer = await Updates.backgroundNotice(args.cast<String, Object?>());
      }
    });
    queue = answered.catchError((Object error, StackTrace stack) {
      debugPrint('Headless ${call.method} failed: $error\n$stack');
    });
    return queue.then((_) => answer);
  });
  await channel.invokeMethod<void>('ready');
}
