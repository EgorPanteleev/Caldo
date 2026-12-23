import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/mcp/book.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const row = <String, Object?>{
    'tbl': 'tasks',
    'uuid': 'a0e9c2c1-5a97-4cb7-bb5f-484d5a25bb7b',
    'data': {'title': 'Shared task', 'due_at': '2026-12-23'},
    'updated_at': 1798020000000,
  };

  test('SQLite and MCP agree on write defaults and pull sequence', () {
    final outgoing = {...row, 'deleted': false};
    final pulled = {...row, 'seq': 19};
    for (final decoded in [
      SyncRow.fromJson(row),
      ServerRow.fromJson(row),
      SyncRow.fromJson(pulled),
      ServerRow.fromJson(pulled),
    ]) {
      expect(decoded.toJson(), outgoing);
      expect(decoded.data, row['data']);
    }
    expect(SyncRow.fromJson(row).seq, 0);
    expect(ServerRow.fromJson(row).seq, 0);
    expect(SyncRow.fromJson(pulled).seq, 19);
    expect(ServerRow.fromJson(pulled).seq, 19);
  });

  test('both writers omit the payload for a tombstone', () {
    final tombstone = {...row, 'deleted': true, 'data': null};
    final outgoing = {...tombstone}..remove('data');
    expect(SyncRow.fromJson(tombstone).toJson(), outgoing);
    expect(ServerRow.fromJson(tombstone).toJson(), outgoing);
  });

  test('the device retains malformed data for its rejection journal', () {
    final malformed = {
      ...row,
      'data': ['new envelope'],
      'deleted': false,
    };
    final local = SyncRow.fromJson(malformed);
    expect(local.data, isNull);
    expect(local.toJson(), malformed);
    expect(() => ServerRow.fromJson(malformed), throwsA(isA<TypeError>()));
  });

  test('the device keeps completion bundles outside the row envelope', () {
    const local = SyncRow(
      table: 'tasks',
      uuid: 'task',
      data: {'title': 'With a tick'},
      updatedAt: 123,
      ticks: [SyncRow(table: 'completions', uuid: 'tick', updatedAt: 123)],
    );
    expect(local.ticks.single.uuid, 'tick');
    final sent = local.toJson();
    expect(sent.keys, ['tbl', 'uuid', 'data', 'updated_at', 'deleted']);
    expect(SyncRow.fromJson(sent).ticks, isEmpty);
    expect(ServerRow.fromJson(sent).toJson(), sent);
  });
}
