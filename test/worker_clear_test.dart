import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/scoped_worker.dart';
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
  Future<void> checkTurns({
    required bool enrolled,
    bool longTranscript = false,
  }) async {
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
    final replies = <Map<String, dynamic>>[];
    final attempts = <Map<String, dynamic>>[];
    final sequences = <Object?, int>{};
    final history = <Map<String, Object>>[
      for (var seq = 0; seq < 1000; seq++)
        {'id': 'earlier-${seq.toString().padLeft(4, '0')}', 'seq': seq},
      {'id': 'first', 'seq': 999},
      {'id': 'latest', 'seq': 1500},
    ];
    var nextSequence = 20;
    final state = WorkerState(File('${dir.path}/state'));
    final scoped = enrolled
        ? ScopedWorker(
            WorkerCredential(
              server: 'https://worker.example.invalid',
              account: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              worker: state.id,
              token: 'c' * 64,
            ),
            client: MockClient((request) async {
              expect(request.url.pathSegments.last, 'scoped_worker_save_reply');
              final data = (jsonDecode(request.body) as Map)
                  .cast<String, dynamic>();
              expect(data['p_chat'], ask.id);
              expect(data, isNot(contains('p_seq')));
              attempts.add(data);
              final seq = sequences.putIfAbsent(
                data['p_item'],
                () => nextSequence++,
              );
              if (!replies.any((reply) => reply['p_item'] == data['p_item'])) {
                replies.add(data);
              }
              if (attempts.length == 1) return http.Response('', 503);
              return http.Response(jsonEncode(seq), 200);
            }),
          )
        : null;
    if (scoped != null) addTearDown(scoped.close);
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
          final rows = (jsonDecode(request.body) as List)
              .cast<Map<String, dynamic>>();
          if (enrolled) {
            for (final row in rows) {
              row['seq'] = sequences.putIfAbsent(
                row['id'],
                () => nextSequence++,
              );
            }
            items.addAll(rows);
            return http.Response(jsonEncode(rows), 200, request: request);
          }
          items.addAll(rows);
        }
        if (longTranscript &&
            table == 'chat_items' &&
            request.method == 'GET') {
          final after = request.url.queryParameters['id']?.substring(3) ?? '';
          final page = history
              .where((item) => (item['id'] as String).compareTo(after) > 0)
              .take(1000)
              .toList();
          return http.Response(jsonEncode(page), 200, request: request);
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
      state: state,
      scoped: scoped,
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
      () => enrolled
          ? replies.length == 3
          : items.where((item) => item['kind'] == 'text').length == 3,
    );
    if (enrolled) {
      expect(attempts.take(2).map((reply) => reply['p_item']), [
        'first',
        'first',
      ]);
      expect(attempts[0], attempts[1]);
      expect(sequences['first'], 21);
      expect(sequences['second']!, greaterThan(sequences['first']!));
      expect(sequences['third']!, greaterThan(sequences['second']!));
      expect(items.where((item) => item['kind'] == 'text'), isEmpty);
      expect(items.where((item) => item['kind'] == 'user'), hasLength(3));
    }
    if (longTranscript) {
      expect(
        items.where((item) => item['id'] == 'first').map((item) => item['seq']),
        [999],
      );
      final newItems = items.where((item) => item['id'] != 'first');
      expect(newItems, hasLength(5));
      expect(newItems.map((item) => item['seq']), [
        1501,
        1502,
        1503,
        1504,
        1505,
      ]);
    }
    expect(
      enrolled
          ? replies.map((reply) => reply['p_text']).toList()
          : [
              for (final item in items)
                if (item['kind'] == 'text') (item['body'] as Map)['text'],
            ],
      [
        'Please send me the file.',
        'Done. Want me to add an example?',
        'Which file should I use?',
      ],
    );
  }

  test(
    'a Codex chat records the stated outcome of each turn',
    () => checkTurns(enrolled: false),
  );
  test(
    'an enrolled worker retries replies without using the account writer',
    () => checkTurns(enrolled: true),
  );
  test(
    'a resumed long transcript keeps old positions and appends new items',
    () => checkTurns(enrolled: false, longTranscript: true),
  );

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
