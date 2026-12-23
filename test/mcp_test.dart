import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/mcp/book.dart';
import 'package:caldo_worker/mcp/protocol.dart';
import 'package:caldo_worker/mcp/tools.dart';
import 'package:caldo/models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_remote.dart';
import 'support/fake_server.dart';
import 'support/test_db.dart';

void main() {
  setUpAll(initTestDatabase);

  late FakeServer server;
  late FakeRemote remote;
  late Phone phone;
  late Caldo caldo;

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  DateTime dayAfter(int n) => DateTime(today.year, today.month, today.day + n);
  String iso(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Runs [tool] as Claude would, and says what it answered.
  Future<String> run(
    String tool, [
    Map<String, Object?> args = const {},
  ]) async {
    final server = McpServer(
      tools: caldo.tools,
      name: 'caldo',
      version: 'test',
      instructions: Caldo.instructions,
      before: caldo.refresh,
    );
    final answer = await server.call(
      caldo.tools.singleWhere((t) => t.name == tool),
      args,
    );
    final text = ((answer['content'] as List).single as Map)['text'] as String;
    if (answer['isError'] == true) throw Refusal(text);
    return text;
  }

  /// The id the MCP server shows for the task called [title].
  String idOf(String title) =>
      caldo.book.tasks.singleWhere((h) => h.task.title == title).id;

  setUp(() async {
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase('$dir/mcp_phone.db');
    server = FakeServer();
    remote = FakeRemote(server);
    phone = Phone('mcp_phone.db', server);
    // The phone has been signed in: its default group is on the server.
    await phone.round();
    caldo = Caldo(remote);
  });

  tearDown(() => phone.db.close());

  test('the default group is the one every device shares', () {
    expect(Book.homeUuid, AppDatabase.defaultListUuid);
  });

  test(
    'a task added here arrives on the phone as the app writes one',
    () async {
      final work = await phone.db.insertList(
        TaskList(name: 'Work', styleId: 'teal', createdAt: 1),
      );
      await phone.round();

      await run('add_task', {
        'title': 'Dentist',
        'date': iso(dayAfter(2)),
        'time': '15:00',
        'end': '16:30',
        'priority': 'high',
        'checklist': ['Insurance card', 'Questions'],
        'remind_before_minutes': 30,
      });
      await run('add_task', {
        'title': 'Report',
        'group': 'work',
        'date': iso(dayAfter(1)),
        'repeat': 'FREQ=WEEKLY;BYDAY=1,4',
        'notes': 'Q4 figures',
      });
      await run('add_task', {'title': 'Someday'});
      await phone.round();

      final dentist = await phone.named('Dentist');
      expect(
        dentist.due,
        DateTime(dayAfter(2).year, dayAfter(2).month, dayAfter(2).day, 15),
      );
      expect(dentist.hasTime, isTrue);
      expect(dentist.duration, 90);
      expect(dentist.priority, Priority.high);
      expect(dentist.subtasks.map((s) => s.title), [
        'Insurance card',
        'Questions',
      ]);
      expect(dentist.remindBefore, 30);
      expect(dentist.listId, 1);

      // All day: the phone's own midnight of that day.
      final report = await phone.named('Report');
      expect(report.due, dayAfter(1));
      expect(report.hasTime, isFalse);
      expect(report.listId, work.id);
      expect(
        report.repeat,
        const Repeat(unit: RepeatUnit.week, weekdays: {1, 4}),
      );
      expect(report.notes, 'Q4 figures');

      expect((await phone.named('Someday')).dueAt, isNull);
    },
  );

  test('an agent says on its task where it stands, and answers', () async {
    await run('add_task', {'title': 'Tidy the downloads', 'notes': 'PDFs'});
    await caldo.refresh();
    final uuid = caldo.book.tasks.single.uuid;

    await caldo.agentSays(uuid, state: AgentState.working);
    await phone.round();
    var task = await phone.named('Tidy the downloads');
    expect(task.agentState, AgentState.working);
    // At work, it is under way on the board.
    expect(task.stage, Stage.inProgress);
    expect(await run('agenda'), contains('agent: working'));

    await caldo.agentSays(
      uuid,
      state: AgentState.review,
      note: 'Moved 12 files.',
      who: 'Claude',
    );
    await phone.round();
    task = await phone.named('Tidy the downloads');
    expect(task.agentState, AgentState.review);
    expect(task.notes, startsWith('PDFs\n\n— Claude, '));
    expect(task.notes, endsWith('—\nMoved 12 files.'));
    // Not ticked off: the user does that.
    expect(task.done, isFalse);

    // Once ticked off, the user has moved on: nothing more is written.
    await phone.db.update(task.completed(1));
    await phone.round();
    await caldo.agentSays(uuid, state: AgentState.failed, note: 'Late.');
    await phone.round();
    task = await phone.named('Tidy the downloads');
    expect(task.notes, isNot(contains('Late.')));
  });

  test('a task handed to Claude here is handed over on the phone', () async {
    await run('add_task', {'title': 'Tidy the downloads', 'claude': 'haiku'});
    await phone.round();
    expect((await phone.named('Tidy the downloads')).claude, 'haiku');
    expect(
      await run('task', {'id': idOf('Tidy the downloads')}),
      contains('Handed to Claude: haiku'),
    );

    await run('update_task', {
      'id': idOf('Tidy the downloads'),
      'claude': 'none',
    });
    await phone.round();
    expect((await phone.named('Tidy the downloads')).claude, isNull);
    await expectLater(
      run('update_task', {'id': idOf('Tidy the downloads'), 'claude': 'gpt'}),
      throwsA(isA<Refusal>()),
    );
  });

  test('the agenda reads what the phone has, day by day', () async {
    final at = DateTime.now().millisecondsSinceEpoch;
    await phone.db.insert(
      Task(
        listId: 1,
        title: 'Late',
        dueAt: dayAfter(-3).millisecondsSinceEpoch,
        createdAt: at,
      ),
    );
    await phone.db.insert(
      Task(
        listId: 1,
        title: 'Shop',
        dueAt: today.millisecondsSinceEpoch,
        createdAt: at,
      ),
    );
    await phone.db.insert(
      Task(
        listId: 1,
        title: 'Call',
        dueAt: dayAfter(1).add(const Duration(hours: 9)).millisecondsSinceEpoch,
        hasTime: true,
        createdAt: at,
      ),
    );
    await phone.db.insertSpecialDay(
      SpecialDay(
        name: 'Mum',
        month: dayAfter(1).month,
        day: dayAfter(1).day,
        year: 1960,
      ),
    );
    await phone.round();

    final agenda = await run('agenda');
    final lines = agenda.split('\n');
    int lineOf(String text) => lines.indexWhere((l) => l.contains(text));

    expect(lineOf('Overdue'), lessThan(lineOf('Late')));
    expect(lineOf('Late'), lessThan(lineOf('(today)')));
    expect(lineOf('(today)'), lessThan(lineOf('Shop')));
    expect(lineOf('Shop'), lessThan(lineOf('Mum')));
    expect(lines[lineOf('Call')], contains('09:00 Call'));
    expect(lines[lineOf('Mum')], contains('turns ${dayAfter(1).year - 1960}'));
  });

  test(
    'a tick here is the app\'s tick: logged, and a repeat rolls on',
    () async {
      final at = DateTime.now().millisecondsSinceEpoch;
      await phone.db.insert(
        Task(
          listId: 1,
          title: 'Once',
          dueAt: today.millisecondsSinceEpoch,
          createdAt: at,
        ),
      );
      await phone.db.insert(
        Task(
          listId: 1,
          title: 'Plants',
          dueAt: today.millisecondsSinceEpoch,
          repeat: Repeat.weekly,
          subtasks: const [Subtask('Ficus', done: true)],
          createdAt: at,
        ),
      );
      await phone.round();
      await caldo.refresh();

      expect(
        await run('complete_task', {'id': idOf('Once')}),
        contains('Ticked off'),
      );
      final plantsId = '[${idOf('Plants')}]';
      await expectLater(
        run('complete_task', {'id': plantsId}),
        throwsA(isA<Refusal>()),
      );
      final rolled = await run('complete_task', {
        'id': plantsId,
        'occurrence': caldo.book.tasks
            .singleWhere((h) => h.task.title == 'Plants')
            .task
            .occurrence,
      });
      expect(rolled, contains(iso(dayAfter(7))));
      await phone.round();

      expect((await phone.named('Once')).done, isTrue);
      final plants = await phone.named('Plants');
      expect(plants.done, isFalse);
      expect(plants.dueDay, dayAfter(7));
      expect(plants.subtasks.single.done, isFalse);
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 2);

      // Out of Done takes the tick back, and its line in the log.
      await run('set_stage', {'id': idOf('Once'), 'stage': 'in_progress'});
      await phone.round();
      final once = await phone.named('Once');
      expect(once.done, isFalse);
      expect(once.stage, Stage.inProgress);
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 1);
    },
  );

  test(
    'MCP retry of an occurrence and a local tick share one Done entry',
    () async {
      server.revisioned = true;
      final at = now.millisecondsSinceEpoch;
      final shown = await phone.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          dueAt: today.millisecondsSinceEpoch,
          createdAt: at,
          repeat: Repeat.daily,
        ),
      );
      await phone.round();
      await caldo.refresh();
      final id = idOf('Water');
      expect(await run('task', {'id': id}), contains(shown.occurrence));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await phone.db.complete(shown, at);
      final args = {'id': id, 'occurrence': shown.occurrence};
      await run('complete_task', args);
      await expectLater(run('complete_task', args), throwsA(isA<Refusal>()));
      await phone.round();
      expect((await phone.named('Water')).dueDay, dayAfter(1));
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 1);

      final next = (await phone.named('Water')).occurrence;
      await run('complete_task', {'id': id, 'occurrence': next});
      await phone.round();
      expect((await phone.named('Water')).dueDay, dayAfter(2));
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 2);
    },
  );

  for (final (label, repeat) in [
    ('one-off', Repeat.none),
    ('repeating', Repeat.daily),
  ]) {
    test(
      'SQLite and MCP complete a $label task with the same snapshot',
      () async {
        server.revisioned = true;
        caldo = Caldo(remote, now: () => now);
        final at = now.millisecondsSinceEpoch;
        final work = await phone.db.insertList(
          TaskList(name: 'Work', styleId: 'teal', createdAt: at),
        );
        final shown = await phone.db.insert(
          Task(
            listId: work.id!,
            title: 'Water',
            styleId: 'pink',
            dueAt: today.millisecondsSinceEpoch,
            createdAt: at,
            repeat: repeat,
          ),
        );
        await phone.round();
        await caldo.refresh();
        final held = caldo.book.tasks.single;

        final localTask = (await phone.db.complete(shown, at))!;
        final localEntry = (await phone.db.getCompletions(0)).single;
        expect(localEntry.taskId, shown.id);
        expect(localEntry.listId, work.id);

        await run('complete_task', {
          'id': held.id,
          'occurrence': shown.occurrence,
        });
        final remoteTask = caldo.book.tasks.single.task;
        expect(remoteTask.occurrence, localTask.occurrence);
        expect(remoteTask.done, repeat.isNone);
        expect(remoteTask.dueDay, repeat.isNone ? today : dayAfter(1));
        expect(caldo.book.row('completions', localTask.tickMark!)?.data, {
          'task_uuid': held.uuid,
          'list_uuid': held.group,
          'title': localEntry.title,
          'style_id': localEntry.styleId,
          'done_at': localEntry.doneAt,
        });
      },
    );
  }

  test(
    'an offline tick cannot restore an occurrence MCP has already undone',
    () async {
      server.revisioned = true;
      final at = now.millisecondsSinceEpoch;
      final shown = await phone.db.insert(
        Task(listId: 1, title: 'Water', createdAt: at),
      );
      await phone.round();
      await caldo.refresh();
      final id = idOf('Water');
      await run('complete_task', {'id': id});
      await run('set_stage', {'id': id, 'stage': 'not_started'});

      final offline = (await phone.db.complete(shown, at))!;
      await phone.db.update(offline.copyWith(notes: 'Made offline'));
      await phone.round();
      final current = await phone.named('Water');
      expect(current.done, isFalse);
      expect(current.notes, 'Made offline');
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 0);
    },
  );

  for (final (label, oldLogDeleted, reopenOnPhone) in [
    ('MCP with a tombstone', true, false),
    ('MCP with an older live log', false, false),
    ('SQLite with an older live log', false, true),
  ]) {
    test(
      'reopening a legacy re-completion targets its own Done entry ($label)',
      () async {
        server.revisioned = true;
        final open = await phone.db.insert(
          Task(
            listId: 1,
            title: 'Water',
            createdAt: now.millisecondsSinceEpoch,
          ),
        );
        await phone.round();
        await caldo.refresh();
        final id = idOf('Water');
        await run('complete_task', {'id': id});
        await phone.round();
        final first = await phone.named('Water');
        final uuid = caldo.book.tasks.single.uuid;
        final at = first.completedAt! + 1;
        final stamp = caldo.book.row('tasks', uuid)!.updatedAt + 1;
        const newLog = 'bbbbbbbb-0000-4000-8000-000000000001';

        // An old client writes only columns it knows, leaving tick_mark in place.
        await server.push([
          SyncRow(
            table: 'tasks',
            uuid: uuid,
            updatedAt: stamp,
            data: {'done': 0, 'completed_at': null},
          ),
          if (oldLogDeleted)
            SyncRow(
              table: 'completions',
              uuid: first.tickMark!,
              updatedAt: stamp,
              deleted: true,
            ),
        ]);
        await server.push([
          SyncRow(
            table: 'tasks',
            uuid: uuid,
            updatedAt: stamp + 1,
            data: {'done': 1, 'completed_at': at},
          ),
          SyncRow(
            table: 'completions',
            uuid: newLog,
            updatedAt: stamp + 1,
            data: {'task_uuid': uuid, 'title': 'Water', 'done_at': at},
          ),
        ]);
        await phone.round();
        final latest = await phone.named('Water');
        expect(latest.tickMark, first.tickMark);
        expect(latest.completedAt, at);

        final args = {'id': id, 'stage': 'not_started'};
        await expectLater(
          run('set_stage', {...args, 'occurrence': first.occurrence}),
          throwsA(isA<Refusal>()),
        );
        if (reopenOnPhone) {
          expect(
            await phone.db.setDone(
              open.id!,
              open.occurrence,
              done: false,
              now: at + 1,
            ),
            isNull,
          );
          expect(await phone.db.undoCompletion(open), isFalse);
          expect(
            await phone.db.setDone(
              latest.id!,
              latest.occurrence,
              done: false,
              now: at + 1,
            ),
            isNotNull,
          );
        } else {
          expect(
            await run('set_stage', {...args, 'occurrence': latest.occurrence}),
            contains('Reopened'),
          );
        }
        await phone.round();
        expect((await phone.named('Water')).done, isFalse);
        final logs = await phone.db.getCompletions(0);
        expect(
          logs.map((row) => row.doneAt),
          oldLogDeleted ? isEmpty : [first.completedAt],
        );
      },
    );
  }

  test(
    'MCP compares the revision at write time before creating a tick',
    () async {
      await run('add_task', {'title': 'Remote'});
      final taskId = idOf('Remote');
      final task = caldo.book.tasks.single;
      remote.meanwhile = () => server.push([
        SyncRow(
          table: 'tasks',
          uuid: task.uuid,
          deleted: true,
          updatedAt: now.millisecondsSinceEpoch + 100000,
        ),
      ]);
      await expectLater(
        run('complete_task', {'id': taskId}),
        throwsA(isA<Refusal>()),
      );
      await phone.round();
      expect(await phone.count('SELECT COUNT(*) FROM tasks'), 0);
      expect(await phone.count('SELECT COUNT(*) FROM completions'), 0);
    },
  );

  test('an edit sends only what it changed', () async {
    final at = DateTime.now().millisecondsSinceEpoch;
    final task = await phone.db.insert(
      Task(
        listId: 1,
        title: 'Draft',
        dueAt: today.millisecondsSinceEpoch,
        createdAt: at,
      ),
    );
    await phone.round();
    await caldo.refresh();

    // The phone renames it, and has not synced when the notes are written.
    await Future.delayed(const Duration(milliseconds: 5));
    await phone.db.update(task.copyWith(title: 'Draft letter'));
    await phone.round();
    await run('update_task', {
      'id': idOf('Draft'),
      'append_notes': 'Ask about the deposit.',
      'date': iso(dayAfter(3)),
    });
    await phone.round();

    final got = await phone.named('Draft letter');
    expect(got.notes, 'Ask about the deposit.');
    expect(got.dueDay, dayAfter(3));
  });

  group('known-task revisions', () {
    late String id;
    late ServerRow original;

    setUp(() async {
      await run('add_task', {'title': 'Revision', 'notes': 'Original'});
      id = idOf('Revision');
      final uuid = caldo.book.tasks.single.uuid;
      original = caldo.book.row('tasks', uuid)!;
      server.revisioned = true;
    });

    Future<void> changeOnServer(Map<String, Object?> data) => server.push([
      SyncRow(
        table: 'tasks',
        uuid: original.uuid,
        data: data,
        updatedAt: original.updatedAt + 1,
      ),
    ]);

    test('a disjoint device edit survives and appears in read-back', () async {
      remote.beforeEdit = () => changeOnServer({'title': 'Renamed on phone'});
      final answer = await run('update_task', {'id': id, 'notes': 'From MCP'});

      final edit = remote.editAttempts.single;
      expect(edit.base, original.seq);
      expect(edit.fields, {'notes': 'From MCP'});
      expect(answer, contains('Renamed on phone'));
      await phone.round();
      expect((await phone.named('Renamed on phone')).notes, 'From MCP');
    });

    test(
      'a lost receipt retries the same patch without undoing a later edit',
      () async {
        remote.loseEditReceipt = true;
        server.afterEdits = () async {
          server.afterEdits = null;
          await changeOnServer({'notes': 'Newer phone edit'});
        };

        await expectLater(
          run('update_task', {'id': id, 'append_notes': 'Added once'}),
          throwsA(isA<Refusal>()),
        );
        expect(remote.editAttempts, hasLength(2));
        expect(remote.editAttempts.last, same(remote.editAttempts.first));
        expect(remote.editAttempts.first.fields, {
          'notes': 'Original\n\nAdded once',
        });
        expect(
          server.dataOf('tasks', original.uuid)?['notes'],
          'Newer phone edit',
        );
      },
    );

    test('a lost receipt with no later edit succeeds exactly once', () async {
      remote.loseEditReceipt = true;

      expect(
        await run('update_task', {'id': id, 'append_notes': 'Once'}),
        contains('Updated'),
      );
      expect(remote.editAttempts, hasLength(2));
      expect(remote.editAttempts.last.id, remote.editAttempts.first.id);
      final stored = caldo.book.row('tasks', original.uuid)!;
      expect(stored.updatedAt, original.updatedAt + 1);
      expect(stored.data?['notes'], 'Original\n\nOnce');
    });

    test(
      'a missing RPC after a lost receipt never falls back to push',
      () async {
        remote.loseEditReceipt = true;
        server.afterEdits = () async {
          server.revisioned = false;
        };

        await expectLater(
          run('update_task', {'id': id, 'title': 'Committed'}),
          throwsA(isA<Refusal>()),
        );
        expect(remote.editAttempts, hasLength(2));
        await caldo.refresh();
        final stored = caldo.book.row('tasks', original.uuid)!;
        expect(stored.updatedAt, original.updatedAt + 1);
        expect(stored.data?['title'], 'Committed');
      },
    );

    test('an older sparse row does not send unchanged defaults', () async {
      final uuid = newUuid();
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          data: {'title': 'Sparse', 'created_at': original.updatedAt},
          updatedAt: original.updatedAt,
        ),
      ]);
      remote.beforeEdit = () => server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          data: const {'notes': 'Added on phone'},
          updatedAt: original.updatedAt + 1,
        ),
      ]);

      await run('update_task', {'id': uuid, 'title': 'Only title changed'});
      expect(remote.editAttempts.single.fields, {
        'title': 'Only title changed',
      });
      expect(server.dataOf('tasks', uuid)?['notes'], 'Added on phone');
    });

    test('a concurrent tombstone is never revived by a field edit', () async {
      remote.beforeEdit = () => server.push([
        SyncRow(
          table: 'tasks',
          uuid: original.uuid,
          deleted: true,
          updatedAt: original.updatedAt + 1,
        ),
      ]);

      await expectLater(
        run('update_task', {'id': id, 'title': 'Stale'}),
        throwsA(isA<Refusal>()),
      );
      expect(remote.editAttempts, hasLength(1));
      expect(caldo.book.row('tasks', original.uuid)!.deleted, isTrue);
      expect(caldo.book.tasks, isEmpty);
    });

    test(
      'date fields travel together even when only the day changes',
      () async {
        await run('update_task', {'id': id, 'date': iso(dayAfter(1))});
        await run('update_task', {'id': id, 'date': iso(dayAfter(2))});

        expect(remote.editAttempts.last.fields, {
          'due_at': iso(dayAfter(2)),
          'has_time': 0,
        });
      },
    );

    test('uses the old push if the revision RPC is missing', () async {
      server.revisioned = false;
      expect(
        await run('update_task', {'id': id, 'notes': 'Legacy'}),
        contains('Updated'),
      );
      expect(remote.editAttempts, hasLength(1));
      expect(server.receivedEdits, isEmpty);
      expect(server.dataOf('tasks', original.uuid)?['notes'], 'Legacy');
    });

    test('uses the old push when the row has no committed revision', () async {
      remote.omitRevisions = true;
      // Use a fresh MCP session to read a feed without revision numbers.
      caldo = Caldo(remote);
      expect(
        await run('update_task', {'id': id, 'notes': 'Unbased'}),
        contains('Updated'),
      );
      expect(remote.editAttempts, isEmpty);
      expect(server.dataOf('tasks', original.uuid)?['notes'], 'Unbased');
    });
  });

  test('an edit that lost to another device says so', () async {
    final at = DateTime.now().millisecondsSinceEpoch;
    await phone.db.insert(Task(listId: 1, title: 'Race', createdAt: at));
    await phone.round();
    await caldo.refresh();
    final uuid = caldo.book.tasks.single.uuid;

    remote.meanwhile = () => server.push([
      SyncRow(
        table: 'tasks',
        uuid: uuid,
        data: const {'title': 'Race won'},
        updatedAt: DateTime.now().millisecondsSinceEpoch + 60000,
      ),
    ]);
    await expectLater(
      run('update_task', {'id': idOf('Race'), 'title': 'Race lost'}),
      throwsA(isA<Refusal>()),
    );
  });

  test('a deletion reaches the phone', () async {
    await phone.db.insert(Task(listId: 1, title: 'Gone', createdAt: 1));
    await phone.round();
    await caldo.refresh();

    await run('delete_task', {'id': idOf('Gone')});
    await phone.round();

    expect(
      await phone.count("SELECT COUNT(*) FROM tasks WHERE title = 'Gone'"),
      0,
    );
  });

  test('a subtask added here hangs from its parent on the phone', () async {
    final work = await phone.db.insertList(
      TaskList(name: 'Work', styleId: 'teal', createdAt: 1),
    );
    final release = await phone.db.insert(
      Task(
        listId: work.id!,
        title: 'Release',
        notes: 'By Friday.',
        createdAt: 1,
      ),
    );
    await phone.round();
    await caldo.refresh();

    final added = await run('add_task', {
      'title': 'Write the notes',
      'parent': idOf('Release'),
    });
    expect(added, contains('under [${idOf('Release')}] Release'));
    await phone.round();
    final there = await phone.named('Write the notes');
    expect(there.parentId, release.id);
    expect(there.listId, work.id, reason: 'it goes where its parent is');

    await caldo.refresh();
    final told = await run('task', {'id': idOf('Write the notes')});
    expect(told, contains('Part of: [${idOf('Release')}] Release'));
    expect(
      await run('task', {'id': idOf('Release')}),
      contains('Subtasks:\n  - '),
    );
    final held = caldo.book.tasks.singleWhere(
      (h) => h.task.title == 'Write the notes',
    );
    expect(
      taskMessage(
        held.task,
        '',
        parents: [for (final p in caldo.book.parentsOf(held)) p.task],
      ),
      contains('Parent task: Release\nNotes:\nBy Friday.'),
    );

    expect(
      await run('delete_task', {'id': idOf('Release')}),
      endsWith('and its 1 subtask.'),
    );
    await phone.round();
    expect(await phone.count('SELECT COUNT(*) FROM tasks'), 0);
  });

  test('a special day added here is on the phone', () async {
    await run('add_special_day', {
      'name': 'Anna',
      'month': 2,
      'day': 29,
      'year': 1992,
    });
    await phone.round();

    final day = (await phone.db.getSpecialDays()).single;
    expect(day.name, 'Anna');
    expect((day.month, day.day, day.year), (2, 29, 1992));
    expect(day.kind, SpecialKind.birthday);
    expect(day.styleId, 'pink');
  });

  test('ids, groups and words that do not fit are turned down', () async {
    await phone.db.insert(Task(listId: 1, title: 'One', createdAt: 1));
    await phone.round();

    for (final (tool, args) in [
      ('task', {'id': 'ffffffff'}),
      ('add_task', {'title': 'X', 'group': 'Nowhere'}),
      ('add_task', {'title': 'X', 'time': '10:00'}),
      ('add_task', {'title': 'X', 'date': '2026-02-30'}),
      ('add_task', {'title': 'X', 'date': 'today', 'repeat': 'sometimes'}),
      (
        'add_task',
        {'title': 'X', 'date': 'today', 'time': '10:00', 'end': '09:00'},
      ),
    ]) {
      await expectLater(
        run(tool, args),
        throwsA(isA<Refusal>()),
        reason: '$tool $args',
      );
    }
    expect(await phone.count('SELECT COUNT(*) FROM tasks'), 1);
  });

  test('speaks MCP over stdio', () async {
    final mcp = McpServer(
      tools: caldo.tools,
      name: 'caldo',
      version: 'test',
      instructions: Caldo.instructions,
      before: caldo.refresh,
    );
    final said = <Map<String, Object?>>[];
    final lines = [
      {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18', 'capabilities': {}},
      },
      {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'},
      {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'groups', 'arguments': {}},
      },
      {'jsonrpc': '2.0', 'id': 4, 'method': 'nope'},
    ].map((m) => '${jsonEncode(m)}\n');
    await mcp.serve(
      Stream.fromIterable([utf8.encode(lines.join())]),
      (line) => said.add(jsonDecode(line) as Map<String, Object?>),
    );

    expect(said.map((m) => m['id']), [1, 2, 3, 4]);
    expect((said[0]['result'] as Map)['protocolVersion'], '2025-06-18');
    final tools = ((said[1]['result'] as Map)['tools'] as List).cast<Map>();
    expect(tools.map((t) => t['name']), contains('agenda'));
    final answer = said[2]['result'] as Map;
    expect(answer['isError'], isFalse);
    expect(
      ((answer['content'] as List).single as Map)['text'],
      contains('Personal (default)'),
    );
    expect((said[3]['error'] as Map)['code'], -32601);
  });
}
