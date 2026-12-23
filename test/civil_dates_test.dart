import 'dart:convert';
import 'dart:ui';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/mcp/book.dart';
import 'package:caldo_worker/mcp/tools.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/providers/task_provider.dart' show TaskProvider;
import 'package:caldo/services/backup.dart';
import 'package:caldo/services/reminders.dart';
import 'package:caldo/services/sync.dart';
import 'package:caldo/services/today_widget.dart';
import 'package:caldo/utils/dates.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'support/fake_remote.dart';
import 'support/fake_server.dart';
import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initTestDatabase();
    tzdata.initializeTimeZones();
  });

  setUp(resetTestDatabase);

  final march = CivilDate.of(DateTime.utc(2026, 3, 29));
  final instant = DateTime.utc(2026, 3, 29, 1, 30).millisecondsSinceEpoch;

  Task task(
    String title, {
    CivilDate? day,
    int? time,
    Repeat repeat = Repeat.none,
  }) => Task(
    title: title,
    listId: 1,
    id: 1,
    createdAt: 0,
    dueDate: day,
    dueAt: time,
    hasTime: time != null,
    repeat: repeat,
  );

  test(
    'a civil date projects into each zone and survives the DST crossing',
    () {
      final berlin = tz.getLocation('Europe/Berlin');
      final pacific = tz.getLocation('America/Los_Angeles');
      final allDay = task('All day', day: march, repeat: Repeat.daily);
      final timed = task('Timed', time: instant);
      for (final (zone, hour) in [(berlin, 7), (pacific, 16)]) {
        expect(
          Reminders.whenToAnnounce(allDay, 9 * 60, zone: zone)?.toUtc(),
          DateTime.utc(2026, 3, 29, hour),
        );
        expect(
          Reminders.whenToAnnounce(
            timed,
            9 * 60,
            zone: zone,
          )?.millisecondsSinceEpoch,
          instant,
        );
      }
      final announcedEarly = allDay.copyWith(
        remindBefore: Duration.minutesPerDay,
      );
      expect(
        Reminders.whenToAnnounce(announcedEarly, 9 * 60, zone: berlin)?.toUtc(),
        DateTime.utc(2026, 3, 28, 8),
      );
      final tick = allDay.completed(
        DateTime(2026, 3, 29, 15).millisecondsSinceEpoch,
      );
      expect(tick.dueDate.toString(), '2026-03-30');
      expect(tick.toMap()['due_at'], isNull);
      expect(
        Reminders.whenToAnnounce(tick, 9 * 60, zone: berlin)?.toUtc(),
        DateTime.utc(2026, 3, 30, 7),
      );
      expect(CivilDate.tryParse('2026-02-29'), isNull);
      expect(CivilDate.tryParse('2026-03-29T00:00:00Z'), isNull);
    },
  );

  test('a skipped local day survives the task and recurrence round trip', () {
    const date = '2011-12-30';
    const rule = 'FREQ=DAILY;UNTIL=20111230';
    final stored = Task.fromMap({
      'title': 'Skipped day',
      'created_at': 0,
      'due_at': date,
      'repeat_rule': rule,
    });
    final skipped = CivilDate.tryParse(date)!;
    final previous = DateTime(2011, 12, 29);
    final following = DateTime(2011, 12, 31);
    expect(stored.dueDate, skipped);
    expect(CivilDate.of(stored.due!), skipped);
    expect(CivilDate.of(stored.dueDay!), skipped);
    expect(Dates.dayDate(stored.due!), contains('30'));
    expect(stored.repeat.toRule(), rule);
    expect(CivilDate.of(stored.repeat.until!), skipped);
    expect(stored.repeat.next(skipped.asUtc), isNull);

    final repeating = stored.copyWith(dueDate: CivilDate.of(previous));
    final rolled = repeating.completed(previous.millisecondsSinceEpoch);
    expect(rolled.dueDate, skipped);
    expect(rolled.repeat.toRule(), rule);
    expect(rolled.completed(following.millisecondsSinceEpoch).done, isTrue);
    expect(addDays(previous, 1), stored.dueDay);
    expect(addDays(stored.dueDay!, 1), following);
    expect(addDays(following, -1), stored.dueDay);
  });

  test(
    'a skipped date still has its own calendar cell and stored rows',
    () async {
      SharedPreferences.setMockInitialValues({});
      final source = AppDatabase.instance;
      final target = AppDatabase.named('skipped_day_restore.db');
      addTearDown(source.close);
      addTearDown(target.close);
      final provider = TaskProvider();
      addTearDown(provider.dispose);
      final skipped = CivilDate.tryParse('2011-12-30')!;
      final next = DateTime(2011, 12, 31);
      const rule = 'FREQ=DAILY;UNTIL=20111230';
      final repeated = task(
        'Skipped date',
        day: skipped,
        repeat: Repeat.fromRule(rule),
      );
      final savedTask = await source.insert(repeated);
      final following = await source.insert(
        task('Following date', day: CivilDate.of(next)).copyWith(id: 2),
      );
      final previous = await source.insert(
        task(
          'Previous evening',
          time: DateTime(2011, 12, 29, 23).millisecondsSinceEpoch,
        ).copyWith(id: 3),
      );

      final month = DateTime(2011, 12);
      final layout = MonthLayout(
        month: month,
        mondayFirst: true,
        selected: skipped.calendar,
        weekCollapse: 0,
        size: const Size(350, 300),
      );
      final cell = layout.rectOf(skipped.calendar)!;
      expect(cell, isNot(layout.rectOf(next)));
      expect(layout.dayAt(cell.center), skipped.calendar);
      await provider.loadMonth(month);
      expect(
        provider.tasksForDay(layout.dayAt(cell.center)!).single.id,
        savedTask.id,
      );
      expect(provider.tasksForDay(next).single.id, following.id);

      await provider.readAgenda();
      TodayWidget.enable();
      await TodayWidget.publish(provider.agenda);
      final prefs = await SharedPreferences.getInstance();
      final widgetCopy = jsonDecode(prefs.getString(TodayWidget.key)!) as Map;
      final widgetTask = (widgetCopy['tasks'] as List).singleWhere(
        (row) => row['id'] == savedTask.id,
      );
      expect(widgetTask['day'], skipped.toString());

      final window = await source.getTasksInRange(skipped.calendar, next);
      expect(window.single.id, savedTask.id);
      expect(
        (await source.getOverdue(skipped.calendar)).single.id,
        previous.id,
      );

      final server = FakeServer(revisioned: true);
      await Sync(SyncStore(source), server: server).run();
      await Sync(SyncStore(target), server: server).run();
      final roundTrip = (await target.getTasks()).singleWhere(
        (task) => task.title == repeated.title,
      );
      expect(roundTrip.dueDate, skipped);
      expect(roundTrip.repeat.toRule(), rule);

      final caldo = Caldo(
        FakeRemote(server),
        now: () => DateTime(2011, 12, 29),
      );
      await caldo.refresh();
      await caldo.tools.singleWhere((tool) => tool.name == 'add_task').run({
        'title': 'MCP skipped',
        'date': skipped.toString(),
        'repeat': rule,
      });
      final agenda = await caldo.tools
          .singleWhere((tool) => tool.name == 'agenda')
          .run({'from': skipped.toString(), 'days': 1});
      expect(agenda, contains('MCP skipped'));
      final held = caldo.book.tasks.singleWhere(
        (h) => h.task.title == 'MCP skipped',
      );
      expect(held.task.dueDate, skipped);
      expect(held.task.repeat.toRule(), rule);

      final backup = Backup.decode((await Backup.take()).encode());
      await target.replaceAll(backup.tables);
      final restored = (await target.getTask(savedTask.id!))!;
      expect(restored.dueDay, skipped.calendar);
      expect(restored.repeat.toRule(), rule);
      expect((await target.getTask(previous.id!))!.dueAt, previous.dueAt);
    },
  );

  test(
    'Schedule, Calendar, MCP, and the widget agree on agenda days and order',
    () async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.instance;
      final provider = TaskProvider();
      addTearDown(provider.dispose);

      final today = dayOf(DateTime.now());
      final yesterday = addDays(today, -1);
      final tomorrow = addDays(today, 1);
      final booked = DateTime(today.year, today.month, today.day, 9);
      final tick = booked.millisecondsSinceEpoch;
      final fixtures = [
        task('Backlog Alpha', day: CivilDate.of(yesterday)),
        task(
          'Backlog Beta',
          day: CivilDate.of(yesterday),
        ).copyWith(priority: Priority.high),
        task('Archived Gamma', day: CivilDate.of(yesterday)).completed(tick),
        task('Early Delta', time: booked.millisecondsSinceEpoch),
        task('All Day Epsilon', day: CivilDate.of(today)),
        task(
          'Placed Zeta',
          time: booked.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        ).copyWith(sortOrder: 1),
        task('Done Eta', day: CivilDate.of(today)).completed(tick + 1),
        task('Done Theta', day: CivilDate.of(today)).completed(tick + 2),
        task('Tomorrow Iota', day: CivilDate.of(tomorrow)),
        task('No Date Kappa'),
        task('No Date Lambda').completed(tick),
      ];
      for (final fixture in fixtures) {
        await db.insert(fixture);
      }

      const todayTitles = [
        'Placed Zeta',
        'All Day Epsilon',
        'Early Delta',
        'Done Eta',
        'Done Theta',
      ];
      const scheduleTitles = [
        'Backlog Beta',
        'Backlog Alpha',
        ...todayTitles,
        'Tomorrow Iota',
        'No Date Kappa',
        'No Date Lambda',
      ];

      await provider.loadMonth(today);
      await provider.readAgenda();
      expect(
        provider.tasksForDay(today).map((task) => task.title),
        todayTitles,
      );
      expect(
        provider.agenda.upcomingByDay[today]!.map((task) => task.title),
        todayTitles,
      );
      expect(
        provider.agenda.overdue.map((task) => task.title),
        scheduleTitles.take(2),
      );

      TodayWidget.enable();
      await TodayWidget.publish(provider.agenda);
      final prefs = await SharedPreferences.getInstance();
      final widget = jsonDecode(prefs.getString(TodayWidget.key)!) as Map;
      final rows = (widget['tasks'] as List).cast<Map>();
      expect(rows.map((row) => row['title']), scheduleTitles);
      expect(rows.map((row) => row['day']), [
        for (final title in scheduleTitles)
          fixtures
              .singleWhere((task) => task.title == title)
              .civilDueDay
              ?.toString(),
      ]);

      final server = FakeServer(revisioned: true);
      await Sync(SyncStore(db), server: server).run();
      final mcp = Caldo(
        FakeRemote(server),
        now: () => booked.add(const Duration(hours: 3)),
      );
      await mcp.refresh();
      final report = await mcp.agenda({'days': 2, 'include_done': true});
      final titlesInReport = [
        for (final line in report.split('\n'))
          for (final fixture in fixtures)
            if (line.contains(fixture.title)) fixture.title,
      ];
      expect(titlesInReport, scheduleTitles);
    },
  );

  test('a calendar month retains its last day in a zone that skipped it', () {
    final last = CivilDate.tryParse('1994-12-31')!;
    final month = MonthLayout(
      month: DateTime(1994, 12),
      mondayFirst: true,
      selected: last.calendar,
      weekCollapse: 0,
      size: const Size(350, 300),
    );
    final cell = month.rectOf(last.calendar)!;
    expect(month.dayAt(cell.center), last.calendar);
  });

  test(
    'repeating Undo restores a skipped civil date and keeps fresh edits',
    () async {
      final db = AppDatabase.named('skipped_day_undo.db');
      addTearDown(db.close);
      final skipped = CivilDate.tryParse('2011-12-30')!;
      final following = CivilDate.tryParse('2011-12-31')!;
      final shown = await db.insert(
        task('Skipped day', day: skipped, repeat: Repeat.daily),
      );
      final now = DateTime(2011, 12, 29, 12).millisecondsSinceEpoch;
      final next = (await db.complete(shown, now))!;
      expect(next.dueDate, following);
      expect(next.occurrence, isNot(shown.occurrence));

      // In Apia this reschedule has the same projected local midnight as
      // December 31. Undo must recognize that the current date was edited.
      await db.update(next.copyWith(dueDate: skipped));
      expect(await db.undoCompletion(shown), isFalse);
      expect(await db.getCompletions(0), hasLength(1));

      await db.update(next.copyWith(notes: 'Later edit'));
      expect(await db.undoCompletion(shown), isTrue);
      final restored = (await db.getTask(shown.id!))!;
      expect(restored.dueDate, skipped);
      expect(restored.toMap()['due_at'], isNull);
      expect(restored.notes, 'Later edit');
      expect(await db.getCompletions(0), isEmpty);
    },
  );

  test('a skipped alarm day has no instant but a real lead day can book', () {
    final apia = tz.getLocation('Pacific/Apia');
    final skipped = CivilDate.tryParse('2011-12-30')!;
    final allDay = task('Skipped day', day: skipped);
    expect(Reminders.whenToAnnounce(allDay, 9 * 60, zone: apia), isNull);
    final early = allDay.copyWith(remindBefore: Duration.minutesPerDay);
    expect(
      Reminders.whenToAnnounce(early, 9 * 60, zone: apia)?.toUtc(),
      DateTime.utc(2011, 12, 29, 19),
    );
    final next = task('Next day', day: CivilDate.tryParse('2011-12-31'));
    expect(
      Reminders.whenToAnnounce(
        next.copyWith(remindBefore: Duration.minutesPerDay),
        9 * 60,
        zone: apia,
      ),
      isNull,
    );
  });

  test(
    'v20 upgrades visible legacy dates without stamping a sync edit',
    () async {
      final db = AppDatabase.named('civil_upgrade.db');
      addTearDown(db.close);
      var raw = await db.database;
      await dropSyncWindows(raw);
      await dropCivilDateColumn(raw);
      await raw.execute('ALTER TABLE tasks DROP COLUMN tick_mark');
      await raw.execute('DROP TABLE task_tick_outbox');
      final legacyAt = DateTime.utc(2026, 3, 28, 15).millisecondsSinceEpoch;
      final legacy = await raw.insert('tasks', {
        'title': 'Legacy',
        'created_at': 0,
        'due_at': legacyAt,
      });
      final timed = await raw.insert('tasks', {
        'title': 'Timed',
        'created_at': 0,
        'due_at': instant,
        'has_time': 1,
      });
      final synced = await raw.insert('tasks', {
        'title': 'Synced before travel',
        'created_at': 0,
        'due_at': legacyAt,
      });
      final moved = await raw.insert('tasks', {
        'title': 'Changed offline before upgrade',
        'created_at': 0,
        'due_at': legacyAt,
      });
      await raw.update('sync_state', {'applying': 1});
      await raw.update(
        'tasks',
        {'updated_at': 42, 'dirty': 0},
        where: 'id IN (?, ?)',
        whereArgs: [legacy, synced],
      );
      final tracked = await raw.query(
        'tasks',
        columns: ['uuid'],
        where: 'id IN (?, ?)',
        whereArgs: [synced, moved],
      );
      for (final row in tracked) {
        await raw.insert('task_revisions', {
          'uuid': row['uuid'],
          'revision': 15,
          'snapshot': jsonEncode({'due_at': '2026-03-29', 'has_time': 0}),
        });
      }
      await raw.update('sync_state', {
        'applying': 0,
        'account': '["caldo", "test"]',
        'cursor': 17,
      });
      await raw.execute('PRAGMA user_version = 20');
      await db.close();

      raw = await db.database;
      final migrated = (await raw.query(
        'tasks',
        where: 'id = ?',
        whereArgs: [legacy],
      )).single;
      final expected = CivilDate.of(
        DateTime.fromMillisecondsSinceEpoch(legacyAt),
      );
      expect(migrated['due_day'], expected.toString());
      expect(migrated['due_at'], isNull);
      expect(migrated['updated_at'], 42);
      expect(migrated['dirty'], 0);
      expect((await db.getTask(synced))!.dueDate.toString(), '2026-03-29');
      expect((await db.getTask(moved))!.dueDate, expected);
      final timedRow = (await raw.query(
        'tasks',
        where: 'id = ?',
        whereArgs: [timed],
      )).single;
      expect(timedRow['due_day'], isNull);
      expect(timedRow['due_at'], instant);
      expect(await SyncStore(db).state(), ('["caldo", "test"]', 17));
    },
  );

  test('queries use civil day boundaries and instant bounds', () async {
    final db = AppDatabase.named('civil_query.db');
    addTearDown(db.close);
    await db.insert(
      task(
        'Past',
        day: CivilDate.of(DateTime.utc(2026, 3, 28)),
      ).copyWith(id: 5),
    );
    await db.insert(task('All day', day: march).copyWith(id: 6));
    await db.insert(
      task(
        'Timed',
        time: DateTime(2026, 3, 29, 12).millisecondsSinceEpoch,
      ).copyWith(id: 7),
    );
    await db.insert(
      task('End', day: CivilDate.of(DateTime.utc(2026, 3, 30))).copyWith(id: 8),
    );
    await db.insert(task('Undated').copyWith(id: 9));

    final day = await db.getTasksInRange(
      DateTime(2026, 3, 29),
      DateTime(2026, 3, 30),
    );
    expect(day.map((t) => t.title), ['All day', 'Timed']);
    expect((await db.getUndated()).map((t) => t.title), ['Undated']);
    expect((await db.getOverdue(DateTime(2026, 3, 29))).map((t) => t.title), [
      'Past',
    ]);
  });

  test(
    'sync and MCP share the legacy wire shape for the two due types',
    () async {
      final a = AppDatabase.named('civil_send.db');
      final b = AppDatabase.named('civil_receive.db');
      addTearDown(a.close);
      addTearDown(b.close);
      final server = FakeServer(revisioned: true);
      final sender = Sync(SyncStore(a), server: server);
      final receiver = Sync(SyncStore(b), server: server);
      final allDay = await a.insert(task('All day', day: march));
      await a.insert(task('Timed', time: instant).copyWith(id: 2));

      await sender.run();
      await receiver.run();

      final rows = {
        for (final row in await server.pull(0, 100))
          if (row.table == 'tasks') row.data!['title']: row.data!,
      };
      expect(rows['All day']!['due_at'], '2026-03-29');
      expect(rows['All day'], isNot(contains('due_day')));
      expect(rows['Timed']!['due_at'], instant);
      expect(Book.taskOf(rows['All day']!).dueDate, march);
      expect(Book.taskOf(rows['Timed']!).dueAt, instant);
      expect(Book.dataOf(allDay, 'list')['due_at'], '2026-03-29');
      final received = await (await b.database).query(
        'tasks',
        orderBy: 'title',
      );
      expect(received.first['due_day'], '2026-03-29');
      expect(received.first['due_at'], isNull);
      expect(received.last['due_day'], isNull);
      expect(received.last['due_at'], instant);

      // Time and day stay coupled when the revision protocol edits an
      // existing task, and the receiving device clears its previous due type.
      await a.update(allDay.copyWith(dueAt: instant, hasTime: true));
      await sender.run();
      await receiver.run();
      final changed = (await b.getTasks()).singleWhere(
        (t) => t.title == 'All day',
      );
      expect(changed.dueAt, instant);
      expect(changed.dueDate, isNull);
      expect(server.receivedEdits.single.toWire()['fields'], {
        'due_at': instant,
        'has_time': 1,
      });
      await a.update(allDay.copyWith(dueDate: march));
      await sender.run();
      await receiver.run();
      final reDated = (await b.getTasks()).singleWhere(
        (t) => t.title == 'All day',
      );
      expect(reDated.dueDate, march);
      expect(reDated.toMap()['due_at'], isNull);
      expect(sender.error.value, isNull);
      expect(receiver.error.value, isNull);
    },
  );

  test(
    'legacy numeric arrivals use the current date and invalid dates quarantine',
    () async {
      final db = AppDatabase.named('civil_legacy_sync.db');
      addTearDown(db.close);
      final syncStore = SyncStore(db);
      const account = '["caldo", "test"]';
      await syncStore.adopt(account, user: 'test');
      final legacy = DateTime.utc(2026, 3, 28, 15).millisecondsSinceEpoch;
      final result = await syncStore.applyFixture(
        [
          SyncRow(
            table: 'tasks',
            uuid: '10000000-0000-4000-8000-000000000001',
            data: {
              'title': 'Legacy',
              'created_at': 0,
              'has_time': 0,
              'due_at': legacy,
            },
            updatedAt: 1,
            seq: 1,
          ),
          const SyncRow(
            table: 'tasks',
            uuid: '10000000-0000-4000-8000-000000000002',
            data: {
              'title': 'Invalid',
              'created_at': 0,
              'has_time': 0,
              'due_at': '2026-02-29',
            },
            updatedAt: 1,
            seq: 2,
          ),
        ],
        2,
        account: account,
      );
      expect(result.rejected, 1);
      final allDay = (await db.getTasks()).single;
      expect(allDay.dueDate, CivilDate.fromLegacy(legacy));
      expect(allDay.toMap()['due_at'], isNull);
    },
  );

  test(
    'legacy timestamp rows pull and read through MCP with their original meaning',
    () async {
      final db = AppDatabase.named('civil_legacy_timestamps.db');
      addTearDown(db.close);
      final server = FakeServer(revisioned: true);
      final store = SyncStore(db);
      final sync = Sync(store, server: server);
      final visibleDay = CivilDate.of(
        DateTime.utc(2026, 12, 19, 0, 30).toLocal(),
      );
      final cases = <(String, int, String, Object?)>[
        (
          'UTC instant',
          1,
          '2026-12-19T15:00:00Z',
          DateTime.utc(2026, 12, 19, 15).millisecondsSinceEpoch,
        ),
        (
          'Offset instant',
          1,
          '2026-12-19T00:30:00+02:00',
          DateTime.utc(2026, 12, 18, 22, 30).millisecondsSinceEpoch,
        ),
        (
          'Unzoned instant',
          1,
          '2026-12-19T15:00:00',
          DateTime(2026, 12, 19, 15).millisecondsSinceEpoch,
        ),
        (
          'Timed date from the old wire',
          1,
          '2026-12-19',
          DateTime(2026, 12, 19).millisecondsSinceEpoch,
        ),
        (
          'Old all-day timestamp',
          0,
          '2026-12-19T00:30:00Z',
          visibleDay.toString(),
        ),
        ('Skipped bare date', 0, '2011-12-30', '2011-12-30'),
        ('Malformed instant', 1, '2026-12-19Tbad', null),
        ('Invalid civil day', 0, '2026-02-29', null),
      ];
      await sync.run();
      await server.push([
        for (final (index, entry) in cases.indexed)
          SyncRow(
            table: 'tasks',
            uuid:
                '10000000-0000-4000-8000-${(index + 1).toString().padLeft(12, '0')}',
            updatedAt: index + 1,
            data: {
              'title': entry.$1,
              'created_at': 0,
              'has_time': entry.$2,
              'due_at': entry.$3,
              'list_uuid': AppDatabase.defaultListUuid,
            },
          ),
      ]);
      await sync.run();
      expect(
        sync.error.value,
        isA<SyncPartial>().having((e) => e.rejected, 'count', 2),
      );

      final local = {for (final task in await db.getTasks()) task.title: task};
      final caldo = Caldo(FakeRemote(server));
      await caldo.refresh();
      final remote = {
        for (final held in caldo.book.tasks) held.task.title: held.task,
      };
      for (final (title, hasTime, _, expected) in cases) {
        final shown = remote[title]!;
        if (expected == null) {
          expect(local, isNot(contains(title)));
          expect(shown.due, isNull);
          continue;
        }
        final saved = local[title]!;
        expect(saved.toMap()[hasTime == 1 ? 'due_at' : 'due_day'], expected);
        expect(saved.toMap()[hasTime == 1 ? 'due_day' : 'due_at'], isNull);
        final mcpWire = Book.dataOf(shown, AppDatabase.defaultListUuid);
        expect(mcpWire['due_at'], expected);
        expect(mcpWire, isNot(contains('due_day')));
        await db.update(saved.copyWith(notes: 'Updated locally'));
      }
      final outgoing = {
        for (final row in (await store.outgoingPage(200)).rows)
          if (row.table == 'tasks') row.data!['title']: row.data!,
      };
      for (final (title, _, _, expected) in cases.where((r) => r.$4 != null)) {
        expect(outgoing[title]!['due_at'], expected);
        expect(outgoing[title], isNot(contains('due_day')));
      }
    },
  );

  test(
    'backups preserve civil dates and restore numeric legacy dates',
    () async {
      SharedPreferences.setMockInitialValues({});
      final source = AppDatabase.instance;
      final target = AppDatabase.named('civil_restore.db');
      addTearDown(source.close);
      addTearDown(target.close);
      final allDay = await source.insert(task('All day', day: march));
      await source.insert(task('Timed', time: instant).copyWith(id: 2));
      final saved = Backup.decode((await Backup.take()).encode());
      final day = saved.tables['tasks']!.singleWhere(
        (row) => row['id'] == allDay.id,
      );
      expect(day['due_day'], '2026-03-29');
      expect(day['due_at'], isNull);

      await target.replaceAll(saved.tables);
      expect((await target.getTask(allDay.id!))!.dueDate, march);
      expect((await target.getTask(2))!.dueAt, instant);

      final legacy = DateTime.utc(2026, 3, 28, 15).millisecondsSinceEpoch;
      final old = Backup(
        savedAt: saved.savedAt,
        schema: 17,
        tables: {
          ...saved.tables,
          'tasks': [
            {...day}
              ..remove('due_day')
              ..['due_at'] = legacy,
          ],
        },
        settings: saved.settings,
      );
      await target.replaceAll(Backup.decode(old.encode()).tables);
      expect(
        (await target.getTask(allDay.id!))!.dueDate,
        CivilDate.fromLegacy(legacy),
      );
      expect(
        (await (await target.database).query('tasks')).single['due_at'],
        isNull,
      );
    },
  );
}
