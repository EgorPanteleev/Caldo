part of 'sync_store.dart';

/// The exact command and local state that produced it. Kept until the
/// server gives a definitive receipt.
class TaskMutation {
  final String id;
  final int base;
  final Map<String, Object?>? snapshot;
  final Map<String, Object?> fields;
  final List<SyncRow> ticks;
  final int? initialUpdatedAt;
  final Map<String, Object?>? initialBaseline;

  /// The server-side occurrence this local transition started from.
  final Map<String, Object?>? tickGuard;

  const TaskMutation(
    this.id,
    this.base,
    this.snapshot,
    this.fields, {
    this.tickGuard,
    this.ticks = const [],
    this.initialUpdatedAt,
    this.initialBaseline,
  });

  bool get requiresCompletionRpc =>
      base == 0 || tickGuard != null || ticks.isNotEmpty;

  static const tickPreconditions = {
    'tick_mark',
    'done',
    'completed_at',
    'due_at',
    'has_time',
    'repeat_rule',
  };

  Map<String, Object?> toWire() => {
    'mutation_id': id,
    'base_revision': base,
    'deleted': snapshot == null,
    'fields': fields,
    'tick_guard': ?tickGuard,
    'initial_updated_at': ?initialUpdatedAt,
    if (initialBaseline != null) ...{
      'initial_baseline': initialBaseline,
      'initial_data': snapshot,
    },
    if (ticks.isNotEmpty) 'ticks': [for (final tick in ticks) tick.toJson()],
  };

  Map<String, Object?> _saved() => {...toWire(), 'snapshot': snapshot};

  String encode() => jsonEncode(_saved());

  static TaskMutation decode(String packed) =>
      TaskMutation._fromSaved(jsonDecode(packed) as Map<String, dynamic>);

  factory TaskMutation._fromSaved(Map<String, dynamic> row) => TaskMutation(
    row['mutation_id'] as String,
    row['base_revision'] as int,
    (row['snapshot'] as Map<String, dynamic>?)?.cast<String, Object?>(),
    (row['fields'] as Map<String, dynamic>).cast<String, Object?>(),
    tickGuard: (row['tick_guard'] as Map<String, dynamic>?)
        ?.cast<String, Object?>(),
    initialUpdatedAt: row['initial_updated_at'] as int?,
    initialBaseline: (row['initial_baseline'] as Map<String, dynamic>?)
        ?.cast<String, Object?>(),
    ticks: [
      for (final tick in row['ticks'] as List? ?? const [])
        SyncRow.fromJson((tick as Map).cast<String, Object?>()),
    ],
  );
}

/// A receipt stays the same on retry. The row can already be newer by then.
class TaskReceipt {
  final String id;
  final int revision;
  final bool applied;
  final SyncRow row;

  const TaskReceipt(this.id, this.revision, this.applied, this.row);

  factory TaskReceipt.fromJson(Map<String, dynamic> json) => TaskReceipt(
    json['mutation_id'] as String,
    (json['accepted_revision'] as num).toInt(),
    json['applied'] as bool,
    SyncRow.fromJson(json['row'] as Map<String, dynamic>),
  );

  Map<String, Object?> _saved() => {
    'mutation_id': id,
    'accepted_revision': revision,
    'applied': applied,
    'row': {...row.toJson(), 'seq': row.seq},
  };
}

/// A receipt matched to the immutable local command that was sent.
typedef SettledTask = ({TaskMutation mutation, TaskReceipt receipt});

String _saveReceipt(SettledTask done) => jsonEncode({
  'mutation': done.mutation._saved(),
  'receipt': done.receipt._saved(),
});

SettledTask _readReceipt(String text) {
  final saved = jsonDecode(text) as Map<String, dynamic>;
  return (
    mutation: TaskMutation._fromSaved(
      saved['mutation'] as Map<String, dynamic>,
    ),
    receipt: TaskReceipt.fromJson(saved['receipt'] as Map<String, dynamic>),
  );
}

class _TaskRevision {
  final int revision;
  final Map<String, Object?>? snapshot;
  final TaskMutation? pending;
  final SettledTask? acknowledged;

  _TaskRevision(Map<String, Object?> row)
    : revision = row['revision'] as int,
      snapshot = switch (row['snapshot']) {
        final String text =>
          (jsonDecode(text) as Map<String, dynamic>).cast<String, Object?>(),
        _ => null,
      },
      pending = switch (row['pending']) {
        final String text => TaskMutation.decode(text),
        _ => null,
      },
      acknowledged = switch (row['receipt']) {
        final String text => _readReceipt(text),
        _ => null,
      };

  static const table = 'task_revisions';

  static Future<_TaskRevision?> read(DatabaseExecutor db, String uuid) async {
    final rows = await db.query(table, where: 'uuid = ?', whereArgs: [uuid]);
    return rows.isEmpty ? null : _TaskRevision(rows.single);
  }

  static Future<bool> deletedInWindow(
    DatabaseExecutor db,
    String uuid,
  ) async => (await db.query(
    table,
    columns: ['uuid'],
    where:
        'uuid = ? AND revision > (SELECT cursor FROM sync_state) AND snapshot IS NULL',
    whereArgs: [uuid],
  )).isNotEmpty;

