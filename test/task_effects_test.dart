import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/models/special_day.dart';
import 'package:caldo/models/task.dart';
import 'package:caldo/models/task_agenda.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/services/background.dart';
import 'package:caldo/services/task_effects.dart';
import 'package:caldo/services/today_widget.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initTestDatabase);
  setUp(resetTestDatabase);
  tearDown(AppDatabase.instance.close);

  test('the widget and sync wait for the preceding agenda effect', () async {
    final calls = <String>[];
    final alarms = Completer<void>();
    final widget = Completer<void>();
    final widgetStarted = Completer<TaskAgenda>();
    TaskAgenda agenda = (
      lists: [],
      overdue: [],
      upcoming: [],
      upcomingByDay: {},
    );
    final effects = TaskEffects(
      remindersReady: () => false,
      refreshReminders: (_, _, _) {
        calls.add('reminders');
        return alarms.future;
      },
      publishWidget: (agenda) {
        calls.add('widget');
        widgetStarted.complete(agenda);
        return widget.future;
      },
      sendChanges: () => calls.add('sync'),
    );
    final refreshed = effects.refresh(
      () => agenda,
      specialDays: [],
      remindedAhead: () async => throw StateError('Reminders are not ready'),
    );

    expect(calls, ['reminders']);
    // Another read-back can finish while the native reminder call is pending.
    agenda = (
      lists: [],
      overdue: [const Task(listId: 1, title: 'Latest', createdAt: 0)],
      upcoming: [],
      upcomingByDay: {},
    );
    alarms.complete();
    expect((await widgetStarted.future).overdue.single.title, 'Latest');
    expect(calls, ['reminders', 'widget']);
    widget.complete();
    await refreshed;
    expect(calls, ['reminders', 'widget', 'sync']);
  });

  test(
    'a committed task refreshes the full agenda after screen read-back',
    () async {
      final calls = <String>[];
      final today = dayOf(DateTime.now());
      final tomorrow = addDays(today, 1);
      final db = AppDatabase.instance;
      await db.insert(
        Task(
          listId: 1,
          title: 'Snoozed',
          createdAt: 0,
          dueAt: addDays(today, -1).millisecondsSinceEpoch,
          snoozedUntil: tomorrow.millisecondsSinceEpoch,
        ),
      );
      await db.insert(
        Task(
          listId: 1,
          title: 'Book ahead',
          createdAt: 0,
          dueAt: addDays(today, 35).millisecondsSinceEpoch,
          remindBefore: 14 * Duration.minutesPerDay,
        ),
      );
      await db.insertSpecialDay(
        SpecialDay(name: 'Birthday', month: tomorrow.month, day: tomorrow.day),
      );

      late TaskAgenda widgetAgenda;
      late List<TaskList> alarmGroups;
      late List<SpecialDay> alarmDays;
      late List<Task> alarmTasks;
      late List<Task> storedWhenBooking;
      final effects = TaskEffects(
        remindersReady: () => true,
        refreshReminders: (lists, tasks, specialDays) async {
          calls.add('reminders');
          alarmGroups = lists;
          alarmTasks = tasks;
          alarmDays = specialDays;
          storedWhenBooking = await db.getTasks(query: 'New');
        },
        publishWidget: (agenda) async {
          calls.add('widget');
          widgetAgenda = agenda;
        },
        sendChanges: () => calls.add('sync'),
      );
      final provider = TaskProvider(effects: effects);
      addTearDown(provider.dispose);
      final work = await provider.addList(
        TaskList(
          name: 'Work',
          styleId: 'blue',
          createdAt: tomorrow.millisecondsSinceEpoch,
        ),
      );
      await provider.start();
      calls.clear();
      provider.showGroup(work.id);
      provider.addListener(() => calls.add('screen'));
      await provider.readAgenda();
      await provider.loadMonth(tomorrow);
      expect(calls, isEmpty);

      await provider.add(
        Task(
          listId: provider.defaultGroup,
          title: 'New',
          dueAt: tomorrow.millisecondsSinceEpoch,
          createdAt: 0,
        ),
      );

      expect(calls, ['screen', 'reminders', 'widget', 'sync']);
      expect(alarmGroups.map((list) => list.name), ['Personal', 'Work']);
      expect(alarmTasks.map((task) => task.title), [
        'Snoozed',
        'New',
        'Book ahead',
      ]);
      expect(alarmDays.map((day) => day.name), ['Birthday']);
      expect(storedWhenBooking.single.id, alarmTasks[1].id);
      expect(provider.upcoming, isEmpty);
      expect(widgetAgenda.upcomingByDay.values.single.single.title, 'New');
      expect(widgetAgenda.overdue.single.title, 'Snoozed');
    },
  );

  test('a background tick republishes the committed widget copy', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    TodayWidget.enable();

    final db = AppDatabase.instance;
    final due = addDays(dayOf(DateTime.now()), 1);
    final task = await db.insert(
      Task(
        listId: 1,
        title: 'Bring keys',
        dueAt: due.millisecondsSinceEpoch,
        createdAt: 0,
      ),
    );
    await db.insert(const Task(listId: 1, title: 'Undated', createdAt: 1));

    await Background.toggle(task.id!, done: true, occurrence: task.occurrence);

    final committed = await db.getTask(task.id!);
    expect(committed!.done, isTrue);
    final prefs = await SharedPreferences.getInstance();
    final widget = jsonDecode(prefs.getString(TodayWidget.key)!) as Map;
    final row = (widget['tasks'] as List).single as Map;
    expect(row['title'], task.title);
    expect(row['done'], isTrue);
    expect(row['occurrence'], committed.occurrence);
  });
}
