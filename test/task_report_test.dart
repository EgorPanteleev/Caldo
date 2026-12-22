import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/talk.dart';
import 'package:caldo/mcp/task_report.dart';
import 'package:caldo/mcp/terminal.dart';
import 'package:caldo/mcp/task_lookup.dart';
import 'package:caldo/mcp/worker.dart';
import 'package:caldo/mcp/worker_task_reports.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

import 'support/fake_remote.dart';
import 'support/fake_server.dart';

class _LocalRemote implements SupabaseRemote {
  _LocalRemote(
    this.client, {
    this.userId = 'owner',
    this.server = 'http://localhost:54321',
  });

  @override
  final SupabaseClient client;

  @override
  final String userId;

  @override
  final String server;

  @override
  Future<SupabaseClient> signedIn() async => client;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReportCheckpoint extends WorkerState {
  _ReportCheckpoint(super.file);

  bool unavailable = true;

  @override
  void save({bool flush = false}) {
    if (unavailable) throw FileSystemException('Cannot write checkpoint');
    super.save(flush: flush);
  }
}

void main() {
  test(
    'a report is checkpointed with its original ID before delivery',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'caldo_report_checkpoint',
      );
      final file = File('${dir.path}/state');
      addTearDown(() {
        if (file.existsSync()) file.deleteSync();
        dir.deleteSync();
      });
      final state = _ReportCheckpoint(file);
      final delivered = <String>[];
      final client = SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          expect(request.url.pathSegments.last, 'report_task_chat');
          final body = jsonDecode(request.body) as Map;
          final id = body['p_report'] as String;
          expect(WorkerState(file).taskReports.single.id, id);
          delivered.add(id);
          return http.Response(
            'true',
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      final reports = WorkerTaskReports(
        remote: _LocalRemote(client),
        state: state,
        enabled: true,
        wake: () {},
        log: (_) {},
      )..rememberTask('chat', 'task');
      reports.turnDone('chat', 'First answer', 'Agent');
      final id = state.taskReports.single.id;

      await expectLater(reports.drain(), throwsA(isA<FileSystemException>()));
      expect(delivered, isEmpty);
      expect(state.taskReports.single.id, id);

      state.unavailable = false;
      await reports.drain();
      expect(delivered, [id]);
      expect(WorkerState(file).taskReports, isEmpty);
    },
  );

