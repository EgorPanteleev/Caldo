import 'dart:convert';

import 'package:caldo/db/sync_store.dart';
import 'package:caldo/models/sync_row_wire.dart';
import 'package:caldo/services/account_attachment_deletion.dart';
import 'package:caldo/services/supabase_sync_rpc.dart';
import 'package:caldo/services/supabase_sync_server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

const _address = 'http://127.0.0.1:1';
const _task = SyncRow(
  table: 'tasks',
  uuid: 'task',
  data: {'title': 'Shared task'},
  updatedAt: 123,
);
const _edit = TaskMutation(
  'edit',
  3,
  {'title': 'Shared task'},
  {'title': 'Shared task'},
);

http.Response _json(Object? value, [int code = 200]) => http.Response(
  jsonEncode(value),
  code,
  headers: {'content-type': 'application/json'},
);

SupabaseClient _client(Future<http.Response> Function(http.Request) send) {
  final client = SupabaseClient(
    _address,
    'fixture',
    accessToken: () async => 'session',
    httpClient: MockClient((request) async {
      final response = await send(request);
      return http.Response.bytes(
        response.bodyBytes,
        response.statusCode,
        request: request,
        headers: response.headers,
      );
    }),
  );
  addTearDown(client.dispose);
  return client;
}

void main() {
  test(
    'the app and the RPC adapter frame the same push and pull RPCs',
    () async {
      final requests = <String>[];
      final client = _client((request) async {
        final path = request.url.pathSegments.last;
        requests.add(path);
        expect(request.headers['authorization'], 'Bearer session');
        if (path == 'sync_push') {
          expect(jsonDecode(request.body), {
            'rows': [_task.toJson()],
          });
          return _json(null);
        }
        expect(path, 'sync_pull');
        expect(jsonDecode(request.body), {'since': 10, 'page': 50});
        return _json([
          {..._task.toJson(), 'seq': 11},
        ]);
      });
      final app = SupabaseSyncServer(client, _address, () async {});
      final rpc = SupabaseSyncRpc(client);
      await app.push([_task]);
      await rpc.push([_task]);
      final appRow = (await app.pull(10, 50)).single;
      final rpcRow = (await rpc.pull(10, 50, SyncRowWire.fromJson)).single;
      expect(appRow.seq, 11);
      expect(rpcRow.seq, appRow.seq);
      expect(rpcRow.toJson(), appRow.toJson());
      expect(requests, ['sync_push', 'sync_push', 'sync_pull', 'sync_pull']);
    },
  );

  test('the app reads one latest sequence from the active account', () async {
    var hasRows = true;
    final client = _client((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/rest/v1/sync_rows');
      expect(request.url.queryParameters, {
        'select': 'seq',
        'user_id': 'eq.me',
        'order': 'seq.desc.nullslast',
        'limit': '1',
      });
      return _json([
        if (hasRows) {'seq': 32},
      ]);
    });
    final server = _SignedInServer(client);
    expect(await server.pullHead(), 32);
    hasRows = false;
    expect(await server.pullHead(), 0);
  });

  test('only an absent edit RPC permits the app legacy fallback', () async {
    var code = 'PGRST202';
    final client = _client((request) async {
      expect(request.url.pathSegments.last, 'sync_push_task_edits');
      return _json({'code': code, 'message': 'Unsuccessful request'}, 404);
    });
    final server = SupabaseSyncServer(client, _address, () async {});
    expect(await server.pushTaskEdits([_task], {'task': _edit}), isNull);
    code = 'other';
    await expectLater(
      server.pushTaskEdits([_task], {'task': _edit}),
      throwsA(isA<PostgrestException>()),
    );
  });

  test('guarded task edits use the completion RPC', () async {
    final client = _client((request) async {
      expect(request.url.pathSegments.last, 'sync_push_task_changes');
      final body = jsonDecode(request.body) as Map;
      final edit = ((body['rows'] as List).single as Map)['edit'] as Map;
      expect(edit['tick_guard'], {'tick_mark': 'original'});
      return _json([
        {
          'mutation_id': 'tick',
          'applied': true,
          'accepted_revision': 4,
          'row': {..._task.toJson(), 'seq': 4},
        },
      ]);
    });
    final server = SupabaseSyncServer(client, _address, () async {});
    final result = await server.pushTaskEdits(
      [_task],
      {
        'task': const TaskMutation(
          'tick',
          3,
          {'title': 'Shared task'},
          {'done': 1},
          tickGuard: {'tick_mark': 'original'},
        ),
      },
    );
    expect(result!.single.id, 'tick');
    expect(result.single.row.uuid, 'task');
  });

  test('only the explicit deletion request receives its proof', () async {
    final methods = <String>[];
    final client = _client((request) async {
      methods.add(request.method);
      final body = jsonDecode(request.body) as Map;
      if (request.method == 'DELETE') {
        expect(request.headers['x-caldo-account-deletion'], 'proof');
        expect(body['prefixes'], ['owner/key']);
        return _json([]);
      }
      expect(request.headers['x-caldo-account-deletion'], isNull);
      if (request.url.pathSegments.last == 'set_attachment_account_deletion') {
        expect(body, {'p_active': true});
        return _json('proof');
      }
      expect(body['prefix'], 'owner');
      return _json([
        {'name': 'key', 'id': 'file'},
        {'name': 'folder', 'id': null},
      ]);
    });
    final files = AccountAttachmentDeletion(client, 'owner');
    final proof = await files.setAccountDeletion(true);
    await files.removeAll(deletionToken: proof);
    expect(methods, ['POST', 'POST', 'DELETE']);
  });
}

class _SignedInServer extends SupabaseSyncServer {
  _SignedInServer(SupabaseClient client) : super(client, _address, () async {});

  @override
  String? get account => 'me';
}
