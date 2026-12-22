import 'dart:async';
import 'dart:convert';

import 'package:caldo/mcp/codex_rpc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'handshake routes interleaved JSONL messages and split replies',
    () async {
      final writes = <Map<String, Object?>>[];
      final events = <(String, Object?, Map)>[];
      final output = StreamController<List<int>>();
      final rpc = CodexRpc(
        (line) => writes.add(jsonDecode(line) as Map<String, Object?>),
        onMessage: (method, id, params) => events.add((method, id, params)),
      );
      final lines = rpc.listen(output.stream);
      addTearDown(lines.cancel);

      final initialized = rpc.initialize(extra: {'capabilities': null});
      expect(writes.single, {
        'id': 1,
        'method': 'initialize',
        'params': {
          'clientInfo': {'name': 'caldo', 'title': 'Caldo', 'version': '1'},
          'capabilities': null,
        },
      });
      output.add(utf8.encode('not JSON\n[]\n\n{"method":"notice"}\n'));
      output.add(utf8.encode('{"id":1,"method":"server/request"}\n{"id":'));
      output.add(utf8.encode('1,"result":{}}\n'));
      await initialized;

      expect(writes.last, {'method': 'initialized'});
      expect(events.map((event) => (event.$1, event.$2)), [
        ('notice', null),
        ('server/request', 1),
      ]);
      await output.close();
    },
  );

  test('quota probe pipelines initialization without its reply', () async {
    final writes = <Map<String, Object?>>[];
    final rpc = CodexRpc(
      (line) => writes.add(jsonDecode(line) as Map<String, Object?>),
    );
    await rpc.initialize(waitForReply: false);
    final reply = rpc.request('account/rateLimits/read');
    expect(writes.map((row) => row['method']), [
      'initialize',
      'initialized',
      'account/rateLimits/read',
    ]);
    expect(writes.first['params'], {
      'clientInfo': {'name': 'caldo', 'title': 'Caldo', 'version': '1'},
    });
    expect(writes.last, {'id': 2, 'method': 'account/rateLimits/read'});
    rpc.take({
      'id': 2,
      'result': {'rateLimits': {}},
    });
    expect(await reply, {'rateLimits': {}});
  });

  test('late reply cannot settle a later request', () async {
    final writes = <Map<String, Object?>>[];
    final rpc = CodexRpc(
      (line) => writes.add(jsonDecode(line) as Map<String, Object?>),
      firstId: 0,
    );
    expect(rpc.takeId(), 0);
    rpc.advanceTo(100);
    final old = rpc.request('old', timeout: Duration.zero);
    await expectLater(
      old,
      throwsA(
        isA<TimeoutException>().having(
          (error) => error.message,
          'message',
          'Codex did not answer old',
        ),
      ),
    );
    final next = rpc.request('next');
    expect(writes.map((row) => row['id']), [100, 101]);
    rpc.take({'id': 100, 'result': 'stale'});
    rpc.take({'id': 101, 'result': 'fresh'});
    expect(await next, 'fresh');
  });

  test('reports request errors and fails remaining calls at EOF', () async {
    final output = StreamController<List<int>>();
    final rpc = CodexRpc((_) {});
    final lines = rpc.listen(output.stream);
    addTearDown(lines.cancel);
    final rejected = expectLater(
      rpc.request('rejected'),
      throwsA(
        isA<CodexRpcError>().having((error) => error.message, 'message', 'no'),
      ),
    );
    final waiting = expectLater(
      rpc.request('waiting'),
      throwsA(isA<CodexRpcClosed>()),
    );
    output.add(utf8.encode('{"id":1,"error":{"message":"no"}}\n'));
    await output.close();
    await rejected;
    await waiting;
    await expectLater(
      rpc.request('after exit'),
      throwsA(isA<CodexRpcClosed>()),
    );
  });
}
