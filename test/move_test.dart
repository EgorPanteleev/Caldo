import 'package:caldo/db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_db.dart';

void main() {
  setUpAll(initTestDatabase);

  final day = dayOf(DateTime.now().add(const Duration(days: 3)));
  final next = day.add(const Duration(days: 1));

  Future<TaskProvider> provider() async {
    await resetTestDatabase();
    final provider = TaskProvider();
    await provider.loadLists();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final title in ['one', 'two']) {
      await provider.add(
        Task(
          listId: provider.lists.first.id!,
          title: title,
          dueAt: day.millisecondsSinceEpoch,
          createdAt: now,
        ),
      );
    }
    await provider.add(
      Task(
        listId: provider.lists.first.id!,
        title: 'at three',
        dueAt: day.add(const Duration(hours: 15)).millisecondsSinceEpoch,
        hasTime: true,
        createdAt: now,
      ),
    );
    await provider.add(
      Task(
        listId: provider.lists.first.id!,
        title: 'there',
        dueAt: next.millisecondsSinceEpoch,
        createdAt: now,
      ),
    );
    await provider.loadMonth(day);
    return provider;
  }

  List<String> titles(TaskProvider p, DateTime d) => [
    for (final t in p.tasksForDay(d)) t.title,
  ];

  test('a task moved to another day keeps its time of day', () async {
    final p = await provider();
    final timed = p.tasksForDay(day).firstWhere((t) => t.title == 'at three');
    await p.moveToDay(timed, next);
    final moved = p.tasksForDay(next).singleWhere((t) => t.title == 'at three');
    expect(moved.hasTime, isTrue);
    expect(moved.due, next.add(const Duration(hours: 15)));
    expect(titles(p, day), isNot(contains('at three')));
  });

  test(
    'a task dropped among a day\'s tasks keeps the place it was put',
    () async {
      final p = await provider();
      final one = p.tasksForDay(day).firstWhere((t) => t.title == 'one');
      final there = p.tasksForDay(next).single;
      await p.moveToDay(one, next, among: [one, there]);
      expect(titles(p, next), ['one', 'there']);
    },
  );

  test('a task moved without a place lets go of the one it had', () async {
    final p = await provider();
    final one = p.tasksForDay(day).firstWhere((t) => t.title == 'one');
    final two = p.tasksForDay(day).firstWhere((t) => t.title == 'two');
    // Placed by hand on its old day — a placement that means nothing on the
    // new one, where it goes after whatever has been placed, as a new task
    // would.
    await p.reorder([two, one]);
    final placed = p.tasksForDay(day).first;
    expect(placed.sortOrder, isNotNull);
    await p.moveToDay(placed, next);
    final moved = p.tasksForDay(next).singleWhere((t) => t.id == placed.id);
    expect(moved.sortOrder, isNull);
  });

  test(
    'a cross-day drop preserves fresh edits and skips a departed peer',
    () async {
      final p = await provider();
      addTearDown(p.dispose);
      final db = AppDatabase.instance;
      final moving = p
          .tasksForDay(day)
          .firstWhere((task) => task.title == 'one');
      final parent = p
          .tasksForDay(day)
          .firstWhere((task) => task.title == 'two');
      final departed = p.tasksForDay(next).single;
      final stays = await db.insert(
        Task(
          listId: moving.listId,
          title: 'stays',
          dueAt: next.millisecondsSinceEpoch,
          createdAt: 1,
        ),
      );
      await db.update(
        moving.copyWith(notes: 'Fresh notes', parentId: parent.id),
      );
      await db.update(
        departed.copyWith(dueAt: day.millisecondsSinceEpoch, sortOrder: 42),
      );

      await p.moveToDay(moving, next, among: [stays, moving, departed]);

      expect(titles(p, next), ['stays', 'one']);
      final stored = (await db.getTask(moving.id!))!;
      expect(stored.notes, 'Fresh notes');
      expect(stored.parentId, parent.id);
      expect((await db.getTask(departed.id!))!.sortOrder, 42);
    },
  );

  test('an ordered drop cannot move a rescheduled occurrence', () async {
    final p = await provider();
    addTearDown(p.dispose);
    final db = AppDatabase.instance;
    final moving = p.tasksForDay(day).firstWhere((task) => task.title == 'one');
    final there = p.tasksForDay(next).single;
    final rescheduled = addDays(next, 1);
    await db.update(moving.copyWith(dueAt: rescheduled.millisecondsSinceEpoch));

    await p.moveToDay(moving, next, among: [moving, there]);

    expect((await db.getTask(moving.id!))!.dueDay, rescheduled);
    expect((await db.getTask(there.id!))!.sortOrder, isNull);
  });

  test('an unordered drop and Put Off cannot move the next repeat', () async {
    final p = await provider();
    addTearDown(p.dispose);
    final db = AppDatabase.instance;
    final task = p.tasksForDay(day).firstWhere((task) => task.title == 'one');
    final shown = task.copyWith(repeat: Repeat.daily);
    await db.update(shown);
    final advanced = (await db.complete(shown, day.millisecondsSinceEpoch))!;
    final target = addDays(next, 7);

    await p.moveAllToDay([shown], target);
    expect(await p.putOff(shown, target), isNull);

    final current = (await db.getTask(shown.id!))!;
    expect(current.dueDay, next);
    expect(current.occurrence, advanced.occurrence);
    expect(await db.getCompletions(0), hasLength(1));
  });

  test('Put Off Undo restores placement and keeps unrelated edits', () async {
    final p = await provider();
    addTearDown(p.dispose);
    final db = AppDatabase.instance;
    final shown = p
        .tasksForDay(day)
        .firstWhere((task) => task.title == 'at three');
    final parent = p.tasksForDay(day).firstWhere((task) => task.title == 'two');
    final snooze = day.add(const Duration(hours: 18)).millisecondsSinceEpoch;
    await db.update(
      shown.copyWith(
        notes: 'Edited before the move',
        parentId: parent.id,
        sortOrder: 8,
        snoozedUntil: snooze,
      ),
    );

    final move = (await p.putOff(shown, next))!;
    final stored = (await db.getTask(shown.id!))!;
    expect(stored.due, next.add(const Duration(hours: 15)));
    expect(stored.sortOrder, isNull);
    expect(stored.snoozedUntil, isNull);
    await db.update(
      stored.copyWith(title: 'New name', priority: Priority.high),
    );
    await p.putBack(move);

    final restored = (await db.getTask(shown.id!))!;
    expect(restored.due, shown.due);
    expect(restored.sortOrder, 8);
    expect(restored.snoozedUntil, snooze);
    expect(restored.parentId, parent.id);
    expect(restored.notes, 'Edited before the move');
    expect(restored.title, 'New name');
    expect(restored.priority, Priority.high);
  });

  test('a later completion retires Put Off Undo', () async {
    final p = await provider();
    addTearDown(p.dispose);
    final db = AppDatabase.instance;
    final shown = p.tasksForDay(day).firstWhere((task) => task.title == 'one');
    final move = (await p.putOff(shown, next))!;
    final ticked = (await db.complete(
      move.after,
      next.millisecondsSinceEpoch,
    ))!;

    await p.putBack(move);

    final current = (await db.getTask(shown.id!))!;
    expect(current.occurrence, ticked.occurrence);
    expect(current.dueDay, next);
    expect(current.done, isTrue);
    expect((await db.getCompletions(0)).single.taskId, shown.id);
  });

  test('a task moved to No date loses its date and its time', () async {
    final p = await provider();
    await p.loadTasks();
    final timed = p.tasksForDay(day).firstWhere((t) => t.title == 'at three');
    await p.moveToDay(timed, null);
    final moved = p.undated.singleWhere((t) => t.title == 'at three');
    expect(moved.dueAt, isNull);
    expect(moved.hasTime, isFalse);
  });

  group('the month laid out', () {
    // October 2026 starts on a Thursday: three days of September lead it
    // in when the week starts on Monday, and it runs to five rows.
    MonthLayout layout({double collapse = 0, DateTime? selected}) =>
        MonthLayout(
          month: DateTime(2026, 10),
          mondayFirst: true,
          selected: selected ?? DateTime(2026, 10, 19),
          weekCollapse: collapse,
          size: const Size(316, 250),
        );

    test('finds the day under a point, and that day\'s cell', () {
      final l = layout();
      expect(l.rows, 5);
      // 300 points across seven columns inside an 8-point inset.
      final cell = l.rectOf(DateTime(2026, 10, 22))!;
      expect(cell.left, closeTo(8 + 3 * 300 / 7, 0.001));
      expect(cell.top, 3 * 50);
      expect(l.dayAt(cell.center), DateTime(2026, 10, 22));
      expect(l.dayAt(const Offset(10, 5)), DateTime(2026, 9, 28));
      expect(l.dayAt(const Offset(2, 5)), isNull, reason: 'in the inset');
    });

    test('in the week view only the selected week is under the grid', () {
      final l = layout(collapse: 1);
      // One row fills the window, and it is the row of the 19th.
      expect(l.rowHeight, 250);
      expect(l.dayAt(const Offset(10, 100)), DateTime(2026, 10, 19));
      expect(l.rectOf(DateTime(2026, 10, 19))!.top, 0);
      expect(l.rectOf(DateTime(2026, 10, 26))!.top, 250);
    });

    test('closing to the week, each row is carried to its place in it', () {
      // Five rows of 50 close to one week row a fifth taller, the 19th's.
      const week = 50 * MonthLayout.weekScale;
      MonthLayout at(double collapse) => MonthLayout(
        month: DateTime(2026, 10),
        mondayFirst: true,
        selected: DateTime(2026, 10, 19),
        weekCollapse: collapse,
        size: Size(316, 250 + (week - 250) * collapse),
      );
      double top(MonthLayout l, int day) =>
          l.rectOf(DateTime(2026, 10, day))!.top;
      // Halfway, every row is halfway between where it was in the month and
      // where it goes in the week — so the 26th, below the selected row,
      // has drawn apart from it.
      final half = at(0.5);
      expect(top(half, 19), closeTo(150 / 2, 1e-9));
      expect(top(half, 26), closeTo((200 + week) / 2, 1e-9));
      expect(top(half, 26) - top(half, 19), greaterThan(50));
      expect(at(1).rowHeight, closeTo(week, 1e-9));
      expect(top(at(1), 19), closeTo(0, 1e-9));
    });
  });
}
