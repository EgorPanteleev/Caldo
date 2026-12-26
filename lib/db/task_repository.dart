import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'package:caldo_worker/models/completion.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo_worker/models/task_completion.dart';
import '../models/task_move.dart';
import 'package:caldo_worker/utils/days.dart';
import 'database_schema.dart';
import 'task_dispatch.dart';

/// Local task, completion and dispatch queries. Each command resolves the
/// current connection from its owner and keeps related writes together.
class TaskRepository {
  const TaskRepository(this._database);

  final Future<Database> Function() _database;
  static const _tasks = DatabaseSchema.tasks;
  static const _completions = DatabaseSchema.completions;
  static const _syncState = DatabaseSchema.syncState;
  static const _taskDispatches = DatabaseSchema.taskDispatches;
  static const _taskTickOutbox = DatabaseSchema.taskTickOutbox;

  // ---- Tasks --------------------------------------------------------------

  /// Every task, which is what the search screen asks for. [query] matches
  /// the title, the notes, a subtask or an attachment's name; when [includeDone] is false only open
  /// tasks come back.
  Future<List<Task>> getTasks({
    String query = '',
    bool includeDone = true,
  }) async {
    final db = await _database();
    final rows = await db.query(
      _tasks,
      where: includeDone ? null : 'done = 0',
      orderBy: _order,
    );
    return matching(rows.map(Task.fromMap).toList(), query);
  }

  /// Those of [tasks] whose title, notes, a step of their checklist or an
  /// attachment's name hold [query], in any case; all of them for none.
  static List<Task> matching(List<Task> tasks, String query) {
    if (query.isEmpty) return tasks;
    // Matched here rather than with LIKE, which SQLite folds case for in
    // ASCII alone: "задача" never found "Задача", and the LIKE ran ahead of
    // the match here and threw it away. The checklist and the attachments
    // are JSON besides, which a LIKE for "done" or "mime" matched in every
    // task that had either. A LIKE over four columns read every row anyway.
    final needle = query.toLowerCase();
    return [
      for (final task in tasks)
        if (_searchFields(
          task,
        ).any((text) => text.toLowerCase().contains(needle)))
          task,
    ];
  }

  /// Keep fields separate so matching cannot span a title and its notes.
  static Iterable<String> _searchFields(Task task) sync* {
    yield task.title;
    yield task.notes;
    for (final step in task.subtasks) {
      yield step.title;
    }
    for (final attachment in task.attachments) {
      yield attachment.name;
    }
  }

  /// Every dated task inside the calendar's half-open local day window.
  Future<List<Task>> getTasksInRange(DateTime from, DateTime to) async {
    final db = await _database();
    final rows = await db.query(
      _tasks,
      where: '(due_at >= ? AND due_at < ?) OR (due_day >= ? AND due_day < ?)',
      whereArgs: [
        _localBoundary(from),
        _localBoundary(to),
        CivilDate.of(from).toString(),
        CivilDate.of(to).toString(),
      ],
      orderBy: _order,
    );
    return rows.map(Task.fromMap).toList();
  }

  // The calendar uses UTC as a carrier for a day that the local zone skipped.
  // The timed range still starts and ends at the local wall-clock boundary.
  static int _localBoundary(DateTime day) => day.isUtc
      ? CivilDate.of(day).atLocal().millisecondsSinceEpoch
      : day.millisecondsSinceEpoch;

  /// Tasks with no due date at all — they belong to their list only.
  Future<List<Task>> getUndated() async {
    final db = await _database();
    final rows = await db.query(
      _tasks,
      where: 'due_at IS NULL AND due_day IS NULL',
      orderBy: _order,
    );
    return rows.map(Task.fromMap).toList();
  }

  /// What the board sorts into its columns: every open task, and every done
  /// one that is still kept. A repeating task is never among the done ones —
  /// ticked, it rolls on to its next round, which has not been started.
  Future<List<Task>> getBoard() async {
    final db = await _database();
    final rows = await db.query(_tasks);
    return rows.map(Task.fromMap).toList();
  }

