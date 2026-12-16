import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/talk.dart';
import 'package:caldo/mcp/terminal.dart';
import 'package:caldo/mcp/worker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

class _Remote implements SupabaseRemote {
  @override
  final SupabaseClient client;

  _Remote(this.client);

  @override
  Future<SupabaseClient> signedIn() async => client;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Worker did not reach expected state.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('a Codex chat records the stated outcome of each turn', () async {
    final dir = Directory.systemTemp.createTempSync('caldo_worker_status');
    addTearDown(() => dir.deleteSync(recursive: true));
    const ask = ChatAsk(
      id: '00000000-0000-4000-8000-000000000001',
      agent: 'codex',
      title: 'Status',
      permission: 'full',
    );
    final states = <String>[];
    final items = <Map<String, dynamic>>[];
    final client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final table = request.url.pathSegments.last;
        if (table == 'chats' && request.method == 'PATCH') {
          final row = jsonDecode(request.body) as Map;
          if (row['state'] case final String state) states.add(state);
        }
        if (table == 'chat_items' && request.method == 'POST') {
          items.addAll(
            (jsonDecode(request.body) as List).cast<Map<String, dynamic>>(),
          );
        }
        if (request.method == 'GET') {
          return http.Response('[]', 200, request: request);
        }
        return http.Response('', 204, request: request);
      }),
    );
    addTearDown(client.dispose);
    final worker = Worker(
      remote: _Remote(client),
      tmux: Tmux(dir: dir.path),
      book: AgentBook(home: dir.path, config: dir.path),
      state: WorkerState(File('${dir.path}/state')),
      home: dir.path,
    );
    const spec = AgentSpec(id: 'codex', label: 'Codex', command: []);
    final chat = await worker.attachTalkForTest(
      ask,
      spec,
      (sink) => CodexTalk(ask, sink, dir: dir.path)
        ..env = [
          'sh',
          '-c',
          r'''
reply() {
  id=${1#*\"id\":}
  printf '{"id":%s,"result":%s}\n' "${id%%,*}" "$2"
}
IFS= read -r initialize
reply "$initialize" '{}'
IFS= read -r initialized
IFS= read -r thread
case "$thread" in *'[caldo:needs-input]'*'[caldo:finished]'*) ;; *) exit 1 ;; esac
reply "$thread" '{"thread":{"id":"saved-thread"}}'
for turn in first second third; do
  IFS= read -r start
  reply "$start" '{}'
  printf '{"method":"turn/started","params":{"turn":{"id":"%s"}}}\n' "$turn"
  case "$turn" in
    first) text='[caldo:needs-input]\nPlease send me the file.' ;;
    second) text='[caldo:finished]\nDone. Want me to add an example?' ;;
    third) text='Which file should I use?' ;;
  esac
  printf '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"%s","text":"%s"}}}\n' "$turn" "$text"
  printf '{"method":"turn/completed","params":{"turn":{"id":"%s","status":"completed"}}}\n' "$turn"
done
IFS= read -r unused
''',
        ],
    );
    addTearDown(chat.close);
    for (final (index, expected) in [
      'your_turn',
      'finished',
      'your_turn',
    ].indexed) {
      await chat.send({'kind': 'line', 'data': 'Message ${index + 1}'});
      await _until(() => states.length >= (index + 1) * 2);
      expect(states.skip(index * 2).take(2), ['running', expected]);
    }
    await _until(
      () => items.where((item) => item['kind'] == 'text').length == 3,
    );
    expect(
      [
        for (final item in items)
          if (item['kind'] == 'text') (item['body'] as Map)['text'],
      ],
      [
        'Please send me the file.',
        'Done. Want me to add an example?',
        'Which file should I use?',
      ],
    );
  });

  for (final retune in [false, true]) {
    test(
      retune
          ? 'a settings change waits for a Codex steer so the next clear works'
          : 'a pending clear waits for a Codex steer and its shared turn',
      () async {
        final dir = Directory.systemTemp.createTempSync('caldo_worker_clear');
        addTearDown(() => dir.deleteSync(recursive: true));
        const ask = ChatAsk(
          id: '00000000-0000-4000-8000-000000000001',
          agent: 'codex',
          title: 'Reviewer',
          permission: 'full',
        );
        final row = <String, Object?>{
          'id': ask.id,
          'agent': ask.agent,
          'title': ask.title,
          'permission': ask.permission,
        };
        final items = <Map<String, dynamic>>[];
        final client = SupabaseClient(
          'http://localhost:54321',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chats' && request.method == 'GET') {
              return http.Response(
                jsonEncode([row]),
                200,
                request: request,
                headers: {'content-type': 'application/json'},
              );
            }
            if (table == 'chats' && request.method == 'PATCH') {
              row.addAll(jsonDecode(request.body) as Map<String, dynamic>);
            }
            if (table == 'chat_items' && request.method == 'POST') {
              items.addAll(
                (jsonDecode(request.body) as List).cast<Map<String, dynamic>>(),
              );
            }
            if (request.method == 'GET') {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 204, request: request);
          }),
        );
        addTearDown(client.dispose);
        final log = <String>[];
        final worker = Worker(
          remote: _Remote(client),
          tmux: Tmux(dir: dir.path),
          book: AgentBook(home: dir.path, config: dir.path),
          state: WorkerState(File('${dir.path}/state')),
          home: dir.path,
          log: log.add,
        );
        final chat = await worker.attachTalkForTest(
          ask,
          const AgentSpec(id: 'codex', label: 'Codex', command: []),
          (sink) => CodexTalk(ask, sink, dir: dir.path)
            ..env = [
              'sh',
              '-c',
              r'''
reply() {
  id=${1#*\"id\":}
  printf '{"id":%s,"result":%s}\n' "${id%%,*}" "$2"
}
IFS= read -r initialize
reply "$initialize" '{}'
IFS= read -r initialized
IFS= read -r thread
reply "$thread" '{"thread":{"id":"saved-thread"}}'
IFS= read -r start
case "$start" in *'"method":"turn/start"'*) ;; *) exit 1 ;; esac
reply "$start" '{"turn":{"id":"t"}}'
printf '%s\n' '{"method":"turn/started","params":{"turn":{"id":"t"}}}'
IFS= read -r steer
case "$steer" in *'"method":"turn/steer"'*) ;; *) exit 1 ;; esac
touch steering
while [ ! -f finish ]; do sleep 0.02; done
printf '%s\n' '{"method":"turn/completed","params":{"turn":{"id":"t","status":"completed"}}}'
while [ ! -f settle ]; do sleep 0.02; done
reply "$steer" '{"turnId":"t"}'
IFS= read -r unused
''',
            ],
        );
        addTearDown(chat.close);
        await _until(() => row['session'] == 'saved-thread');
        await chat.send({'kind': 'line', 'data': 'Review the open PRs'});
        await chat.send({
          'kind': 'line',
          'data': 'Another pull request opened',
          'sender': {'name': 'GitHub', 'event': 'pulls'},
        });
        await _until(() => File('${dir.path}/steering').existsSync());
        if (retune) {
          row['permission'] = 'ask';
          await chat.send({'kind': 'settings'});
        } else {
          await chat.send({'kind': 'clear'});
        }
        File('${dir.path}/finish').createSync();
        await _until(() => row['state'] == 'finished');
        bool putBy() =>
            log.any((line) => line.contains('put by for new settings'));
        expect(putBy(), isFalse);
        expect(row['session'], 'saved-thread');

        File('${dir.path}/settle').createSync();
        if (retune) {
          await _until(putBy);
          expect(row['session'], 'saved-thread');
          await chat.send({'kind': 'clear'});
        }
        await _until(() => row['session'] == null);
        await _until(
          () => items.any(
            (item) =>
                item['kind'] == 'note' &&
                (item['body'] as Map)['text'] ==
                    'Context cleared: the next message starts afresh.',
          ),
        );
      },
    );
  }
}