  static Future<void> keep(
    Transaction db,
    SyncRow row,
    Map<String, Object?>? snapshot,
  ) async {
    await db.insert(table, {
      'uuid': row.uuid,
      'revision': row.seq,
      'snapshot': snapshot == null ? null : jsonEncode(snapshot),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

/// A date and the flag that interprets it travel together. Otherwise a
/// concurrent date edit could leave date text sitting in a timed task.
Map<String, Object?> _taskPatch(
  Map<String, Object?>? base,
  Map<String, Object?>? next,
) {
  if (next == null) return {};
  final fields = {
    for (final MapEntry(:key, :value) in next.entries)
      if (base == null || !base.containsKey(key) || base[key] != value)
        key: value,
  };
  if (fields.containsKey('has_time') || fields.containsKey('due_at')) {
    fields['has_time'] = next['has_time'];
    fields['due_at'] = next['due_at'];
  }
  return fields;
}

bool _sameTask(Map<String, Object?> local, Map<String, Object?>? server) {
  if (server == null) return false;
  return server.entries.every(
        (part) => !local.containsKey(part.key) || local[part.key] == part.value,
      ) &&
      local['parent_uuid'] == server['parent_uuid'] &&
      (server['list_uuid'] == null ||
          local['list_uuid'] == server['list_uuid']);
}

typedef _TaskPull = ({
  SyncRow row,
  SyncRow? write,
  Map<String, Object?> local,
  Map<String, Object?>? sent,
  String? discardedUndo,
});

Future<_TaskPull?> _taskPull(
  Transaction db,
  SyncRow row,
  SettledTask? done,
) async {
  final known = await _TaskRevision.read(db, row.uuid);
  final revision = known?.revision ?? 0;
  if (done == null &&
      (revision > row.seq || (revision == row.seq && !row.deleted))) {
    return null;
  }
  final current = await SyncStore._taskRow(db, row.uuid);
  final buried = (await db.query(
    'tombstones',
    where: 'table_name = ? AND uuid = ?',
    whereArgs: ['tasks', row.uuid],
  )).isNotEmpty;
  if (done == null && (current?['dirty'] == 1 || buried)) {
    // A write arrived after outgoing() looked. The next round still has
    // that write and the older baseline from which it was made.
    return null;
  }

  final sent = done?.mutation.snapshot;
  final currentData = current == null
      ? null
      : SyncStore._wireRow('tasks', current).data;
  final local = done == null || row.deleted
      ? const <String, Object?>{}
      : _taskPatch(sent, currentData);
  final discardedUndo = await _discardedTickUndo(
    db,
    row,
    done,
    currentData,
    local,
  );
  if (buried && !row.deleted ||
      row.deleted &&
          currentData != null &&
          done != null &&
          sent == null &&
          done.receipt.applied &&
          done.receipt.revision == row.seq) {
    // A local delete or undo during the upload must keep its local shape.
    return (
      row: row,
      write: null,
      local: const <String, Object?>{},
      sent: sent,
      discardedUndo: discardedUndo,
    );
  }
  final write = local.isEmpty
      ? row
      : SyncRow(
          table: row.table,
          uuid: row.uuid,
          data: {...?row.data, ...local},
          updatedAt: row.updatedAt,
          seq: row.seq,
        );
  return (
    row: row,
    write: write,
    local: local,
    sent: sent,
    discardedUndo: discardedUndo,
  );
}

/// An Undo queued during upload belongs to that tick. If the canonical
/// occurrence is different, leave later edits on top of the server row.
Future<String?> _discardedTickUndo(
  Transaction db,
  SyncRow row,
  SettledTask? done,
  Map<String, Object?>? current,
  Map<String, Object?> local,
) async {
  if (done == null) return null;
  final sent = done.mutation.snapshot;
  final tick = sent?['tick_mark'];
  if (sent == null ||
      tick is! String ||
      !done.mutation.ticks.any(
        (effect) => !effect.deleted && effect.uuid == tick,
      ) ||
      (!row.deleted &&
          TaskMutation.tickPreconditions.every(
            (key) => sent[key] == row.data?[key],
          ))) {
    return null;
  }

  final queued = (await db.query(
    AppDatabase.taskTickOutbox,
    columns: ['undo_fields'],
    where: 'log_uuid = ? AND task_uuid = ?',
    whereArgs: [tick, row.uuid],
  )).firstOrNull;
  final packed = queued?['undo_fields'];
  if (packed is! String) return null;
  final fields = jsonDecode(packed) as Map<String, dynamic>;
  if (!row.deleted &&
      current != null &&
      current['tick_mark'] == fields['tick_mark']) {
    // Undo preserves the schedule's kind. A v21 outbox may still have the
    // old epoch, and a civil day and its time flag share one wire patch.
    final undo = SyncColumns.data('tasks', {
      'has_time': sent['has_time'],
      ...fields,
    });
    if (undo.containsKey('due_at') &&
        current['due_at'] == undo['due_at'] &&
        current['has_time'] == undo['has_time']) {
      local.remove('due_at');
      local.remove('has_time');
    }
    for (final entry in undo.entries) {
      if (entry.key == 'due_at' || entry.key == 'has_time') continue;
      if (current[entry.key] == entry.value) local.remove(entry.key);
    }
  }
  return tick;
}

Future<void> _keepTaskRevision(Transaction db, _TaskPull task) async {
  final canonical = task.row;
  final local = await SyncStore._taskRow(db, canonical.uuid);
  final snapshot = canonical.deleted
      ? null
      : local == null
      ? canonical.data
      : SyncStore._wireRow('tasks', local).data!;
  // The saved row includes the edits made while its command was in flight.
  // Keep the canonical values for those fields in the next patch's base.
  for (final key in task.local.keys) {
    snapshot?[key] = canonical.data?.containsKey(key) == true
        ? canonical.data![key]
        : task.sent?[key];
  }
  if (task.local.containsKey('tick_mark') && task.sent != null) {
    // The queued transition still saw the sent occurrence. Rebasing its
    // guard onto this pull would let a stale tick overwrite a reschedule.
    for (final key in TaskMutation.tickPreconditions) {
      snapshot?[key] = task.sent![key];
    }
  }
  await _TaskRevision.keep(db, canonical, snapshot);
}
