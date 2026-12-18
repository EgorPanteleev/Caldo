import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    hide Priority;
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    as fln
    show Priority;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../l10n/strings.dart';
import '../models/special_day.dart';
import '../models/task.dart';
import '../models/task_list.dart';
import '../providers/task_provider.dart' show TaskProvider, dayOf, daysBetween;
import '../theme/app_theme.dart' show AppColors;
import '../utils/dates.dart';
import '../utils/days.dart' show CivilDate;
import '../utils/platform.dart';
import 'background.dart';
import 'desktop.dart';

/// Puts a notification on each dated task, at the minute it is due.
///
/// Android holds scheduled notifications itself, so the app does not have to
/// be running — but it also forgets them on a reboot or an update, which is
/// what the boot receiver in the manifest is there to undo.
///
/// A desktop holds nothing for a program that is not running, and its
/// notifications cannot be booked ahead at all. There the alarms are kept
/// here and put up as they fall due ([_Alarm], [_arm]) — while Caldo is
/// open, which is the cost: shut, it reminds of nothing, and what fell due
/// meanwhile is simply overdue when it is next opened.
///
/// Everything here is a no-op until [init] has been through. That is what lets
/// the widget tests drive the real providers: nothing in a test has a platform
/// to answer the plugin's channels, and a reminder that quietly does not get
/// set is a far better failure there than a crash on every save.
class Reminders {
  Reminders._();

  static final Reminders instance = Reminders._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _ready = false;
  bool _enabled = true;

  /// Minutes past midnight an all-day task is announced at. A task with no
  /// time of day still has to be mentioned at some point in the day, and
  /// midnight is the one hour nobody wants to hear about it.
  int _allDayMinutes = 9 * 60;

  /// Minutes ahead of its time a timed task is announced, unless it says
  /// otherwise for itself (`Task.remindBefore`).
  int _lead = 0;

  /// Whether exact alarms are allowed. Without them Android is free to batch a
  /// reminder into whenever it next wakes up, which can be an hour late.
  bool _exact = true;

  /// What the alarms currently standing were set from, so a change of settings
  /// can re-set them against the same tasks.
  List<Task> _last = const [];
  List<SpecialDay> _lastDays = const [];
  bool _synced = false;

  /// Where a special day's alarm ids start: they share the plugin with the
  /// tasks', which are the tasks' own ids and so small, and still fit the
  /// 32 bits Android keeps one in.
  static const specialBase = 2000000000;

  /// The alarms this run of the app has set, by task id, each with what it
  /// was set to say and when — so a sync only touches the ones that changed.
  /// Null until the first sync, which clears whatever an earlier run left.
  Map<int, String>? _standing;

  /// How far ahead reminders are set — the same window the agenda loads, since
  /// that is what they are set from. Android caps how many alarms one app may
  /// hold, and a task two months out does not need its alarm booked today:
  /// every save re-syncs, so the window keeps moving forward on its own.
  static const _horizon = Duration(days: TaskProvider.agendaDays + 1);

  /// The most alarms held at once, soonest first.
  static const _limit = 60;

  static const _channelId = 'caldo_reminders';

  /// The buttons on a reminder, by the id the plugin hands back.
  ///
  /// Android draws three at most, so the notification carries Done, the
  /// shorter snooze and Dismiss, which takes the reminder away and leaves
  /// the task as it was (asked for by name, beside snooze). The full-screen
  /// page has room for both snoozes: what "later" means depends on what was
  /// interrupted.
  static const done = 'done';
  static const dismissed = 'dismiss';
  static const snoozes = {'snooze-15': 15, 'snooze-60': 60};

  /// The task whose reminder was tapped with the phone in use, for the
  /// shell to open its form. Set back to null once it has been taken.
  static final opened = ValueNotifier<int?>(null);

  /// The activity's side of a reminder: whether it is up over the lock
  /// screen (`ReminderCover`), and whether Android lets it be.
  static const _lock = MethodChannel('caldo/reminder');

  bool get ready => _ready;

  /// The groups the tasks are in, for the colour the full-screen reminder is
  /// lit in — a task's own, or else its group's. Handed over by whoever
  /// holds them: the app's provider, or the isolate answering a button.
  List<TaskList> lists = const [];

