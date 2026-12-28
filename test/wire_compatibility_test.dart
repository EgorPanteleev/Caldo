import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

const _task = {
  'tbl': 'tasks',
  'uuid': 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'data': {
    'list_uuid': '00000000-0000-4000-8000-000000000001',
    'title': 'Review the compatibility fixture',
    'created_at': 1795600800000,
    'due_at': '2026-11-26',
    'has_time': 0,
  },
  'updated_at': 1795600800000,
  'deleted': false,
  'seq': 6,
};

void main() {
  test('a v2.31.1 task keeps its civil date in SQLite', () async {
    await initTestDatabase();
    final db = AppDatabase.instance;
    final appRow = SyncRow.fromJson(_task);
    final server = FakeServer();
    await server.push([appRow]);
    final sync = Sync(SyncStore(db), server: server);
    expect(await sync.run(), isTrue);
    final local = (await db.taskByUuid(appRow.uuid))!;
    expect(local.title, 'Review the compatibility fixture');
    expect(local.dueDay, DateTime(2026, 11, 26));
    expect(local.hasTime, isFalse);
  });
}