  /// Holds the task references stable while the attachment sweep deletes
  /// unreferenced files. Restore publishes new files under the same lock.
  Future<void> withTaskSnapshot(
    Future<void> Function(List<Task>, Transaction) read,
  ) async {
    final db = await _database();
    await db.transaction((txn) async {
      final rows = await txn.query(_tasks);
      await read(rows.map(Task.fromMap).toList(), txn);
    });
  }

  /// Open tasks that were due before the local day [before] — the backlog.
  Future<List<Task>> getOverdue(DateTime before) async {
    final db = await _database();
    final rows = await db.query(
      _tasks,
      where: 'done = 0 AND (due_at < ? OR due_day < ?)',
      whereArgs: [_localBoundary(before), CivilDate.of(before).toString()],
      // High priority first and then however late each one is, unless the
      // backlog has been dragged into an order of its own — the rule a day
      // nobody has arranged follows (`TaskProvider._compare`).
      orderBy:
          '(sort_order IS NULL) ASC, sort_order ASC, priority DESC, '
          '$_dueOrder ASC',
    );
    return rows.map(Task.fromMap).toList();
  }

  /// The task with [id], or null if there is none any more — what a
  /// notification's button or the widget asks for, holding only an id.
  Future<Task?> getTask(int id) async {
    final db = await _database();
    final rows = await db.query(_tasks, where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : Task.fromMap(rows.first);
  }

  /// The task going by [uuid] on the server, as a chat names its own;
  /// null if it is not on this device.
  Future<Task?> taskByUuid(String uuid) async {
    final db = await _database();
    final rows = await db.query(_tasks, where: 'uuid = ?', whereArgs: [uuid]);
    return rows.isEmpty ? null : Task.fromMap(rows.first);
  }

  /// The uuid a task goes by on the server: the Agents tab's chats name
  /// their task by it.
  Future<String?> taskUuid(int id) async {
    final db = await _database();
    final rows = await db.query(
      _tasks,
      columns: ['uuid'],
      where: 'id = ?',
      whereArgs: [id],
    );
    return rows.isEmpty ? null : rows.first['uuid'] as String?;
  }

  /// Keep an unsent assignment and its original chat id across restarts.
  /// The server will mark or reopen the task when it accepts the chat.
  Future<TaskDispatch> queueTaskDispatch({
    required String owner,
    required Task selected,
    required String label,
    required Map<String, Object?> chat,
  }) async {
    final db = await _database();
    return db.transaction((txn) async {
      final held = (await txn.query(_syncState)).single['account'];
      if (held != null && held != owner) {
        throw StateError('This device’s tasks belong to another account.');
      }
      final id = selected.id;
      final row = id == null ? null : await _tickRow(txn, id);
      final current = row == null ? null : Task.fromMap(row);
      if (current == null ||
          current.done != selected.done ||
          current.completedAt != selected.completedAt ||
          current.tickMark != selected.tickMark) {
        throw StateError('The selected task was completed or removed.');
      }
      final task = row!['uuid'] as String;
      final earlier = (await txn.query(
        _taskDispatches,
        where:
            'owner = ? AND task_uuid = ? AND cancelled = 0 AND failure IS NULL',
        whereArgs: [owner, task],
      )).map(TaskDispatch.fromRow);
      for (final request in earlier) {
        if (request.stillApplies(current)) return request;
      }
      final request = TaskDispatch(
        owner: owner,
        chat: {...chat, 'task_uuid': task, 'title': current.title.trim()},
        label: label,
        completedAt: current.completedAt,
        tickMark: current.tickMark,
        reopenMark: current.done
            ? Task.reopenMark(task, current.occurrence)
            : null,
      );
      await txn.insert(_taskDispatches, request.toRow());
      return request;
    });
  }

  Future<List<TaskDispatch>> taskDispatches(String owner) async {
    final db = await _database();
    final rows = await db.query(
      _taskDispatches,
      where: 'owner = ?',
      whereArgs: [owner],
      orderBy: 'rowid',
    );
    return rows.map(TaskDispatch.fromRow).toList();
  }

  Future<TaskDispatch?> taskDispatch(String owner, String chat) async {
    final db = await _database();
    final row = (await db.query(
      _taskDispatches,
      where: 'owner = ? AND id = ?',
      whereArgs: [owner, chat],
    )).firstOrNull;
    return row == null ? null : TaskDispatch.fromRow(row);
  }

  Future<bool> cancelTaskDispatch(
    String owner,
    String chat, {
    bool removeChat = false,
  }) async {
    final db = await _database();
    final changed = await db.rawUpdate(
      'UPDATE $_taskDispatches SET cancelled = MAX(cancelled, ?) '
      'WHERE owner = ? AND id = ? AND failure IS NULL',
      [removeChat ? 2 : 1, owner, chat],
    );
    return changed != 0;
  }

  /// The server definitively rejected creation. Keep the failed opening
  /// for the user, unless they already asked to remove it.
  Future<void> rejectTaskDispatch(TaskDispatch request, String reason) async {
    final db = await _database();
    await db.transaction((txn) async {
      final keys = [request.owner, request.id];
      await txn.delete(
        _taskDispatches,
        where: 'owner = ? AND id = ? AND cancelled = 2',
        whereArgs: keys,
      );
      await txn.update(
        _taskDispatches,
        {'failure': reason, 'cancelled': 0},
        where: 'owner = ? AND id = ?',
        whereArgs: keys,
      );
    });
  }

  Future<bool> removeFailedTaskDispatch(TaskDispatch request) async {
    final db = await _database();
    final removed = await db.delete(
      _taskDispatches,
      where: 'owner = ? AND id = ? AND failure IS NOT NULL',
      whereArgs: [request.owner, request.id],
    );
    return removed != 0;
  }

  /// A cancellation queued during the request still needs its own reply,
  /// even if the create happened to finish first.
  Future<void> finishTaskDispatch(TaskDispatch request) async {
    final db = await _database();
    await db.delete(
      _taskDispatches,
      where: 'owner = ? AND id = ? AND cancelled = ? AND failure IS NULL',
      whereArgs: [request.owner, request.id, request.cancellation],
    );
  }

  Future<Task> insert(Task task) async {
    final db = await _database();
    final id = await db.insert(_tasks, task.toMap()..remove('id'));
    return task.copyWith(id: id);
  }

  Future<void> update(Task task) async {
    final db = await _database();
    await db.update(
      _tasks,
      task.toMap(),
      where: 'id = ?',
      whereArgs: [task.id],
    );
  }

  /// Deletes task [id] and its subtasks, to any depth: a subtask is a piece
  /// of its parent's work, and left behind it would be a piece of nothing.
  Future<void> delete(int id) => deleteAll([id]);

  /// Writes back every one of [tasks] in one transaction — for what is
  /// done to several picked out at once, which should not be left half done
  /// or cost a round trip each.
  Future<void> updateAll(List<Task> tasks) async {
    if (tasks.isEmpty) return;
    final db = await _database();
    final batch = db.batch();
    for (final task in tasks) {
      batch.update(_tasks, task.toMap(), where: 'id = ?', whereArgs: [task.id]);
    }
    await batch.commit(noResult: true);
  }

  /// Apply a day move and its destination ordering together. A card may
  /// have changed while it was lifted, so only the current row supplies
  /// its time and fields outside the move.
  Future<void> moveTasksToDay(
    List<Task> tasks,
    CivilDate? day, {
    List<Task>? among,
  }) async {
    if (tasks.isEmpty) return;
    final db = await _database();
    await db.transaction((txn) async {
      var moved = false;
      for (final shown in tasks) {
        if (await _writeDayMove(txn, shown, day) != null) moved = true;
      }
      if (!moved || among == null) return;
      final ordered = among.where((task) => task.id != null).toList();
      if (ordered.length < 2) return;
      // Old target rows can have left the day before this transaction.
      final match = day == null
          ? 'due_at IS NULL AND due_day IS NULL'
          : '(due_day = ? OR (due_at >= ? AND due_at < ?))';
      final dayArgs = day == null
          ? const <Object>[]
          : [
              day.toString(),
              _localBoundary(day.calendar),
              _localBoundary(addDays(day.calendar, 1)),
            ];
      final batch = txn.batch();
      for (var i = 0; i < ordered.length; i++) {
        final task = ordered[i];
        batch.update(
          _tasks,
          {'sort_order': i},
          where: 'id = ? AND created_at = ? AND list_id = ? AND $match',
          whereArgs: [task.id, task.createdAt, task.listId, ...dayArgs],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Put Off keeps the actual move so its Undo can be checked later.
  Future<TaskDayMove?> putTaskOff(Task shown, CivilDate day) async {
    final db = await _database();
    return db.transaction((txn) async {
      final move = await _writeDayMove(txn, shown, day);
      return move == null || move.changes.isEmpty ? null : move;
    });
  }

  Future<TaskDayMove?> _writeDayMove(
    Transaction txn,
    Task shown,
    CivilDate? day,
  ) async {
    final id = shown.id;
    if (id == null) return null;
    final row = await _tickRow(txn, id);
    if (row == null) return null;
    final current = Task.fromMap(row);
    // A repeat may have advanced while this card or its picker was open.
    if (current.occurrence != shown.occurrence) return null;
    final move = TaskDayMove(
      row['uuid'] as String,
      current,
      taskOnDay(current, day),
    );
    final fields = move.changes;
    if (fields.isNotEmpty) {
      await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [id]);
    }
    return move;
  }

  Future<bool> undoDayMove(TaskDayMove move) async {
    final id = move.after.id;
    if (id == null) return false;
    final db = await _database();
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null || row['uuid'] != move.uuid) return false;
      final fields = move.undoFields(Task.fromMap(row));
      if (fields.isEmpty) return false;
      await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [id]);
      return true;
    });
  }

  /// Moving groups changes the group and inherited colour together.
  Future<void> moveTasksToGroup(List<Task> tasks, int group) async {
    final db = await _database();
    final batch = db.batch();
    for (final task in tasks) {
      final id = task.id;
      if (id == null) continue;
      batch.update(
        _tasks,
        {'list_id': group, 'style_id': null},
        where: 'id = ? AND created_at = ? AND list_id != ?',
        whereArgs: [id, task.createdAt, group],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Deletes every one of [ids], with their subtasks, as [delete] does.
  Future<void> deleteAll(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await _database();
    await db.rawDelete(
      'WITH RECURSIVE gone(id) AS ('
      'SELECT id FROM $_tasks '
      'WHERE id IN (${List.filled(ids.length, '?').join(',')}) '
      'UNION SELECT t.id FROM $_tasks t JOIN gone g ON t.parent_id = g.id) '
      'DELETE FROM $_tasks WHERE id IN (SELECT id FROM gone)',
      ids,
    );
  }

  /// Every task that has a subtask or is one: few, and what a subtask's
  /// card, its form and an agent it is sent to need of the rest.
  Future<List<Task>> getFamilies() async {
    final db = await _database();
    // Find both sets of IDs through the parent index before fetching the
    // participating rows. Testing both conditions on every task scans the
    // whole table, even when only a few tasks belong to a family.
    final rows = await db.rawQuery('''
      SELECT t.* FROM (
        SELECT DISTINCT id FROM (
          SELECT id FROM $_tasks WHERE parent_id IS NOT NULL
          UNION ALL
          SELECT parent_id FROM $_tasks WHERE parent_id IS NOT NULL
        )
      ) AS family JOIN $_tasks AS t ON t.id = family.id
      ORDER BY t.created_at ASC, t.id ASC
    ''');
    return rows.map(Task.fromMap).toList();
  }

  // ---- Ticks ---------------------------------------------------------------

  /// A completion applies only to the occurrence shown to the caller.
  /// Its check, task update and Done entry all share the same transaction.
  Future<Task?> complete(Task task, int now) async {
    final id = task.id;
    if (id == null) return null;
    return setDone(id, task.occurrence, done: true, now: now);
  }

  Future<Task?> setDone(
    int id,
    String? occurrence, {
    required bool done,
    required int now,
    Stage reopenTo = Stage.notStarted,
  }) async {
    final db = await _database();
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return null;
      final current = Task.fromMap(row);
      final uuid = row['uuid'] as String;
      // Notifications from before the occurrence payload can still finish
      // an untouched one-off. They cannot identify a repeating occurrence.
      if (occurrence == null) {
        if (current.repeat.unit != RepeatUnit.none ||
            current.tickMark != null) {
          return null;
        }
      } else if (current.occurrence != occurrence) {
        // The widget can take its optimistic one-off tick straight back,
        // before it has drawn the committed row with its new occurrence.
        if (done ||
            !current.done ||
            current.tickMark != Task.tickId(uuid, occurrence) ||
            await _completionUuid(txn, current) != current.tickMark) {
          return null;
        }
      }
      if (current.done == done) return null;
      return done
          ? _complete(txn, current, uuid, now)
          : _reopen(txn, current, uuid, now, reopenTo);
    });
  }

  /// Commit a board move against the lane and occurrence the drag saw.
  Future<void> moveTaskToStage(Task shown, Stage stage, int now) async {
    final id = shown.id;
    if (id == null) return;
    final db = await _database();
    await db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return;
      final current = Task.fromMap(row);
      final moved = boardTaskMove(shown, current, stage, now);
      if (moved == null) return;
      final uuid = row['uuid'] as String;
      if (stage == Stage.done) {
        await _complete(txn, current, uuid, now);
      } else if (current.done) {
        await _reopen(txn, current, uuid, now, stage);
      } else {
        await txn.update(
          _tasks,
          moved.toMap(),
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// Completes the selected occurrences together; a stale selection is
  /// skipped individually, without moving the next recurrence or its log.
  Future<void> completeAll(List<Task> tasks, int now) =>
      _setAllDone(tasks, true, now);

  Future<void> reopenAll(List<Task> tasks, int now) =>
      _setAllDone(tasks, false, now);

  Future<void> _setAllDone(List<Task> tasks, bool done, int now) async {
    if (tasks.isEmpty) return;
    final db = await _database();
    await db.transaction((txn) async {
      for (final task in tasks) {
        final id = task.id;
        if (id == null) continue;
        final row = await _tickRow(txn, id);
        if (row == null) continue;
        final current = Task.fromMap(row);
        if (current.done == done || current.occurrence != task.occurrence) {
          continue;
        }
        final uuid = row['uuid'] as String;
        if (done) {
          await _complete(txn, current, uuid, now);
        } else {
          await _reopen(txn, current, uuid, now, Stage.notStarted);
        }
      }
    });
  }

  static Future<Map<String, Object?>?> _tickRow(
    Transaction txn,
    int id,
  ) async =>
      (await txn.query(_tasks, where: 'id = ?', whereArgs: [id])).firstOrNull;

  Future<Task> _complete(
    Transaction txn,
    Task task,
    String uuid,
    int now,
  ) async {
    final (task: written, :tickId, :entry) = completeOccurrence(
      task,
      taskUuid: uuid,
      now: now,
    );
    await txn.update(
      _tasks,
      written.toMap(),
      where: 'id = ?',
      whereArgs: [task.id],
    );
    final log = entry.toMap()..remove('id');
    await txn.insert(_completions, {...log, 'uuid': tickId});
    await _queueTick(txn, uuid, tickId);
    return written;
  }

  Future<Task> _reopen(
    Transaction txn,
    Task current,
    String uuid,
    int now,
    Stage stage,
  ) async {
    final written = current
        .toStage(stage, now)
        .copyWith(tickMark: Task.reopenMark(uuid, current.occurrence));
    await _writeUndo(txn, uuid, current, written);
    return written;
  }

  /// Undo the exact tick made from [original]. Restore its scheduling and
  /// completion fields without writing stale title, notes or other edits.
  Future<bool> undoCompletion(Task original) async {
    final id = original.id;
    if (id == null) return false;
    final db = await _database();
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return false;
      final current = Task.fromMap(row);
      final at = current.completedAt;
      final uuid = row['uuid'] as String;
      if (at == null ||
          current.tickMark != Task.tickId(uuid, original.occurrence) ||
          await _completionUuid(txn, current) != current.tickMark) {
        return false;
      }
      final after = original.completed(at).toMap();
      final fields = current.toMap();
      if (fields['due_day'] != after['due_day'] ||
          fields['due_at'] != after['due_at'] ||
          fields['repeat_rule'] != after['repeat_rule'] ||
          fields['has_time'] != after['has_time'] ||
          fields['done'] != after['done']) {
        return false;
      }
      final before = original.toMap();
      for (final key in [
        'due_at',
        'due_day',
        'repeat_rule',
        'done',
        'completed_at',
        'started_at',
        'snoozed_until',
        'agent_state',
        'subtasks',
      ]) {
        if (fields[key] == after[key]) fields[key] = before[key];
      }
      fields['tick_mark'] = Task.reopenMark(uuid, current.occurrence);
      await _writeUndo(txn, uuid, current, Task.fromMap(fields));
      return true;
    });
  }

  Future<void> _writeUndo(
    Transaction txn,
    String taskUuid,
    Task current,
    Task written,
  ) async {
    final fields = written.toMap();
    await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [current.id]);
    final tick = await _completionUuid(txn, current);
    if (tick != null) {
      await txn.delete(_completions, where: 'uuid = ?', whereArgs: [tick]);
      final before = current.toMap();
      await _queueTick(
        txn,
        taskUuid,
        tick,
        undoFields: {
          for (final MapEntry(:key, :value) in fields.entries)
            if (before[key] != value) key: value,
        },
      );
    }
  }

  /// A legacy completion can retain the previous tick's mark.
  static Future<String?> _completionUuid(Transaction txn, Task task) async {
    final rows = await txn.rawQuery(
      'SELECT uuid FROM $_completions WHERE task_id = ? AND done_at = ? '
      'ORDER BY (uuid = ?) DESC, id DESC LIMIT 1',
      [task.id, task.completedAt, task.tickMark],
    );
    return rows.firstOrNull?['uuid'] as String?;
  }

  /// The row or its tombstone stays local until a task request carries it.
  static Future<void> _queueTick(
    Transaction txn,
    String task,
    String tick, {
    Map<String, Object?>? undoFields,
  }) => txn.insert(_taskTickOutbox, {
    'log_uuid': tick,
    'task_uuid': task,
    'undo_fields': undoFields == null ? null : jsonEncode(undoFields),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Record tasks already sent to agents. Move only the observed occurrence
  /// to its new stage, bundling any removed Done entry with the task.
  Future<void> assignAgents(
    Map<Task, String> sent,
    Set<Task> later,
    int now,
  ) async {
    if (sent.isEmpty) return;
    final db = await _database();
    await db.transaction((txn) async {
      for (final MapEntry(key: shown, value: label) in sent.entries) {
        final id = shown.id;
        if (id == null) continue;
        final row = await _tickRow(txn, id);
        if (row == null) continue;
        final current = Task.fromMap(row);
        final sameOccurrence = current.occurrence == shown.occurrence;
        final waits = later.contains(shown);
        if (sameOccurrence && current.done) {
          await _reopen(
            txn,
            current,
            row['uuid'] as String,
            now,
            waits ? Stage.notStarted : Stage.inProgress,
          );
        }
        await txn.update(
          _tasks,
          {
            'agent': label,
            'agent_state': AgentState.waiting,
            if (sameOccurrence &&
                !current.done &&
                !waits &&
                current.startedAt == null)
              'started_at': now,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// The ticks made since [sinceMs], latest first.
  Future<List<Completion>> getCompletions(int sinceMs) async {
    final db = await _database();
    final rows = await db.query(
      _completions,
      where: 'done_at >= ?',
      whereArgs: [sinceMs],
      orderBy: 'done_at DESC, id DESC',
    );
    return rows.map(Completion.fromMap).toList();
  }

  /// Removes every completed task. A subtask still open under one stays,
  /// standing alone — as when its parent is deleted on another device —
  /// rather than pointing at a task that is gone, or going with it: it is
  /// work still to do.
  Future<int> clearCompleted() async {
    final db = await _database();
    return db.transaction((txn) async {
      await txn.rawUpdate(
        'UPDATE $_tasks SET parent_id = NULL WHERE done = 0 AND parent_id IN '
        '(SELECT id FROM $_tasks WHERE done = 1)',
      );
      return txn.delete(_tasks, where: 'done = 1');
    });
  }

  /// Open first, then by priority, highest first, then by due date (undated
  /// last), then newest first. A hand-placed task goes where it was put;
  /// one that has never been dragged falls through to the ordinary rules,
  /// after the placed ones.
  ///
  /// The placement is read before the date, not after it. A run the user has
  /// arranged by hand — the overdue backlog, the undated tail — is made of
  /// tasks from different days, and sorting by date first would quietly undo
  /// the arranging. A day's own tasks share a date anyway, so nothing changes
  /// for them.
  ///
  /// Done tasks are in the order they were ticked, the latest last — see
  /// `TaskProvider._compare`. For open tasks the `CASE` is null throughout
  /// and changes nothing.
  // Only sorting needs an instant for an all-day task. The range queries
  // compare the stored date directly and can use each due column's index.
  static const _dueOrder =
      "COALESCE(due_at, CAST(strftime('%s', due_day, 'utc') AS INTEGER) * 1000)";

  static const _order =
      'done ASC, CASE WHEN done = 1 THEN completed_at END ASC, '
      '(sort_order IS NULL) ASC, sort_order ASC, priority DESC, '
      '(due_at IS NULL AND due_day IS NULL) ASC, $_dueOrder ASC, created_at DESC';

  /// Writes the order a day was dragged into: the position of each id in
  /// [ids] becomes its `sort_order`. Every task of the day is written, not
  /// only the one that moved, so the day is left with a complete order rather
  /// than one task holding a number and the rest guessing.
  Future<void> setOrder(List<int> ids) async {
    final db = await _database();
    final batch = db.batch();
    for (var i = 0; i < ids.length; i++) {
      batch.update(
        _tasks,
        {'sort_order': i},
        where: 'id = ?',
        whereArgs: [ids[i]],
      );
    }
    await batch.commit(noResult: true);
  }
}

/// Case-folded fields for a search that keeps the same task snapshot while
/// the user types. Keeping fields separate preserves the one-shot match.
class TaskSearch {
  TaskSearch(List<Task> tasks)
    : _rows = [
        for (final task in tasks)
          (
            task,
            TaskRepository._searchFields(
              task,
            ).map((text) => text.toLowerCase()).toList(),
          ),
      ];

  final List<(Task, List<String>)> _rows;

  List<Task> matching(String query) {
    final needle = query.toLowerCase();
    return [
      for (final (task, fields) in _rows)
        if (fields.any((text) => text.contains(needle))) task,
    ];
  }
}
