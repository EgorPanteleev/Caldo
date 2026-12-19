import 'dart:typed_data';

import 'package:caldo/db/sync_store.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:caldo/services/sync.dart';

/// The server as `supabase/migrations/…_sync.sql` makes it, in memory: the
/// later edit of a row wins and is laid over it, and the edit that lost has
/// the winner handed back on the next pull.
class FakeServer extends SyncServer {
  @override
  final String address;

  FakeServer({this.address = 'https://test.example', this.revisioned = false});

  bool revisioned;
  Future<void> Function()? afterEdits;
  Future<void> Function()? beforePull;
  final receivedEdits = <TaskMutation>[];
  final _receipts = <String, (int, bool)>{};

  @override
  String? account = 'me';

  /// Kept files, once a test gives the server somewhere to keep them.
  FakeFiles? kept;

  @override
  FileStore? get files => kept;

  final _rows =
      <String, ({Map<String, Object?>? data, int at, bool gone, int seq})>{};
  final _of = <String, ({String table, String uuid})>{};
  final _rejectedTicks = <String>{};
  var _seq = 0;

  @override
  Future<void> push(List<SyncRow> rows) async {
    for (final r in rows) {
      final key = '$account/${r.table}/${r.uuid}';
      final held = _rows[key];
      _of[key] = (table: r.table, uuid: r.uuid);
      if (held != null &&
          !r.deleted &&
          r.table == 'completions' &&
          (_rejectedTicks.contains(key) ||
              (r.uuid.length == 36 && r.uuid[14] == '8'))) {
        _rows[key] = (
          data: held.data,
          at: held.at,
          gone: held.gone,
          seq: ++_seq,
        );
      } else if (held == null || r.updatedAt >= held.at) {
        _rows[key] = (
          data: r.deleted ? null : {...?held?.data, ...?r.data},
          at: r.updatedAt,
          gone: r.deleted,
          seq: ++_seq,
        );
      } else {
        _rows[key] = (
          data: held.data,
          at: held.at,
          gone: held.gone,
          seq: ++_seq,
        );
      }
    }
  }

  Future<bool> pushTaskTransition(
    int revision,
    SyncRow task,
    SyncRow? log,
  ) async {
    final held = _rows['$account/tasks/${task.uuid}'];
    if (held == null || held.gone || held.seq != revision) return false;
    await push([task]);
    if (log != null) _settleTicks([log], true, task.updatedAt);
    return true;
  }

  @override
  Future<List<TaskReceipt>?> pushTaskEdits(
    List<SyncRow> rows,
    Map<String, TaskMutation> edits,
  ) async {
    if (!revisioned) return null;
    final result = <TaskReceipt>[];
    for (final row in rows) {
      final edit = row.table == 'tasks' ? edits[row.uuid] : null;
      if (edit == null) {
        if (row.ticks.isNotEmpty) {
          throw StateError('task completion logs require a mutation');
        }
        await push([row]);
        continue;
      }
      receivedEdits.add(edit);
      final key = '$account/tasks/${row.uuid}';
      final receipt = _receipts.putIfAbsent('$account/${edit.id}', () {
        var held = _rows[key];
        final gone = edit.snapshot == null;
        final baseline = edit.initialBaseline;
        if (edit.base == 0 && (held == null || held.gone || baseline == null)) {
          final applied = held == null;
          if (applied) {
            _of[key] = (table: 'tasks', uuid: row.uuid);
            held = (
              data: edit.snapshot,
              at: edit.initialUpdatedAt!,
              gone: gone,
              seq: ++_seq,
            );
            _rows[key] = held;
          }
          _settleTicks(edit.ticks, applied, held.at);
          return (held.seq, applied);
        }
        if (held == null) throw StateError('unknown task revision');
        final applied = !held.gone || (!gone && edit.base == held.seq);
        final legacyStamp = baseline?['updated_at'] as int?;
        var fields = legacyStamp != null && legacyStamp >= held.at
            ? {...(baseline!['data'] as Map<String, Object?>), ...edit.fields}
            : edit.fields;
        final guard = edit.tickGuard;
        final data = held.data;
        final matches =
            guard == null ||
            (!held.gone && guard.entries.every((e) => data?[e.key] == e.value));
        if (!matches) {
          fields = Map.of(fields);
          for (final field in {
            ...TaskMutation.tickPreconditions,
            'snoozed_until',
            'started_at',
            'agent_state',
            'subtasks',
          }) {
            fields.remove(field);
          }
        }
        if (applied && (gone || held.gone || fields.isNotEmpty)) {
          held = (
            data: gone ? null : {...?held.data, ...fields},
            at: held.at + 1,
            gone: gone,
            seq: ++_seq,
          );
          _rows[key] = held;
        }
        _settleTicks(edit.ticks, matches && applied, held.at);
        return (held.seq, applied);
      });
      final held = _rows[key]!;
      result.add(
        TaskReceipt(
          edit.id,
          receipt.$1,
          receipt.$2,
          SyncRow(
            table: 'tasks',
            uuid: row.uuid,
            data: held.data,
            updatedAt: held.at,
            deleted: held.gone,
            seq: held.seq,
          ),
        ),
      );
    }
    await afterEdits?.call();
    return result;
  }

  void _settleTicks(List<SyncRow> ticks, bool applied, int at) {
    for (final tick in ticks) {
      final key = '$account/completions/${tick.uuid}';
      final held = _rows[key];
      _of[key] = (table: 'completions', uuid: tick.uuid);
      if (applied &&
          (tick.deleted || held == null || _rejectedTicks.contains(key))) {
        _rejectedTicks.remove(key);
        _rows[key] = (
          data: tick.deleted ? null : tick.data,
          at: at,
          gone: tick.deleted,
          seq: ++_seq,
        );
      } else if (held != null) {
        _rows[key] = (
          data: held.data,
          at: held.at,
          gone: held.gone,
          seq: ++_seq,
        );
      } else if (!tick.deleted) {
        _rejectedTicks.add(key);
        _rows[key] = (data: null, at: at, gone: true, seq: ++_seq);
      }
    }
  }

  @override
  Future<List<SyncRow>> pull(int since, int page) async {
    await beforePull?.call();
    final mine =
        _rows.entries
            .where((e) => e.key.startsWith('$account/') && e.value.seq > since)
            .toList()
          ..sort((a, b) => a.value.seq.compareTo(b.value.seq));
    return [
      for (final e in mine.take(page))
        SyncRow(
          table: _of[e.key]!.table,
          uuid: _of[e.key]!.uuid,
          data: e.value.data,
          updatedAt: e.value.at,
          deleted: e.value.gone,
          seq: e.value.seq,
        ),
    ];
  }

  Map<String, Object?>? dataOf(String table, String uuid) =>
      _rows['$account/$table/$uuid']?.data;
}

/// The account's files, in memory, each with when it was put there.
class FakeFiles implements FileStore {
  final kept = <String, (Uint8List, DateTime)>{};
  var now = DateTime.now();

  @override
  Future<FileProbe> probe(String key, {int? offset}) async {
    final stored = kept[key];
    return stored == null ? const FileAbsent() : FilePresent(stored.$1.length);
  }

  @override
  Future<void> put(String key, Uint8List payload, String mime) async =>
      kept[key] = (payload, now);

  @override
  Stream<List<int>> get(String key) async* {
    if (kept[key] case (final bytes, _)) {
      yield bytes;
    } else {
      throw const FileRefused('Missing copy');
    }
  }
}
