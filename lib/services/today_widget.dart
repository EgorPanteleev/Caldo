import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_agenda.dart';
import 'package:caldo_worker/models/task_agenda_projection.dart';
import '../models/task_list.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import 'widget_appearance.dart';

/// Hands the home-screen widget what it shows (`TodayWidget.kt`).
///
/// The widget is drawn by the launcher, with the app usually not running, so
/// it cannot ask for anything: it is left a copy of the agenda in the app's
/// own preferences, and the application redraws it whenever that copy
/// changes. Days are written as dates rather than as "today" — the widget
/// works out which day is today when it draws, so a copy left overnight is
/// still sorted into the right runs in the morning.
///
/// A no-op until [enable], like the alarms: the widget tests drive the real
/// provider and have no preferences to write to.
class TodayWidget {
  TodayWidget._();

  static const key = 'today_widget';
  static const chatsKey = 'widget_chats';

  static bool _enabled = false;

  /// What was last published from, so a change of language can write the
  /// copy again without waiting for the lists to be read.
  static TaskAgenda? _last;

  static void enable() => _enabled = true;

  static Future<void> publishAppearance(
    SharedPreferences prefs,
    SettingsProvider settings,
  ) async {
    if (!_enabled) return;
    try {
      await WidgetAppearance.save(prefs, settings);
    } catch (error) {
      debugPrint('Could not update widget appearance: $error');
    }
  }

  static Future<void> publishChats({
    required String user,
    required bool Function() current,
    required Iterable<({String id, String title})> chats,
  }) async {
    if (!_enabled) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!current()) return;
      final session = prefs.getString('sync_session');
      if (session == null || jsonDecode(session)['user']?['id'] != user) {
        return;
      }
      await prefs.setString(
        chatsKey,
        jsonEncode({
          'user': user,
          'server': prefs.getString('sync_server'),
          'chats': [
            for (final chat in chats.take(8))
              {
                'id': chat.id,
                'title': String.fromCharCodes(chat.title.runes.take(120)),
              },
          ],
        }),
      );
    } catch (error) {
      debugPrint('Could not update widget chats: $error');
    }
  }

  static const _launches = MethodChannel('caldo/widget');

  /// Has [open] called for each tap on the widget that asks for a form —
  /// with a task's id for one of its rows, with null for its add button —
  /// [invited] for each invite link followed (caldo://invite/…), and
  /// [chat] for each chat's notification tapped (`Push.kt`), including the
  /// one the app was started by, if it was. The launches come down one
  /// channel, the widget's being the first there was.
  static Future<void> listen(
    void Function(int? task, String? day) open, {
    required void Function(String invite) invited,
    required void Function(String chat) chat,
    required void Function(String tab) tab,
  }) async {
    if (!_enabled) return;
    void take(Object? request) {
      if (request is! Map) return;
      final invite = request['invite'];
      final asked = request['chat'];
      final screen = request['tab'];
      if (invite is String) {
        invited(invite);
      } else if (asked is String) {
        chat(asked);
      } else if (screen is String) {
        tab(screen);
      } else {
        open(request['task'] as int?, request['day'] as String?);
      }
    }

    _launches.setMethodCallHandler((call) async {
      if (call.method == 'open') take(call.arguments);
    });
    try {
      take(await _launches.invokeMethod<Object?>('take'));
    } on MissingPluginException {
      // Not on Android.
    }
  }

  /// Writes the backlog, dated days, and undated tasks in Schedule order.
  static Future<void> publish(TaskAgenda agenda) async {
    if (!_enabled) return;
    _last = agenda;
    try {
      final rows = [
        for (final task in agenda.overdue) _row(task, agenda.lists),
        for (final day
            in agenda.upcomingByDay.keys.toList()..sort(compareAgendaDays))
          for (final task in agenda.upcomingByDay[day]!)
            _row(task, agenda.lists),
        for (final task in agenda.undated) _row(task, agenda.lists),
      ];
      // Written every time, though most re-reads of the lists change
      // nothing the widget shows: Android only reports a value that differs
      // from the one it holds, so an unchanged copy redraws nothing. A copy
      // remembered here instead would go stale the moment the widget's own
      // isolate, or its optimistic tick, wrote one.
      final prefs = await SharedPreferences.getInstance();
      // The language goes with it: the widget is drawn by the launcher, in
      // the phone's language, which need not be the one chosen here.
      // So is whether the phone's events are wanted, and from which
      // calendars: the widget reads the events themselves as it is drawn,
      // since they change in other apps and this copy only when Caldo does.
      final events = SettingsProvider.storedEvents(prefs);
      await prefs.setString(
        key,
        jsonEncode({
          'lang': S.current.code,
          'tasks': rows,
          'events': {'on': events.on, 'hidden': events.hidden},
        }),
      );
    } catch (error, stack) {
      debugPrint('Could not update the widget: $error\n$stack');
    }
  }

  /// Writes the copy again as it was last written — in the language now in
  /// force, which the widget reads off it.
  static Future<void> republish() async {
    final last = _last;
    if (last != null) await publish(last);
  }

  static Map<String, Object?> _row(Task task, List<TaskList> lists) {
    final due = task.due;
    return {
      'id': task.id,
      'title': task.title,
      'day': task.civilDueDay?.toString(),
      'time': task.hasTime && due != null ? due.hour * 60 + due.minute : null,
      'end': switch (task.end) {
        final end? => end.hour * 60 + end.minute,
        null => null,
      },
      'done': task.done,
      'occurrence': task.occurrence,
      // A repeating task rolls on to its next date when ticked, so on the
      // widget, as in the app, its card leaves the run rather than sliding
      // to the end of it — unless this is its last round, which closes it.
      'repeats': task.rollsOn,
      'colour': colorOfTask(
        task,
        lists.where((list) => list.id == task.listId).firstOrNull,
        fallback: AppColors.accent,
      ).toARGB32(),
    };
  }
}
