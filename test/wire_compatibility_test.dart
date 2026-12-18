import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/book.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

// The v2.31.1 (ca15a69) chat and sync wire shapes in use before subchats
// and roles. Keep the prior payloads when extending today's contract.
const _chat = {
  'id': 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  'worker_id': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'agent': 'codex',
  'title': 'Compatibility fixture',
  'prompt': 'Say when ready.',
  'state': 'finished',
  'mode': 'chat',
  'updated_at': '2026-11-25T10:00:00Z',
};

const _item = {
  'id': 'message:0',
  'seq': 3,
  'kind': 'text',
  'body': {'text': 'Ready.'},
};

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
  test('the app and worker open a chat from the prior wire contract', () {
    final chat = Chat.fromJson(_chat);
    final ask = ChatAsk.fromJson(_chat);
    expect(chat.state, ChatState.finished);
    expect(chat.inChat, isTrue);
    expect(chat.workerId, _chat['worker_id']);
    expect(chat.roles, isEmpty);
    expect(chat.notes, isEmpty);
    expect(ask.id, chat.id);
    expect(ask.prompt, chat.prompt);
    expect(ask.mode, 'chat');
    expect(ask.parentId, isNull);
  });

  test('history can mix worker broadcasts and newly stamped rows', () {
    final older = ChatItem.fromJson(_item);
    final stamped = ChatItem.fromJson({..._item, 'at': '2026-11-25T10:00:00Z'});
    expect(older.at, isNull);
    expect(stamped.at?.toUtc(), DateTime.utc(2026, 11, 25, 10));
    expect(
      (stamped.id, stamped.seq, stamped.kind, stamped.text),
      (older.id, older.seq, older.kind, older.text),
    );
    expect(older.text, 'Ready.');
  });

  test('a prior sync row reads the same in SQLite and the MCP book', () async {
    initTestDatabase();
    final db = AppDatabase.instance;
    addTearDown(db.close);
    final appRow = SyncRow.fromJson(_task);
    final workerRow = ServerRow.fromJson(_task);
    final book = Book()..take([workerRow]);
    expect(appRow.toJson(), workerRow.toJson());
    final server = FakeServer();
    await server.push([appRow]);
    final sync = Sync(SyncStore(db), server: server);
    expect(await sync.run(), isTrue);
    final local = (await db.taskByUuid(appRow.uuid))!;
    final remote = book.tasks.single.task;
    expect(local.title, remote.title);
    expect(local.dueDay, DateTime(2026, 11, 26));
    expect(remote.dueDay, local.dueDay);
    expect(local.hasTime, isFalse);
    expect(remote.hasTime, isFalse);
  });
}