  int _colourOf(Task task) {
    final list = lists.where((l) => l.id == task.listId).firstOrNull;
    return colorOfTask(task, list, fallback: AppColors.accent).toARGB32();
  }

  /// Whether a reminder takes the whole screen when the phone is locked,
  /// the way an alarm does. Android decides: in use, the phone shows it as
  /// a notification across the top instead.
  bool _fullScreen = true;

  /// A reminder opened the app. Over the lock screen the activity has put
  /// it up full screen itself and there is nothing for the app to do; with
  /// the phone in use, it was a tap, and the task is opened.
  static Future<void> _onOpened(NotificationResponse response) async {
    final id = response.id;
    // A button, which only a desktop answers here: Android runs a
    // reminder's buttons on an isolate of their own, app open or not, and a
    // desktop has only the app.
    if (response.notificationResponseType ==
        NotificationResponseType.selectedNotificationAction) {
      await onReminderAction(response);
      return;
    }
    if (id == null) return;
    try {
      if (await _lock.invokeMethod<bool>('covered') == true) return;
    } on MissingPluginException {
      // No activity to have covered anything.
    }
    opened.value = id;
  }

  /// Whether the app was started by a reminder, and if so, which; from
  /// `main` alone, since only the app's own process was started by one.
  Future<void> takeLaunch() async {
    // A desktop's notification cannot start the program: it is put up by
    // the program, and gone when that is.
    if (!_ready || onDesktop) return;
    try {
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && response != null) {
        _onOpened(response);
      }
    } catch (error, stack) {
      debugPrint('Could not read the launch: $error\n$stack');
    }
  }

  /// Whether Android lets a reminder take the screen. Granted on install to
  /// an app that is not from the Play Store, but Android 14 lets it be taken
  /// away, and some phones' own builds start with it taken. True where
  /// there is nothing to ask, so nothing offers to fix it.
  Future<bool> canFullScreen() async {
    if (!_ready) return true;
    try {
      return await _lock.invokeMethod<bool>('canFullScreen') ?? true;
    } on MissingPluginException {
      return true;
    }
  }

  /// Opens the page in Android's settings where reminders are allowed to
  /// take the screen, if they are not already.
  Future<void> requestFullScreen() async {
    if (await canFullScreen()) return;
    try {
      await _lock.invokeMethod<bool>('allowFullScreen');
    } catch (error, stack) {
      debugPrint('Could not ask for full screen: $error\n$stack');
    }
  }

  /// Starts the plugin and works out which zone the device keeps time in.
  /// A civil reminder is resolved in that zone before a UTC alarm is booked.
  Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));

      // The buttons are answered on an isolate of their own, whether or not
      // the app is open: they are meant to be pressed without opening it.
      await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings(
            '@drawable/ic_notification',
          ),
          linux: LinuxInitializationSettings(
            // What clicking the notification itself is called, where a
            // desktop shows that at all.
            defaultActionName: 'Caldo',
            defaultIcon: switch (onDesktop ? Desktop.icon : null) {
              final icon? => FilePathLinuxIcon(icon),
              null => null,
            },
          ),
        ),
        onDidReceiveBackgroundNotificationResponse: onReminderAction,
        onDidReceiveNotificationResponse: _onOpened,
      );

      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await android?.createNotificationChannel(
        AndroidNotificationChannel(
          _channelId,
          S.current.reminderChannel,
          description: S.current.reminderChannelHint,
          importance: Importance.high,
        ),
      );
      _exact = await android?.canScheduleExactNotifications() ?? false;
      _ready = true;
    } catch (error, stack) {
      // A device that will not have us is not a reason to fail to start: the
      // app works without reminders, it just does not nudge.
      debugPrint('Reminders unavailable: $error\n$stack');
      _ready = false;
    }
  }

  /// An engine can stay alive through a change in the system's named zone.
  /// Null means the zone could not be read, rather than that it is unchanged.
  Future<bool?> refreshZone() async {
    if (!_ready) return null;
    try {
      final zone = await FlutterTimezone.getLocalTimezone();
      if (zone.identifier == tz.local.name) return false;
      tz.setLocalLocation(tz.getLocation(zone.identifier));
      return true;
    } catch (error, stack) {
      debugPrint('Could not refresh the timezone: $error\n$stack');
      return null;
    }
  }

  /// Reads again whether exact alarms are allowed, and if that has changed,
  /// sets every alarm again in the new mode. Asked on each return to the
  /// app: the page Android opens to allow them is left by coming back, and
  /// read only at start, a permission given there did nothing until Caldo
  /// was next started from cold.
  Future<void> recheckExact() async {
    if (!_ready) return;
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final exact = await android?.canScheduleExactNotifications() ?? false;
      if (exact == _exact) return;
      _exact = exact;
    } catch (error, stack) {
      debugPrint('Could not read the alarm permission: $error\n$stack');
      return;
    }
    // What each alarm was set with includes the mode, so all are set again.
    if (_synced) await sync(_last);
  }

  /// Asks for permission to post notifications, which Android 13 and later
  /// will not give without being asked. Returns whether we have it.
  Future<bool> requestPermission() async {
    if (!_ready) return false;
    // A desktop shows what it is sent, and has nobody to ask.
    if (onDesktop) return true;
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    final granted = await android?.requestNotificationsPermission() ?? false;
    if (granted && !_exact) {
      // Worth one ask: without it the alarm still arrives, just not on time.
      _exact = await android?.requestExactAlarmsPermission() ?? false;
    }
    return granted;
  }

  /// Takes the settings that decide whether and when anything is announced,
  /// and re-sets what is already standing against them.
  ///
  /// The re-set is the point. Settings and the agenda load at the same time
  /// when the app starts, and whichever lands first wins: if the tasks got
  /// there first, every alarm was worked out against the default hour, and an
  /// all-day task would have gone on announcing itself at nine however many
  /// times the hour had been changed in Settings.
  /// Sets the alarms again from the tasks they were last set from — for a
  /// change in how they are worded rather than in when they go off, such as
  /// the clock times are written on.
  Future<void> refresh() async {
    if (_synced) await sync(_last, days: _lastDays);
  }

  Future<void> configure({
    required bool enabled,
    required int allDayMinutes,
    int lead = 0,
    bool fullScreen = true,
  }) async {
    if (_enabled == enabled &&
        _allDayMinutes == allDayMinutes &&
        _lead == lead &&
        _fullScreen == fullScreen) {
      return;
    }
    _enabled = enabled;
    _allDayMinutes = allDayMinutes;
    _lead = lead;
    _fullScreen = fullScreen;
    if (_synced) await sync(_last, days: _lastDays);
  }

  /// Brings the alarms in line with [tasks]: one per task that is still to
  /// come — and one for each of the special [days] that falls within reach
  /// and asks to be, on the day at the all-day hour.
  ///
  /// The first sync sets the lot, since an earlier run may have left alarms
  /// behind. After that only what changed is cancelled or set. A timezone
  /// refresh rebooks the pending alarms together and keeps shown ones.
  /// Re-setting all of them used to run on every tick, and
  /// the plugin rewrites its whole store of alarms for each one it sets, all
  /// on the platform's main thread — which is where frames come from, so the
  /// card sliding into place after a tick stuttered through it.
  ///
  /// One pass at a time, on the latest lists: every read of the agenda ends
  /// here, and two passes interleaved across the platform calls could each
  /// cancel what the other had just set — an alarm gone until the next
  /// read. Asked again while one runs, it runs once more after it, on what
  /// it was last handed. Returns whether the latest pass booked the alarms.
  Future<bool> sync(
    List<Task> tasks, {
    List<SpecialDay>? days,
    bool rebookPending = false,
  }) {
    if (!_ready) return Future.value(false);
    _last = tasks;
    _lastDays = days ?? _lastDays;
    _synced = true;
    _rebookPending |= rebookPending;
    if (_syncing case final running?) {
      _syncAgain = true;
      return running;
    }
    return _syncing = _syncRounds().whenComplete(() => _syncing = null);
  }

  Future<bool>? _syncing;
  bool _syncAgain = false;
  bool _rebookPending = false;

  Future<bool> _syncRounds() async {
    bool booked;
    do {
      _syncAgain = false;
      final rebookPending = _rebookPending;
      _rebookPending = false;
      booked = await _syncOnce(_last, _lastDays, rebookPending: rebookPending);
    } while (_syncAgain);
    return booked;
  }

  Future<bool> _syncOnce(
    List<Task> tasks,
    List<SpecialDay> days, {
    required bool rebookPending,
  }) async {
    try {
      final wanted = <int, (DateTime, Task, String)>{};
      final special = <int, (DateTime, SpecialDay, String)>{};
      if (_enabled) {
        final now = DateTime.now();
        final until = now.add(_horizon);
        final due = <(DateTime, Task)>[];
        for (final task in tasks) {
          final at = whenToAnnounce(
            task,
            _allDayMinutes,
            lead: _lead,
            zone: tz.local,
          );
          if (at == null || at.isBefore(now) || at.isAfter(until)) continue;
          due.add((at, task));
        }
        due.sort((a, b) => a.$1.compareTo(b.$1));
        for (final (at, task) in due.take(_limit)) {
          final body = describe(task, at);
          wanted[task.id!] = (
            at,
            task,
            '${at.millisecondsSinceEpoch}|${task.title}|$body|$_exact|$_fullScreen|${_colourOf(task)}|${S.current.code}|${task.occurrence}',
          );
        }
        final today = dayOf(now);
        for (final day in days) {
          if (!day.remind || day.id == null) continue;
          final on = day.nextFrom(today);
          final at = tz.TZDateTime(
            tz.local,
            on.year,
            on.month,
            on.day,
            0,
            _allDayMinutes,
          );
          // Today's hour has gone by: it was announced, or the day was
          // made after it. Next year's is out of reach either way.
          if (at.isBefore(now)) continue;
          if (at.isAfter(until)) continue;
          special[specialBase + day.id!] = (
            at,
            day,
            '${at.millisecondsSinceEpoch}|${day.name}|${_specialBody(day, on)}|$_exact|${S.current.code}',
          );
        }
      }

      var standing = _standing;
      if (standing == null || rebookPending) {
        _alarms.clear();
        if (onDesktop) {
          _arm();
          if (!rebookPending) await _plugin.cancelAll();
        } else {
          await _plugin.cancelAllPendingNotifications();
        }
        standing = _standing = {};
      }
      for (final id in [...standing.keys]) {
        if ((wanted[id]?.$3 ?? special[id]?.$3) == standing[id]) continue;
        await _cancel(id);
        standing.remove(id);
      }
      for (final MapEntry(key: id, value: (at, task, said)) in wanted.entries) {
        if (standing[id] == said) continue;
        await _schedule(id, at, task);
        standing[id] = said;
      }
      for (final MapEntry(key: id, value: (at, day, said)) in special.entries) {
        if (standing[id] == said) continue;
        await _scheduleSpecial(id, at, day);
        standing[id] = said;
      }
      return true;
    } catch (error, stack) {
      // Whatever is standing is no longer known for sure; start over next time.
      _standing = null;
      debugPrint('Could not set reminders: $error\n$stack');
      return false;
    }
  }

  /// Brings the one alarm for [task] in line with it, leaving every other
  /// alarm and notification alone — for a reminder's buttons and the
  /// home-screen widget, which change one task from an isolate that has
  /// never synced and so knows nothing of what else is standing. Whatever is
  /// showing for the task goes, since it has just been answered.
  Future<void> reset(Task task) async {
    if (!_ready || task.id == null) return;
    try {
      await _cancel(task.id!);
      if (!_enabled) return;
      final at = whenToAnnounce(
        task,
        _allDayMinutes,
        lead: _lead,
        zone: tz.local,
      );
      final now = DateTime.now();
      if (at == null || at.isBefore(now) || at.isAfter(now.add(_horizon))) {
        return;
      }
      await _schedule(task.id!, at, task);
    } catch (error, stack) {
      debugPrint('Could not reset reminder: $error\n$stack');
    }
  }

  /// Takes down the alarm and any notification for a task that is gone.
  Future<void> dismiss(int id) async {
    if (!_ready) return;
    try {
      await _cancel(id);
    } catch (error, stack) {
      debugPrint('Could not dismiss reminder: $error\n$stack');
    }
  }

  /// Takes down the alarm with [id], and its notification if it is up.
  Future<void> _cancel(int id) {
    if (_alarms.remove(id) != null) _arm();
    return _plugin.cancel(id: id);
  }

  /// The alarms a desktop is waiting on, by task id.
  final Map<int, _Alarm> _alarms = {};
  Timer? _waiting;

  /// How long the wait for the next alarm may be before the clock is read
  /// again. A timer counts the time the machine was awake, so one set for
  /// an alarm an hour off, on a laptop then shut for the night, would go
  /// off an hour into the morning; looked at this often, an alarm slept
  /// through is put up as the lid opens.
  static const _glance = Duration(seconds: 30);

  /// Waits for the soonest alarm, and puts up whatever has fallen due.
  void _arm() {
    _waiting?.cancel();
    _waiting = null;
    if (_alarms.isEmpty) return;
    final now = DateTime.now();
    final due = [
      for (final MapEntry(key: id, value: alarm) in _alarms.entries)
        if (!alarm.at.isAfter(now)) id,
    ];
    for (final id in due) {
      _announce(id, _alarms.remove(id)!);
    }
    if (_alarms.isEmpty) return;
    final next = _alarms.values
        .map((alarm) => alarm.at)
        .reduce((a, b) => a.isBefore(b) ? a : b)
        .difference(now);
    _waiting = Timer(next < _glance ? next : _glance, _arm);
  }

  /// Puts a desktop's reminder up: Done and both snoozes, and no Dismiss —
  /// closing a notification is that already, and a desktop draws its own
  /// way to.
  Future<void> _announce(int id, _Alarm alarm) async {
    try {
      await _plugin.show(
        id: id,
        title: alarm.title,
        body: alarm.body,
        payload: alarm.occurrence == null
            ? null
            : jsonEncode({'occurrence': alarm.occurrence}),
        notificationDetails: NotificationDetails(
          linux: LinuxNotificationDetails(
            urgency: LinuxNotificationUrgency.normal,
            sound: ThemeLinuxSound('message-new-instant'),
            actions: [
              if (!alarm.plain) ...[
                LinuxNotificationAction(
                  key: done,
                  label: S.current.reminderDone,
                ),
                for (final MapEntry(key: key, value: minutes)
                    in snoozes.entries)
                  LinuxNotificationAction(
                    key: key,
                    label: snoozeLabel(minutes),
                  ),
              ],
            ],
          ),
        ),
      );
    } catch (error, stack) {
      debugPrint('Could not show reminder: $error\n$stack');
    }
  }

  Future<void> _schedule(int id, DateTime at, Task task) {
    if (onDesktop) {
      _alarms[id] = _Alarm(
        at,
        task.title,
        describe(task, at),
        occurrence: task.occurrence,
      );
      _arm();
      return Future.value();
    }
    return _plugin.zonedSchedule(
      id: id,
      // The alarm is already resolved to an instant. Reinterpreting a
      // repeated wall time in autumn could schedule it one hour early.
      scheduledDate: tz.TZDateTime.from(at, tz.UTC),
      title: task.title,
      body: describe(task, at),
      // What the full-screen reminder says, in the app's language: the
      // activity draws it, and has no other way to know the words.
      payload: jsonEncode({
        'title': task.title,
        'text': describe(task, at),
        'colour': _colourOf(task),
        'occurrence': task.occurrence,
        done: S.current.reminderDone,
        for (final MapEntry(key: id, value: minutes) in snoozes.entries)
          id: snoozeLabel(minutes),
        dismissed: S.current.reminderDismiss,
      }),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          S.current.reminderChannel,
          channelDescription: S.current.reminderChannelHint,
          importance: Importance.high,
          priority: fln.Priority.high,
          category: AndroidNotificationCategory.reminder,
          fullScreenIntent: _fullScreen,
          actions: [
            AndroidNotificationAction(done, S.current.reminderDone),
            AndroidNotificationAction(
              snoozes.keys.first,
              snoozeLabel(snoozes.values.first),
            ),
            AndroidNotificationAction(dismissed, S.current.reminderDismiss),
          ],
        ),
      ),
      androidScheduleMode: _exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  /// What a special day's notification says under its name: what it is,
  /// and the years it makes [on].
  static String _specialBody(SpecialDay day, DateTime on) =>
      S.current.specialLine(day.kind, day.yearsIn(on.year));

  /// A special day's alarm: on the day, in its colour, with no buttons —
  /// there is nothing to tick off or put off — and never over the lock
  /// screen, which is for things that cannot wait. A tap opens the app.
  Future<void> _scheduleSpecial(int id, DateTime at, SpecialDay day) {
    final body = _specialBody(day, dayOf(at));
    if (onDesktop) {
      _alarms[id] = _Alarm(at, day.name, body, plain: true);
      _arm();
      return Future.value();
    }
    return _plugin.zonedSchedule(
      id: id,
      scheduledDate: tz.TZDateTime.from(at, tz.UTC),
      title: day.name,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          S.current.reminderChannel,
          channelDescription: S.current.reminderChannelHint,
          importance: Importance.high,
          priority: fln.Priority.high,
          category: AndroidNotificationCategory.event,
          color: day.color,
        ),
      ),
      androidScheduleMode: _exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  /// What a snooze of [minutes] is called on its button.
  static String snoozeLabel(int minutes) =>
      minutes < 60 ? S.current.snoozeMinutes(minutes) : S.current.snoozeHour;

  /// When [task] should be announced, or null if it never should — it has no
  /// date, it is already done, it is [Task.silent], or it has no id to hang
  /// an alarm on.
  ///
  /// [lead] is how far ahead a timed task is announced when it does not say
  /// for itself. An all-day task takes only whole days of its own lead and
  /// none of the default: it is announced at [allDayMinutes] on its day, or
  /// on a day before, and "fifteen minutes before nine" on a day it has no
  /// time on would be a reminder set off by nothing.
  ///
  /// Public because it is the one piece of this with a decision in it, and a
  /// test can check it without a device.
  static DateTime? whenToAnnounce(
    Task task,
    int allDayMinutes, {
    int lead = 0,
    tz.Location? zone,
  }) {
    if (task.id == null || task.done) return null;
    final snoozed = task.snoozedUntil;
    if (snoozed != null) return DateTime.fromMillisecondsSinceEpoch(snoozed);
    final before = task.remindBefore;
    if (before != null && before < 0) return null;
    if (task.dueDate case final day?) {
      final days = (before ?? 0) ~/ Duration.minutesPerDay;
      final alarmDay = CivilDate.of(
        DateTime.utc(day.year, day.month, day.day - days),
      );
      // Resolve the wall time in the alarm zone. If the entire date was
      // skipped, there is no alarm instant for that day.
      final at = zone == null
          ? alarmDay.atLocal(minutes: allDayMinutes)
          : tz.TZDateTime(
              zone,
              alarmDay.year,
              alarmDay.month,
              alarmDay.day,
              0,
              allDayMinutes,
            );
      return CivilDate.of(at) == alarmDay ? at : null;
    }
    return task.due?.subtract(Duration(minutes: before ?? lead));
  }

  /// What the notification says under the title, from where [at] stands:
  /// a task announced a day early is due tomorrow, and one snoozed past its
  /// time was due rather than is.
  static String describe(Task task, DateTime at) {
    final due = task.due;
    if (due == null) return '';
    final s = S.current;
    final days = daysBetween(at, due);
    final day = switch (days) {
      0 => null,
      1 => s.tomorrowInline,
      -1 => s.yesterdayInline,
      _ => Dates.dayDate(due),
    };
    return s.dueLine(
      day: day,
      time: task.hasTime ? Dates.time(due) : null,
      past: task.hasTime ? due.isBefore(at) : days < 0,
    );
  }
}

/// A reminder a desktop is waiting to put up: when, and what it will say.
class _Alarm {
  final DateTime at;
  final String title;
  final String body;
  final String? occurrence;

  /// A special day's, which has nothing to be done or put off.
  final bool plain;

  const _Alarm(
    this.at,
    this.title,
    this.body, {
    this.occurrence,
    this.plain = false,
  });
}