  test(
    'a restarted worker sends reports only to their saved server and user',
    () async {
      final dir = Directory.systemTemp.createTempSync('caldo_report_owner');
      addTearDown(() => dir.deleteSync(recursive: true));
      final checkpoint = File('${dir.path}/state');
      final saved = WorkerState(checkpoint);
      for (final (id, server, user) in [
        ('other-server', 'http://localhost:54322', 'owner'),
        ('other-user', 'http://localhost:54321', 'other'),
        ('ours', 'http://localhost:54321', 'owner'),
      ]) {
        saved.taskReports.add(
          TaskReport(
            id: id,
            owner: jsonEncode([server, user]),
            chat: 'chat',
            task: 'task',
            state: 'review',
            note: 'Answer for $id',
            who: 'Codex',
            at: DateTime(2026, 12, 19),
          ),
        );
      }
      saved.save(flush: true);

      final sent = <(String, String)>[];
      Future<void> deliver(String server, String user) async {
        final client = SupabaseClient(
          server,
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            expect(request.url.pathSegments.last, 'report_task_chat');
            final args = jsonDecode(request.body) as Map<String, dynamic>;
            sent.add((request.url.origin, args['p_report'] as String));
            return http.Response(
              'true',
              200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        addTearDown(client.dispose);
        await Worker(
          remote: _LocalRemote(client, server: server, userId: user),
          tmux: Tmux(dir: dir.path),
          book: AgentBook(home: dir.path, config: dir.path),
          state: WorkerState(checkpoint),
          home: dir.path,
        ).sendTaskReportsForTest();
      }

      await deliver('http://localhost:54321', 'owner');
      expect(sent, [('http://localhost:54321', 'ours')]);
      expect(WorkerState(checkpoint).taskReports.map((report) => report.id), [
        'other-server',
        'other-user',
      ]);

      await deliver('http://localhost:54322', 'owner');
      await deliver('http://localhost:54321', 'other');
      expect(sent, [
        ('http://localhost:54321', 'ours'),
        ('http://localhost:54322', 'other-server'),
        ('http://localhost:54321', 'other-user'),
      ]);
      expect(WorkerState(checkpoint).taskReports, isEmpty);
    },
  );

  test('only an absent report RPC uses the legacy write path', () async {
    final dir = Directory.systemTemp.createTempSync('caldo_legacy_report');
    addTearDown(() => dir.deleteSync(recursive: true));
    final answers = <String?>[];
    var rpcAvailable = true;
    final client = SupabaseClient(
      'http://localhost:54321',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        expect(request.url.pathSegments.last, 'report_task_chat');
        return http.Response(
          rpcAvailable
              ? 'false'
              : '{"code":"PGRST202","message":"Missing RPC"}',
          rpcAvailable ? 200 : 404,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);
    final state = WorkerState(File('${dir.path}/state'));
    final report = TaskReport(
      id: 'legacy-report',
      owner: '["http://localhost:54321","owner"]',
      chat: 'legacy-chat',
      task: 'legacy-task',
      state: 'review',
      note: 'Legacy answer',
      who: 'Codex',
      at: DateTime(2026, 12, 19),
    );
    state.taskReports.add(report);
    final worker = Worker(
      remote: _LocalRemote(client),
      tmux: Tmux(dir: dir.path),
      book: AgentBook(home: dir.path, config: dir.path),
      state: state,
      home: dir.path,
      reportLegacy: (task, {required state, note, required who}) async {
        expect((task, state, who), ('legacy-task', 'review', 'Codex'));
        answers.add(note);
      },
    );

    await expectLater(worker.sendTaskReportsForTest(), throwsStateError);
    expect(answers, isEmpty);
    expect(state.taskReports.single.id, report.id);

    rpcAvailable = false;
    await worker.sendTaskReportsForTest();
    expect(answers, ['Legacy answer']);
    expect(state.taskReports, isEmpty);
  });

  test(
    'a stand-in answer survives lost write-back acknowledgement and restart',
    () async {
      final dir = Directory.systemTemp.createTempSync('caldo_task_report');
      addTearDown(() => dir.deleteSync(recursive: true));
      final reviews = <String>[];
      final notes = <String>[];
      final accepted = <String>{};
      final client = SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          if (request.url.pathSegments.last == 'report_task_chat') {
            final row = jsonDecode(request.body) as Map;
            if (row['p_state'] == 'review') {
              final id = row['p_report'] as String;
              reviews.add(id);
              if (accepted.add(id)) {
                notes.add(row['p_note'] as String);
                return http.Response(
                  '{"message":"Lost response"}',
                  500,
                  request: request,
                );
              }
            }
            return http.Response(
              'true',
              200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.method == 'GET') {
            return http.Response('[]', 200, request: request);
          }
          return http.Response('', 204, request: request);
        }),
      );
      addTearDown(client.dispose);
      final checkpoint = File('${dir.path}/state');
      Worker worker() => Worker(
        remote: _LocalRemote(client),
        tmux: Tmux(dir: dir.path),
        book: AgentBook(home: dir.path, config: dir.path),
        state: WorkerState(checkpoint),
        home: dir.path,
        tasks: RemoteTaskLookup(FakeRemote(FakeServer())),
      );
      final first = worker();
      const ask = ChatAsk(
        id: '00000000-0000-4000-8000-000000000001',
        taskUuid: '00000000-0000-4000-8000-000000000002',
        agent: 'codex',
        title: 'Write back',
        permission: 'full',
      );
      const spec = AgentSpec(id: 'codex', label: 'Codex stand-in', command: []);
      final chat = await first.attachTalkForTest(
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
IFS= read -r line
reply "$line" '{}'
IFS= read -r line
IFS= read -r line
reply "$line" '{"thread":{"id":"task-report-thread"}}'
IFS= read -r line
reply "$line" '{}'
printf '%s\n' '{"method":"turn/started","params":{"turn":{"id":"report"}}}'
printf '%s\n' '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"reply","text":"[caldo:finished]\nThe report is ready."}}}'
printf '%s\n' '{"method":"turn/completed","params":{"turn":{"id":"report","status":"completed"}}}'
IFS= read -r line
''',
          ],
      );
      addTearDown(chat.close);
      await chat.send({'kind': 'line', 'data': 'Write the report.'});
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!first.state.taskReports.any(
        (report) => report.state == 'review',
      )) {
        if (DateTime.now().isAfter(deadline)) {
          fail('The worker never queued its answer.');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await expectLater(
        first.sendTaskReportsForTest(),
        throwsA(isA<PostgrestException>()),
      );
      final restarted = worker();
      expect(restarted.state.taskReports.single.id, reviews.single);
      await restarted.sendTaskReportsForTest();
      expect(reviews, [reviews.first, reviews.first]);
      expect(notes.single, contains('— Codex stand-in, '));
      expect(notes.single, endsWith('The report is ready.'));
      expect(worker().state.taskReports, isEmpty);
    },
  );
}
