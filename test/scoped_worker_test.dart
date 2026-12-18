import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/scoped_worker.dart';
import 'package:caldo/services/caldo_server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _server = 'https://worker.example.invalid';
const _account = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _worker = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _chat = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
final _token = 'c' * 64;
const _reply = {
  'chat_id': _chat,
  'id': 'msg_reply:0',
  'seq': 19,
  'kind': 'text',
  'body': {'text': 'A final reply.'},
};

WorkerCredential credential() => WorkerCredential(
  worker: _worker,
  account: _account,
  server: _server,
  token: _token,
);

void main() {
  test(
    'the anonymous transport uses the exact transcript identity on retry',
    () async {
      final writes = <Map<String, dynamic>>[];
      final access = ScopedWorker(
        credential(),
        client: MockClient((request) async {
          final key = CaldoServer.keyFor(_server);
          expect(request.headers['apikey'], key);
          expect(request.headers['authorization'], 'Bearer $key');
          expect(request.url.host, 'worker.example.invalid');
          expect(request.url.query, isEmpty);
          expect(request.followRedirects, isFalse);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['p_token'], _token);
          final Object reply;
          switch (request.url.pathSegments.last) {
            case 'scoped_worker_heartbeat':
              reply = _worker;
            case 'scoped_worker_chat':
              expect(body['p_chat'], _chat);
              reply = [
                {'id': _chat, 'mode': 'chat', 'state': 'running'},
              ];
            case 'scoped_worker_save_reply':
              writes.add(body);
              if (writes.length == 1) {
                return http.Response('temporary failure', 503);
              }
              reply = 19;
            default:
              fail('Unexpected path: ${request.url.path}');
          }
          return http.Response(jsonEncode(reply), 200);
        }),
      );
      addTearDown(access.close);
      await access.heartbeat();
      expect(await access.status(_chat), (
        id: _chat,
        mode: 'chat',
        state: 'running',
      ));
      await expectLater(
        access.saveReply(_reply),
        throwsA(
          isA<ScopedWorkerFailure>().having(
            (error) => error.permanent,
            'permanent',
            false,
          ),
        ),
      );
      expect(await access.saveReply(_reply), 19);
      expect(writes, [
        for (var i = 0; i < 2; i++)
          {
            'p_token': _token,
            'p_chat': _chat,
            'p_item': 'msg_reply:0',
            'p_seq': 19,
            'p_text': 'A final reply.',
          },
      ]);
    },
  );

  test(
    'revocation and server errors never print a credential or cause a retry',
    () async {
      var calls = 0;
      final access = ScopedWorker(
        credential(),
        client: MockClient((request) async {
          calls++;
          return http.Response(
            jsonEncode({
              'code': '28000',
              'message': _token,
              'detail': request.body,
            }),
            401,
          );
        }),
      );
      addTearDown(access.close);
      await expectLater(
        access.heartbeat(),
        throwsA(
          isA<ScopedWorkerFailure>()
              .having((error) => error.permanent, 'permanent', true)
              .having(
                (error) => error.toString(),
                'message',
                isNot(contains(_token)),
              ),
        ),
      );
      expect(access.revoked, isTrue);
      await expectLater(
        access.saveReply(_reply),
        throwsA(isA<ScopedWorkerFailure>()),
      );
      expect(calls, 1);
    },
  );

  test('binding rejects a different signed-in account and insecure host', () {
    final value = credential();
    value.check(server: _server, account: _account, worker: _worker);
    expect(
      () => value.check(server: _server, account: _worker, worker: _worker),
      throwsA(isA<ScopedWorkerFailure>()),
    );
    expect(
      () => WorkerCredential(
        server: 'http://worker.example.invalid',
        account: _account,
        worker: _worker,
        token: _token,
      ),
      throwsA(isA<ScopedWorkerFailure>()),
    );
  });

  test(
    'private enrollment survives reload and a revoked marker does not opt out',
    () {
      final dir = Directory.systemTemp.createTempSync(
        'caldo_worker_credential',
      );
      final store = WorkerCredentialFile(dir.path);
      final file = File('${store.directory.path}/credential.json');
      addTearDown(() {
        if (file.existsSync()) file.deleteSync();
        if (store.directory.existsSync()) store.directory.deleteSync();
        dir.deleteSync();
      });
      expect(store.read(), isNull);
      store.write(credential());
      expect(file.statSync().mode & 0x1ff, 0x180);
      expect(store.directory.statSync().mode & 0x1ff, 0x1c0);
      final saved = store.read()!;
      saved.check(server: _server, account: _account, worker: _worker);
      expect(saved.toString(), isNot(contains(_token)));

      store.write(saved.revoked());
      expect(file.readAsStringSync(), isNot(contains(_token)));
      final access = ScopedWorker(store.read()!);
      addTearDown(access.close);
      expect(access.revoked, isTrue);
    },
  );

  test(
    'attachments, commands and over-limit text stay on the existing path',
    () {
      expect(ScopedWorker.supports(_reply), isTrue);
      expect(ScopedWorker.supports({..._reply, 'kind': 'user'}), isFalse);
      expect(ScopedWorker.supports({..._reply, 'id': 'u-other'}), isFalse);
      expect(
        ScopedWorker.supports({
          ..._reply,
          'body': {'text': 'caption', 'files': <Object>[]},
        }),
        isFalse,
      );
      expect(
        ScopedWorker.supports({
          ..._reply,
          'body': {'text': 'é' * 131073},
        }),
        isFalse,
      );
    },
  );
}
