import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo_worker/mcp/accounts.dart';
import 'package:caldo_worker/mcp/agents.dart';
import 'package:caldo_worker/mcp/codex_rpc.dart';
import 'package:caldo_worker/mcp/kept.dart';
import 'package:caldo_worker/mcp/project_files.dart';
import 'package:caldo_worker/mcp/talk.dart';
import 'package:caldo_worker/mcp/terminal.dart';
import 'package:caldo_worker/mcp/usage.dart';
import 'package:caldo_worker/mcp/worker.dart' show answerOf, editOf, withoutNul;
import 'package:caldo_worker/models/chat_context.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_cache.dart';
import 'package:caldo/services/chat_unread.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart' show Surface;
import 'package:caldo/widgets/chat_working_orbit.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart' show ClaudeMark;
import 'package:caldo/utils/dates.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:caldo_worker/caldo_chat.dart' show Wire;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactory, databaseFactoryFfi, sqfliteFfiInit;
import 'package:supabase/supabase.dart';
import 'package:xterm/xterm.dart';

import 'support/widget_chat_cache.dart';

/// What a talk said, as the worker would have sent it on.
class _Heard implements TalkSink {
  final items = <String, (String, Map<String, Object?>)>{};
  final order = <String>[];
  final deltas = <String, String>{};
  final states = <String>[];
  String? session;
  String? answer;

  @override
  void item(String id, String kind, Map<String, Object?> body) {
    if (!items.containsKey(id)) order.add(id);
    items[id] = (kind, body);
  }

  @override
  void delta(String id, String text) => deltas[id] = (deltas[id] ?? '') + text;

  @override
  void stands(String state, {String? note}) {
    states.add(state);
    notes.add(note);
  }

  @override
  void inSession(String id) => session = id;

  final turnEvents = <String>[];

  @override
  void inputSettled(Talk source) => turnEvents.add('input');

  /// Whether the last turn was refused for the account's limit, and when
  /// that was said to be lifted.
  bool limited = false;
  DateTime? resets;

  /// Whether the last turn ended waiting on background work, and the
  /// notes the states were said with.
  bool goesOn = false;
  final notes = <String?>[];

  @override
  void turnEnded(
    String answer, {
    bool failed = false,
    bool limited = false,
    DateTime? resets,
    bool goesOn = false,
  }) {
    turnEvents.add('ended');
    this.answer = answer;
    this.goesOn = goesOn;
    this.limited = limited;
    this.resets = resets;
  }

  /// What the chat has spent, kept as the worker keeps it.
  Map<String, Object?>? spent;

  @override
  void usage({
    Map<String, Object?> set = const {},
    Map<String, num> add = const {},
  }) => spent = ChatUsage.merged(spent, set: set, add: add);

  ChatUsage get counted => ChatUsage.of(spent)!;

  int? code;

  @override
  void exited(int code, String why, {Cut? cut}) {
    this.code = code;
    this.cut = cut;
  }

  Cut? cut;
}

class _CodexStarting extends CodexTalk {
  _CodexStarting(TalkSink sink)
    : super(
        const ChatAsk(id: 'chat', agent: 'codex'),
        sink,
        dir: '/work',
      );

  final requests = <Map<String, Object?>>[];

  @override
  Future<void> startProgram(String files, List<String> argv) async {}

  @override
  Future<void> writeLine(String line, {bool confirm = false}) async {
    requests.add(jsonDecode(line) as Map<String, Object?>);
  }

  void reply(Map<String, Object?> result) {
    take({'id': requests.last['id'], 'result': result});
  }
}

/// Waits, a little at a time, until [done].
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

/// [ProjectStore] in memory: saves hold only on the version they name.
void main() {
  group('a talk', () {
    const ask = ChatAsk(id: 'c', agent: 'claude');
    const claude = AgentSpec(
      id: 'claude',
      label: 'Claude',
      command: ['claude'],
    );

    test('selects the provider adapter at the worker boundary', () {
      final sink = _Heard();
      final chosen = talkFor(
        claude,
        ask,
        sink,
        '/workspace',
        given: '/attachments',
        promptFile: '/prompt',
      );
      expect(
        chosen,
        isA<ClaudeTalk>()
            .having((talk) => talk.dir, 'dir', '/workspace')
            .having((talk) => talk.given, 'given', '/attachments')
            .having((talk) => talk.promptFile, 'promptFile', '/prompt')
            .having((talk) => talk.sink, 'sink', same(sink)),
      );
      expect(
        talkFor(
          const AgentSpec(id: 'codex', label: 'Codex', command: ['codex']),
          const ChatAsk(id: 'c', agent: 'codex'),
          sink,
          '/workspace',
        ),
        isA<CodexTalk>().having((talk) => talk.sink, 'sink', same(sink)),
      );
      expect(
        talkFor(
          const AgentSpec(id: 'shell', label: 'Shell', command: ['sh']),
          const ChatAsk(id: 'c', agent: 'shell'),
          sink,
          '/workspace',
        ),
        isNull,
      );
    });

    test(
      'Claude hides the status line and sends the outcome to the worker',
      () {
        final argv = ClaudeTalk.argv(claude, ask, resume: 'saved');
        expect(
          argv[argv.indexOf('--append-system-prompt') + 1],
          contains('[caldo:needs-input]'),
        );
        final heard = _Heard();
        final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
        const text = 'Done. Let me know if you want tests.';
        const reply = '[caldo:finished]\n$text';
        for (final event in [
          {
            'type': 'message_start',
            'message': {'id': 'final'},
          },
          {
            'type': 'content_block_start',
            'content_block': {'type': 'text'},
          },
          for (final piece in [
            '[caldo:',
            'finished]',
            '\nDone. ',
            'Let me know if you want tests.',
          ])
            {
              'type': 'content_block_delta',
              'delta': {'type': 'text_delta', 'text': piece},
            },
        ]) {
          talk.take({'type': 'stream_event', 'event': event});
        }
        talk.take({
          'type': 'assistant',
          'message': {
            'id': 'final',
            'content': [
              {'type': 'text', 'text': reply},
            ],
          },
        });
        talk.take({
          'type': 'result',
          'result': reply,
          'permission_denials': [
            {'tool_name': 'Bash'},
          ],
        });
        expect(heard.deltas['final:0'], text);
        expect(heard.items['final:0']!.$2['text'], text);
        expect(heard.answer, reply);
        expect(heard.states.last, 'finished');
      },
    );

    test("a compaction is a note, and its summary isn't the user's", () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      for (final line in [
        {
          'type': 'system',
          'subtype': 'compact_boundary',
          'uuid': 'b1',
          'compact_metadata': {'pre_tokens': 18496, 'post_tokens': 2670},
        },
        {
          'type': 'user',
          'isCompactSummary': true,
          'uuid': 'u1',
          'message': {
            'role': 'user',
            'content': 'This session is being continued from a previous...',
          },
        },
        {
          'type': 'user',
          'isReplay': true,
          'uuid': 'u2',
          'message': {
            'role': 'user',
            'content':
                '<local-command-stdout>Compacted </local-command-stdout>',
          },
        },
      ]) {
        talk.take(line);
      }
      expect(heard.order, ['b1']);
      expect(heard.items['b1']!.$2['text'], 'Context compacted.');
      expect(heard.spent?['context'], 2670);
    });

    test("reads Claude's stream: words as they come, tools, a question", () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      for (final line in [
        {'type': 'system', 'subtype': 'init', 'session_id': 's1'},
        {'type': 'system', 'subtype': 'status', 'status': 'requesting'},
        {
          'type': 'stream_event',
          'event': {
            'type': 'message_start',
            'message': {'id': 'm1'},
          },
        },
        {
          'type': 'stream_event',
          'event': {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'tool_use', 'id': 't1', 'name': 'Bash'},
          },
        },
        {
          'type': 'assistant',
          'message': {
            'id': 'm1',
            'content': [
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'Bash',
                'input': {'command': 'ls -A | wc -l'},
              },
            ],
          },
        },
        {
          'type': 'control_request',
          'request_id': 'r1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'input': {'command': 'ls -A | wc -l'},
            'permission_suggestions': [
              {'type': 'setMode', 'mode': 'acceptEdits'},
            ],
          },
        },
        {
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 't1', 'content': '3'},
            ],
          },
        },
        {
          'type': 'stream_event',
          'event': {
            'type': 'message_start',
            'message': {'id': 'm2'},
          },
        },
        {
          'type': 'stream_event',
          'event': {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'thinking'},
          },
        },
        {
          'type': 'stream_event',
          'event': {
            'type': 'content_block_start',
            'index': 1,
            'content_block': {'type': 'text', 'text': ''},
          },
        },
        for (final piece in ['There are ', '3 files.'])
          {
            'type': 'stream_event',
            'event': {
              'type': 'content_block_delta',
              'index': 1,
              'delta': {'type': 'text_delta', 'text': piece},
            },
          },
        {
          'type': 'assistant',
          'message': {
            'id': 'm2',
            'content': [
              {'type': 'text', 'text': 'There are 3 files.'},
            ],
          },
        },
        {
          'type': 'result',
          'subtype': 'success',
          'result': 'There are 3 files.',
        },
      ]) {
        talk.take(line);
      }
      expect(heard.session, 's1');
      expect(heard.order, ['t1', 'ask:r1', 'm2:0']);
      final (kind, tool) = heard.items['t1']!;
      expect(kind, 'tool');
      expect(tool['line'], 'ls -A | wc -l');
      expect(tool['output'], '3');
      expect(tool['done'], isTrue);
      expect(heard.items['ask:r1']!.$2['choices'], ['allow', 'always', 'deny']);
      // The pieces and the whole block are one item by one id.
      expect(heard.deltas['m2:0'], 'There are 3 files.');
      expect(heard.items['m2:0']!.$2['text'], 'There are 3 files.');
      expect(heard.answer, 'There are 3 files.');
      expect(heard.states, ['running', 'asking', 'finished']);
    });

    test("reads Codex's app server: its thread, a command, its answer", () {
      final heard = _Heard();
      final talk = CodexTalk(
        const ChatAsk(id: 'c', agent: 'codex'),
        heard,
        dir: '/tmp',
      );
      for (final line in [
        {
          'method': 'turn/started',
          'params': {
            'turn': {'id': 'turn1'},
          },
        },
        {
          'method': 'item/started',
          'params': {
            'item': {
              'type': 'commandExecution',
              'id': 'i1',
              'command': 'git status',
            },
          },
        },
        {
          'id': 7,
          'method': 'item/commandExecution/requestApproval',
          'params': {'itemId': 'i1', 'command': 'git status', 'reason': 'Why'},
        },
        {
          'method': 'item/completed',
          'params': {
            'item': {
              'type': 'commandExecution',
              'id': 'i1',
              'command': 'git status',
              'aggregatedOutput': 'clean',
              'exitCode': 0,
            },
          },
        },
        {
          'method': 'item/agentMessage/delta',
          'params': {'itemId': 'i2', 'delta': 'All '},
        },
        {
          'method': 'item/agentMessage/delta',
          'params': {'itemId': 'i2', 'delta': 'clean.'},
        },
        {
          'method': 'item/completed',
          'params': {
            'item': {'type': 'agentMessage', 'id': 'i2', 'text': 'All clean.'},
          },
        },
        {
          'method': 'turn/completed',
          'params': {
            'turn': {'id': 'turn1', 'status': 'completed'},
          },
        },
      ]) {
        talk.take(line);
      }
      expect(heard.order, ['i1', 'ask:7', 'i2']);
      expect(heard.items['i1']!.$2['output'], 'clean');
      expect(heard.items['i1']!.$2['failed'], isFalse);
      expect(heard.items['ask:7']!.$2['line'], 'git status');
      expect(heard.deltas['i2'], 'All clean.');
      expect(heard.answer, 'All clean.');
      expect(heard.states.last, 'finished');
      talk.answer('ask:7', 'always');
      expect(heard.items['ask:7']!.$2['answer'], 'always');
    });

    testWidgets('Codex can start when its opening requests take over 30s', (
      tester,
    ) async {
      final heard = _Heard();
      final talk = _CodexStarting(heard);
      final started = talk.start(files: '/unused');

      await tester.pump();
      expect(talk.requests.last['method'], 'initialize');
      await tester.pump(const Duration(seconds: 37));
      talk.reply({});

      await tester.pump();
      expect(talk.requests.last['method'], 'thread/start');
      await tester.pump(const Duration(seconds: 37));
      talk.reply({
        'thread': {'id': 'session'},
      });

      await started;
      expect(heard.session, 'session');
    });

    for (final completesFirst in [false, true]) {
      test(
        'Codex settles a steer with completesFirst=$completesFirst',
        () async {
          final dir = Directory.systemTemp.createTempSync('codex_steer');
          addTearDown(() => dir.deleteSync(recursive: true));
          final heard = _Heard();
          final talk =
              CodexTalk(
                  const ChatAsk(id: 'chat', agent: 'codex', permission: 'full'),
                  heard,
                  dir: dir.path,
                )
                ..env = [
                  'sh',
                  '-c',
                  r'''
reply() {
  id=${1#*\"id\":}
  printf '{"id":%s,"result":%s}\n' "${id%%,*}" "$2"
}
complete() {
  printf '%s\n' '{"method":"turn/completed","params":{"turn":{"id":"t","status":"completed"}}}'
}
IFS= read -r initialize
reply "$initialize" '{}'
IFS= read -r initialized
IFS= read -r thread
reply "$thread" '{"thread":{"id":"s"}}'
IFS= read -r start
case "$start" in *'"method":"turn/start"'*) ;; *) exit 1 ;; esac
reply "$start" '{"turn":{"id":"t"}}'
printf '%s\n' '{"method":"turn/started","params":{"turn":{"id":"t"}}}'
IFS= read -r steer
case "$steer" in *'"method":"turn/steer"'*) ;; *) exit 1 ;; esac
if [ "$1" = true ]; then complete; fi
reply "$steer" '{"turnId":"t"}'
if [ "$1" = false ]; then
  # Let the worker receive the RPC reply before finishing the turn.
  while [ ! -f finish ]; do sleep 0.02; done
  complete
fi
IFS= read -r unused
''',
                  'codex-stand-in',
                  '$completesFirst',
                ];
          addTearDown(talk.close);
          await talk.start(files: '${dir.path}/talk');
          talk.say('Start this turn');
          await _until(
            () => heard.states.where((s) => s == 'running').length == 2,
          );
          await _until(() => heard.turnEvents.isNotEmpty);
          expect(heard.turnEvents, ['input']);
          heard.turnEvents.clear();
          talk.say('Follow up during the turn');
          if (!completesFirst) {
            await _until(() => heard.turnEvents.isNotEmpty);
            expect(heard.turnEvents, ['input']);
            File('${dir.path}/finish').createSync();
          }
          await _until(() => heard.turnEvents.length == 2);
          expect(
            heard.turnEvents,
            completesFirst ? ['ended', 'input'] : ['input', 'ended'],
          );
        },
      );
    }

    test(
      'Codex exit settles pending input without changing the turn state',
      () async {
        final dir = Directory.systemTemp.createTempSync('codex_exit');
        addTearDown(() => dir.deleteSync(recursive: true));
        final heard = _Heard();
        final talk =
            CodexTalk(
                const ChatAsk(id: 'chat', agent: 'codex', permission: 'full'),
                heard,
                dir: dir.path,
              )
              ..env = [
                'sh',
                '-c',
                r'''
IFS= read -r initialize
printf '%s\n' '{"id":0,"result":{}}'
IFS= read -r initialized
IFS= read -r thread
printf '%s\n' '{"id":1,"result":{"thread":{"id":"session"}}}'
IFS= read -r start
case "$start" in *'"method":"turn/start"'*) exit 7 ;; *) exit 1 ;; esac
''',
              ];
        addTearDown(talk.close);
        await talk.start(files: '${dir.path}/talk');
        await expectLater(
          talk
              .say('Run this turn', id: 'user', confirm: true)
              .timeout(const Duration(seconds: 5)),
          throwsA(isA<CodexRpcClosed>()),
        );
        expect(heard.code, 7);
        expect(heard.states, ['running']);
        expect(heard.turnEvents, ['input']);
        expect(talk.hasPendingInput, isFalse);
      },
    );

    test('answers Codex with the decisions its question offers', () {
      // As codex-cli 0.172 asks: no decision for the session, no decline.
      const asked = {
        'command': "/usr/bin/bash -lc 'git fetch origin'",
        'proposedExecpolicyAmendment': ['git', 'fetch'],
        'availableDecisions': [
          'accept',
          {
            'acceptWithExecpolicyAmendment': {
              'execpolicy_amendment': ['git', 'fetch'],
            },
          },
          'cancel',
        ],
      };
      const command = 'item/commandExecution/requestApproval';
      expect(codexVerdict(command, asked, 'allow'), {'decision': 'accept'});
      expect(codexVerdict(command, asked, 'always'), {
        'decision': {
          'acceptWithExecpolicyAmendment': {
            'execpolicy_amendment': ['git', 'fetch'],
          },
        },
      });
      expect(codexVerdict(command, asked, 'deny'), {'decision': 'cancel'});
      // A question that lists none takes them all, as before.
      expect(codexVerdict(command, const {}, 'always'), {
        'decision': 'acceptForSession',
      });
      expect(codexVerdict(command, const {}, 'deny'), {'decision': 'decline'});
      expect(codexVerdict('execCommandApproval', const {}, 'always'), {
        'decision': 'approved_for_session',
      });

      const wanted = {
        'permissions': {
          'network': {'enabled': true},
          'fileSystem': null,
        },
      };
      const more = 'item/permissions/requestApproval';
      expect(codexVerdict(more, wanted, 'allow'), {
        'permissions': {
          'network': {'enabled': true},
        },
        'scope': 'turn',
      });
      expect(codexVerdict(more, wanted, 'always')['scope'], 'session');
      expect(codexVerdict(more, wanted, 'deny'), {
        'permissions': const <String, Object?>{},
        'scope': 'turn',
      });
      expect(codexWanted(wanted['permissions']), 'Network');
    });

    test("asks for Codex's wider permissions, and a change answers them", () {
      final heard = _Heard();
      final talk = CodexTalk(
        const ChatAsk(id: 'c', agent: 'codex'),
        heard,
        dir: '/tmp',
      );
      talk.take({
        'id': 3,
        'method': 'item/permissions/requestApproval',
        'params': {
          'reason': 'Fetch packages',
          'permissions': {
            'network': {'enabled': true},
            'fileSystem': {
              'read': null,
              'write': ['/home/a/.pub-cache'],
            },
          },
        },
      });
      talk.take({
        'id': 4,
        'method': 'item/commandExecution/requestApproval',
        'params': {'command': 'git push'},
      });
      expect(heard.items['ask:3']!.$2['line'], 'Fetch packages');
      expect(
        heard.items['ask:3']!.$2['detail'],
        'Network\nWrite /home/a/.pub-cache',
      );
      expect(heard.states.last, 'asking');

      // Full access chosen in the app mid-turn: what waits is allowed, and
      // what Codex asks for the rest of the turn too.
      talk.retuned(
        const ChatAsk(id: 'c', agent: 'codex', permission: 'full-access'),
      );
      expect(heard.items['ask:3']!.$2['answer'], 'allow');
      expect(heard.items['ask:4']!.$2['answer'], 'allow');
      expect(heard.states.last, 'running');
      talk.take({
        'id': 5,
        'method': 'item/fileChange/requestApproval',
        'params': {'itemId': 'f1'},
      });
      expect(heard.items['ask:5']!.$2['answer'], 'allow');
      expect(heard.states.last, 'running');
    });

    test(
      "draws Claude's AskUserQuestion as questions and says the answers",
      () {
        final heard = _Heard();
        final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
        final input = {
          'questions': [
            {
              'question': 'Which colour?',
              'header': 'Colour',
              'options': [
                {'label': 'Red', 'description': 'Warm'},
                {'label': 'Blue', 'description': 'Cool'},
              ],
              'multiSelect': false,
            },
            {
              'question': 'Which fruits?',
              'header': 'Fruits',
              'options': [
                {'label': 'Apple', 'description': ''},
                {'label': 'Plum', 'description': ''},
              ],
              'multiSelect': true,
            },
          ],
        };
        final request = {
          'subtype': 'can_use_tool',
          'tool_name': 'AskUserQuestion',
          'input': input,
        };
        for (final line in [
          {'type': 'system', 'subtype': 'init', 'session_id': 's1'},
          {
            'type': 'assistant',
            'message': {
              'id': 'm1',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 't1',
                  'name': 'AskUserQuestion',
                  'input': input,
                },
              ],
            },
          },
          {'type': 'control_request', 'request_id': 'r1', 'request': request},
          {
            'type': 'user',
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 't1',
                  'content': 'The user answered…',
                },
              ],
            },
          },
        ]) {
          talk.take(line);
        }
        // The question is its record; no tool line says it again.
        expect(heard.order, ['ask:r1']);
        final body = heard.items['ask:r1']!.$2;
        expect(body['choices'], ['answer', 'deny']);
        expect((body['questions'] as List).length, 2);
        expect(heard.states.last, 'asking');

        const answers = {
          'Which colour?': 'Blue',
          'Which fruits?': 'Apple, Plum',
        };
        talk.answer('ask:r1', 'answer', answers: answers);
        expect(heard.items['ask:r1']!.$2['answers'], answers);
        expect(heard.states.last, 'running');

        // What Claude is told, as tried on Claude 2.1: the answers by
        // each question's words, beside the questions.
        expect(claudeVerdict(request, 'answer', answers: answers), {
          'behavior': 'allow',
          'updatedInput': {...input, 'answers': answers},
        });
        expect(claudeVerdict(request, 'deny')['behavior'], 'deny');
        // An app with only Allow can't answer; Claude is told so, not
        // that nothing was chosen.
        expect(claudeVerdict(request, 'allow')['behavior'], 'deny');
        // Other tools are as they were.
        expect(
          claudeVerdict({
            'tool_name': 'Bash',
            'input': {'command': 'ls'},
          }, 'allow'),
          {
            'behavior': 'allow',
            'updatedInput': {'command': 'ls'},
          },
        );
      },
    );

    test('takes NULs out of an item, which Postgres refuses', () {
      final clean = {
        'line': 'ok',
        'n': [1, 'two'],
      };
      expect(identical(withoutNul(clean), clean), isTrue);
      expect(
        withoutNul({
          'line': 'a\u0000b',
          'output': [
            {'x': '\u0000'},
            3,
          ],
          'done': true,
        }),
        {
          'line': 'ab',
          'output': [
            {'x': ''},
            3,
          ],
          'done': true,
        },
      );
    });

    test('reads an edit as the app writes it', () {
      expect(editOf('u1ab what it\nnow says'), ('u1ab', 'what it\nnow says'));
      expect(editOf('u1ab'), (null, ''));
      expect(editOf(null), (null, ''));
      final told = editedWords('Fix the bug', 'Fix the bug\nand test it');
      expect(told, contains('> Fix the bug\n\n[It now says:]'));
      expect(told, contains('> Fix the bug\n> and test it'));
    });

    test('reads an answer as the app writes it, old or new', () {
      var (item, choice, answers) = answerOf('allow ask:r1');
      expect((item, choice), ('ask:r1', 'allow'));
      expect(answers, isEmpty);
      (item, choice, answers) = answerOf(
        'answer ask:r1 ${jsonEncode({'Which one?': 'A, B c'})}',
      );
      expect((item, choice), ('ask:r1', 'answer'));
      expect(answers, {'Which one?': 'A, B c'});
      (item, choice, answers) = answerOf('answer ask:r1 {"cut');
      expect((item, choice), ('ask:r1', 'answer'));
      expect(answers, isEmpty);
      expect(answerOf('allow').$1, isNull);
      expect(answerOf(null).$1, isNull);
    });

    test("counts what Claude's turns spend, its context and its limits", () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      Map<String, Object?> result(double cost, int input, int output) => {
        'type': 'result',
        'subtype': 'success',
        'duration_ms': 1000,
        // A result's totals are its program's, from its start.
        'total_cost_usd': cost,
        'modelUsage': {
          'claude-opus-5-5': {
            'inputTokens': input,
            'outputTokens': output,
            'cacheReadInputTokens': input * 10,
            'cacheCreationInputTokens': 5,
            'contextWindow': 200000,
          },
        },
      };
      for (final line in [
        {
          'type': 'system',
          'subtype': 'init',
          'session_id': 's1',
          'model': 'claude-opus-5-5',
        },
        {
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_delta',
            'usage': {
              'input_tokens': 2,
              'cache_creation_input_tokens': 1000,
              'cache_read_input_tokens': 49000,
              'output_tokens': 300,
            },
          },
        },
        // A helper's request is its own context, not the chat's.
        {
          'type': 'stream_event',
          'parent_tool_use_id': 'toolu_1',
          'event': {
            'type': 'message_delta',
            'usage': {'input_tokens': 90000, 'output_tokens': 1},
          },
        },
        {
          'type': 'rate_limit_event',
          'rate_limit_info': {
            'status': 'allowed',
            'unifiedWindows': {
              'five_hour': {'utilization': 0.41, 'resetsAt': 1795341600},
              'seven_day': {'utilization': 0.14, 'resetsAt': 1795374000},
            },
          },
        },
        result(0.25, 10, 100),
        result(0.40, 30, 150),
      ]) {
        talk.take(line);
      }
      final used = heard.counted;
      expect(used.model, 'claude-opus-5-5');
      expect(used.context, 50302);
      expect(used.window, 200000);
      expect(used.filled, closeTo(0.2515, 0.0001));
      expect(used.turns, 2);
      expect(used.working, const Duration(seconds: 2));
      expect(used.cost, closeTo(0.40, 1e-9));
      expect(used.input, 30);
      expect(used.output, 150);
      expect(used.cacheRead, 300);
      expect(used.cacheWrite, 5);
      expect([for (final l in used.limits) l.name], ['five_hour', 'seven_day']);
      expect(used.limits.first.used, 0.41);
      expect(used.limits.first.span, 300);
      expect(
        used.limits.first.resets,
        DateTime.fromMillisecondsSinceEpoch(1795341600 * 1000),
      );

      // Its program started again counts from nothing; the chat goes on.
      final again = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      again.take(result(0.10, 4, 6));
      expect(heard.counted.cost, closeTo(0.50, 1e-9));
      expect(heard.counted.input, 34);
      expect(heard.counted.turns, 3);
    });

    test("counts what Codex's thread spends, once each", () {
      final heard = _Heard();
      final talk = CodexTalk(
        const ChatAsk(id: 'c', agent: 'codex'),
        heard,
        dir: '/tmp',
      );
      Map<String, Object?> tokens(int total, int last) => {
        'method': 'thread/tokenUsage/updated',
        'params': {
          'tokenUsage': {
            'total': {
              'totalTokens': total,
              'inputTokens': total - 10,
              'cachedInputTokens': (total - 10) ~/ 2,
              'outputTokens': 10,
            },
            'last': {
              'totalTokens': last,
              'inputTokens': last - 10,
              'cachedInputTokens': 0,
              'outputTokens': 10,
            },
            'modelContextWindow': 272000,
          },
        },
      };
      for (final line in [
        {
          'method': 'turn/started',
          'params': {
            'turn': {'id': 't1'},
          },
        },
        // A resumed thread's total holds its past: only its last is new.
        tokens(5010, 1010),
        // Said again as the limits change: nothing new.
        tokens(5010, 1010),
        tokens(7010, 2010),
        {
          'method': 'account/rateLimits/updated',
          'params': {
            'rateLimits': {
              'primary': {
                'usedPercent': 12,
                'windowDurationMins': 300,
                'resetsAt': 1795341600,
              },
              'secondary': {'usedPercent': 3, 'windowDurationMins': 10080},
            },
          },
        },
        {
          'method': 'turn/completed',
          'params': {
            'turn': {'id': 't1', 'status': 'completed'},
          },
        },
      ]) {
        talk.take(line);
      }
      final used = heard.counted;
      expect(used.turns, 1);
      expect(used.context, 2010);
      expect(used.window, 272000);
      // 1000 taken in at first, then 2000 more, half of those cached.
      expect(used.input + used.cacheRead, 3000);
      expect(used.cacheRead, 1000);
      expect(used.output, 10);
      expect(used.cost, isNull);
      expect([for (final l in used.limits) l.used], [0.12, 0.03]);
      expect([for (final l in used.limits) l.span], [300, 10080]);
    });

    test('a Codex feature bucket leaves the shared account limits intact', () {
      final heard = _Heard();
      final talk = CodexTalk(
        const ChatAsk(id: 'c', agent: 'codex'),
        heard,
        dir: '/tmp',
      );
      void update(Map<String, Object?> limits) => talk.take({
        'method': 'account/rateLimits/updated',
        'params': {'rateLimits': limits},
      });
      update({
        'limitId': 'codex',
        'primary': {'usedPercent': 42, 'windowDurationMins': 10080},
        'secondary': null,
      });
      update({
        'limitId': 'codex_other',
        'primary': {'usedPercent': 75, 'windowDurationMins': 300},
      });
      expect(heard.counted.limits.single.used, 0.42);
      expect(heard.counted.limits.single.span, 10080);
    });

    test('a turn ended on background work waits on it, not finished', () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      talk.take({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': [
          {'task_id': 'b1', 'description': 'Run the full test suite'},
        ],
      });
      talk.take({
        'type': 'result',
        'subtype': 'success',
        'result': "The tests are still running; I'll be told when they end.",
      });
      expect(heard.goesOn, isTrue);
      expect(heard.states.last, 'running');
      expect(heard.notes.last, 'Waiting for Run the full test suite');

      // Told its work ended, Claude carries on by itself: the note goes.
      talk.take({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': <Object>[],
      });
      talk.take({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
      });
      expect(heard.states.last, 'running');
      expect(heard.notes.last, isNull);
      talk.take({'type': 'result', 'subtype': 'success', 'result': 'Passed.'});
      expect(heard.goesOn, isFalse);
      expect(heard.states.last, 'finished');
    });

    test('a turn a permission was refused in waits for the user', () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      talk.take({
        'type': 'result',
        'subtype': 'success',
        'result': 'Merged nothing yet.',
        'permission_denials': [
          {'tool_name': 'Bash', 'tool_use_id': 't1'},
        ],
      });
      expect(heard.states.last, 'your_turn');
    });

    testWidgets('a background wait that ends unheard finishes the turn', (
      tester,
    ) async {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      talk.take({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': [
          {'task_id': 'b1', 'description': 'Watch the build'},
        ],
      });
      talk.take({'type': 'result', 'subtype': 'success', 'result': 'Wait.'});
      talk.take({
        'type': 'system',
        'subtype': 'background_tasks_changed',
        'tasks': <Object>[],
      });
      await tester.pump(const Duration(seconds: 29));
      expect(heard.states.last, 'running');
      await tester.pump(const Duration(seconds: 2));
      expect(heard.states.last, 'finished');
    });

    test("tells a turn Claude's limit refused, and when it is lifted", () {
      final heard = _Heard();
      final talk = ClaudeTalk(claude, ask, heard, dir: '/tmp');
      for (final line in [
        {
          'type': 'rate_limit_event',
          'rate_limit_info': {
            'status': 'rejected',
            'resetsAt': 1795380000,
            'rateLimitType': 'five_hour',
            'unifiedWindows': {
              'five_hour': {'utilization': 1.0, 'resetsAt': 1795380000},
              'seven_day': {'utilization': 0.4, 'resetsAt': 1795374000},
            },
          },
        },
        {
          'type': 'assistant',
          'parent_tool_use_id': null,
          'error': 'rate_limit',
          'message': {
            'id': 'm1',
            'content': [
              {'type': 'text', 'text': "You've hit your limit · resets 11pm"},
            ],
          },
        },
        {
          'type': 'result',
          'subtype': 'success',
          'is_error': true,
          'result': "You've hit your limit · resets 11pm",
        },
      ]) {
        talk.take(line);
      }
      expect(heard.limited, isTrue);
      expect(heard.resets, DateTime.fromMillisecondsSinceEpoch(1795380000000));

      // The next turn, gone through, is not.
      talk.take({'type': 'result', 'subtype': 'success', 'result': 'Done.'});
      expect(heard.limited, isFalse);
      expect(heard.resets, isNull);
    });

    test("tells a turn Codex's limit refused, and when it is lifted", () {
      final heard = _Heard();
      final talk = CodexTalk(
        const ChatAsk(id: 'c', agent: 'codex'),
        heard,
        dir: '/tmp',
      );
      for (final line in [
        {
          'method': 'account/rateLimits/updated',
          'params': {
            'rateLimits': {
              'primary': {'usedPercent': 100, 'resetsAt': 1795341600},
              'secondary': {'usedPercent': 30, 'resetsAt': 1795374000},
            },
          },
        },
        {
          'method': 'turn/completed',
          'params': {
            'turn': {
              'id': 't1',
              'status': 'failed',
              'error': {
                'message': "You've hit your usage limit.",
                'codexErrorInfo': 'usageLimitExceeded',
              },
            },
          },
        },
      ]) {
        talk.take(line);
      }
      expect(heard.limited, isTrue);
      expect(heard.resets, DateTime.fromMillisecondsSinceEpoch(1795341600000));
    });

    test("finds Claude's transcript of a session", () {
      expect(
        claudeTranscript('/home/a', '/home/a/dev/src/Caldo', 's'),
        '/home/a/.claude/projects/-home-a-dev-src-Caldo/s.jsonl',
      );
    });

    test('resumes only a session Claude has written down', () {
      // Named by its first hook but never spoken in, a session has no
      // transcript, and `--resume` on it ends Claude at once.
      final home = Directory.systemTemp.createTempSync('caldo_resume').path;
      addTearDown(() => Directory(home).deleteSync(recursive: true));
      const dir = '/work';
      expect(resumable(claude, home, dir, 's'), isNull);
      File(claudeTranscript(home, dir, 's')).createSync(recursive: true);
      expect(resumable(claude, home, dir, 's'), 's');
      expect(resumable(claude, home, dir, null), isNull);
      const codex = AgentSpec(id: 'codex', label: 'Codex', command: ['codex']);
      expect(resumable(codex, home, dir, 't'), 't');
    });
  });

  test("a snapshot puts back the modes its program turned on", () {
    // Claude's: the mouse's every move in SGR, bracketed paste, the
    // cursor's keys, its cursor hidden.
    expect(
      Tmux.modesOf(['0', '0', '1', '0', '1', '1', '1', '0']),
      '\x1b[?1000l\x1b[?1002l\x1b[?1003h\x1b[?1005l\x1b[?1006h'
      '\x1b[?2004h\x1b[?1h\x1b[?25l',
    );
  });

  test("an answer's words are joined as they come, once each", () {
    final feed = TalkFeed.held('c', const []);
    addTearDown(feed.dispose);
    feed.hear({
      'payload': {'id': 'm:0', 'at': 0, 'text': 'Hel'},
    });
    feed.hear({
      'payload': {'id': 'm:0', 'at': 0, 'text': 'Hel'},
    });
    feed.hear({
      'payload': {'id': 'm:0', 'at': 3, 'text': 'lo'},
    });
    // After a gap: left for the whole answer.
    feed.hear({
      'payload': {'id': 'm:0', 'at': 9, 'text': '!'},
    });
    expect(feed.pieces.value, {'m:0': 'Hello'});
  });

  test('an item keeps the time it was first heard', () {
    final feed = TalkFeed.held('c', [
      const ChatItem(id: 'old', seq: 0, kind: 'text', body: {'text': 'Hi'}),
    ]);
    addTearDown(feed.dispose);
    // From before chats kept times: none, even read again.
    expect(feed.items.single.at, isNull);
    feed.said('Go on', 'k');
    final heard = feed.items.last.at;
    expect(heard, isNotNull);
    // Its echo, without the server's stamp.
    feed.said('Go on', 'k');
    expect(feed.items.last.at, heard);
  });

  test("a begun chat's first message shows on its way only before it has "
      "said the user's words", () async {
    final fresh = TalkFeed.held('c', [
      const ChatItem(id: 'p1', seq: 0, kind: 'note', body: {'text': 'Begun'}),
    ]);
    addTearDown(fresh.dispose);
    await fresh.openingOnItsWay('Do it');
    expect([for (final i in fresh.items) i.text], ['Begun', 'Do it']);
    expect(TalkFeed.pending(fresh.items.last), isTrue);

    final talked = TalkFeed.held('c', [
      const ChatItem(id: 'u1', seq: 0, kind: 'user', body: {'text': 'Hi'}),
    ]);
    addTearDown(talked.dispose);
    await talked.openingOnItsWay('Do it');
    expect([for (final i in talked.items) i.text], ['Hi']);
  });

  test("a held chat's first message stands ahead until its worker says it", () {
    final feed = TalkFeed.held('c', const []);
    addTearDown(feed.dispose);
    const opening = 'u${Wire.openingKey}';
    List<String> texts() => [for (final i in feed.items) i.text];
    // Lines read from the queue before the first message is known.
    feed.said('One more', 'k');
    feed.opening('Do it', at: DateTime(2026, 12, 8));
    expect(texts(), ['Do it', 'One more']);
    expect(feed.items.every(TalkFeed.pending), isTrue);
    // Edited while held: shown anew in its place.
    feed.opening('Do it well');
    expect(texts(), ['Do it well', 'One more']);
    // Said by its worker under the same id: the server's takes its place.
    feed.hearItem({
      'id': opening,
      'seq': 0,
      'kind': 'user',
      'body': {'text': 'Do it well'},
    });
    expect(texts(), ['Do it well', 'One more']);
    expect(TalkFeed.pending(feed.items.first), isFalse);
    // No longer held: a late echo of the edit leaves it be.
    feed.opening('Something else');
    expect(texts(), ['Do it well', 'One more']);
  });

  testWidgets('opens at the latest page and holds it steady as history loads', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final agents = Agents.instance;
    final recent = Completer<void>.sync();
    final older = Completer<void>.sync();
    final rest = Completer<void>.sync();
    final reopen = Completer<void>.sync();
    final unavailable = Completer<void>.sync();
    final insert = Completer<void>.sync();
    final inserting = Completer<void>.sync();
    final requested = <Map<String, String>>[];
    final client = (await tester.runAsync(() async {
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: RealtimeClientOptions(
          transport: (_, _) => throw StateError('Realtime unavailable'),
        ),
        httpClient: MockClient((request) async {
          if (request.url.path == '/rest/v1/chat_in') {
            if (request.method == 'POST') {
              inserting.complete();
              await insert.future;
              return http.Response('', 500, request: request);
            }
            // Lines still waiting for a worker: none.
            return http.Response('[]', 200, request: request);
          }
          final query = request.url.queryParameters;
          requested.add(query);
          final cursor = query['seq'];
          final backfill = cursor != null;
          final first = requested.length == 1;
          final offline = requested.length >= 5;
          await (backfill
              ? cursor == 'lt.84'
                    ? older.future
                    : rest.future
              : first
              ? recent.future
              : offline
              ? unavailable.future
              : reopen.future);
          if (offline) return http.Response('', 400, request: request);
          final newest = backfill
              ? int.parse(cursor.substring(3)) - 1
              : first
              ? 99
              : 100;
          final oldest = max(0, newest - int.parse(query['limit']!) + 1);
          return http.Response(
            jsonEncode([
              for (var seq = newest; seq >= oldest; seq--)
                {
                  'id': 'item-$seq',
                  'seq': seq,
                  'kind': 'user',
                  'body': {'text': 'Message $seq'},
                },
            ]),
            200,
            request: request,
          );
        }),
      );
      await client.auth.recoverSession(
        jsonEncode({
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        }),
      );
      agents.clientForTest = client;
      return client;
    }))!;
    addTearDown(() async {
      agents.unread.set('history', 0);
      agents.clientForTest = null;
      await client.dispose();
    });

    Future<TalkFeed> open() async =>
        (await tester.runAsync(() async => agents.talk('history')))!;
    Future<void> show(TalkFeed feed) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            key: ObjectKey(feed),
            feed: feed,
            working: false,
            onAnswer: (_, _, _) {},
          ),
        ),
      ),
    );
    Future<void> deliver(Completer<void> page, bool Function() applied) async {
      page.complete();
      for (var i = 0; i < 100 && !applied(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(applied(), isTrue, reason: 'History requests: $requested');
    }

    final feed = await open();
    var firstClosed = false;
    addTearDown(() {
      if (!firstClosed) feed.dispose();
    });
    await show(feed);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // Both history and the outgoing row are still waiting on the server.
    late Future<void> sent;
    await tester.runAsync(() async {
      sent = expectLater(
        agents.line(feed.chat, 'Sent while opening', over: feed),
        throwsA(isA<PostgrestException>()),
      );
      await inserting.future;
    });
    try {
      await tester.pump();
      expect(feed.loaded, isFalse);
      expect(feed.items.single.text, 'Sent while opening');
      expect(find.text('Sent while opening').hitTestable(), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    } finally {
      await tester.runAsync(() async {
        insert.complete();
        await sent;
      });
    }
    await tester.pump();
    expect(find.text('Sent while opening'), findsNothing);

    await deliver(recent, () => feed.items.length == 16);
    await tester.pump();
    expect(requested.first['order'], 'seq.desc.nullsfirst');
    expect(requested.first['limit'], '16');
    expect(feed.items.first.seq, 84);
    final latest = find.text('Message 99').hitTestable();
    expect(latest, findsOneWidget);
    final openingPosition = tester.getTopLeft(latest);
    expect(find.text('Message 0'), findsNothing);

    // The short first page can already put the reader near the top. The
    // latest message is visible while that small prefetch is still pending.
    expect(requested, hasLength(2));
    expect(requested[1]['seq'], 'lt.84');
    expect(requested[1]['limit'], '30');
    expect(requested[1]['order'], 'seq.desc.nullsfirst');
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(scroll.position.minScrollExtent);
    await tester.pump();
    expect(requested, hasLength(2));
    final earliest = find.text('Message 84').hitTestable();
    expect(earliest, findsOneWidget);
    final earliestPosition = tester.getTopLeft(earliest);
    await deliver(older, () => feed.items.length == 46);
    await tester.pump();
    expect(feed.items.first.seq, 54);
    // What was read grows above what the reader is looking at.
    expect(tester.getTopLeft(earliest), earliestPosition);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(tester.getTopLeft(latest), openingPosition);

    scroll.position.jumpTo(scroll.position.minScrollExtent);
    await tester.pump();
    expect(requested[2]['seq'], 'lt.54');
    expect(requested[2]['limit'], '200');
    await deliver(rest, () => feed.items.length == 100);
    expect(feed.items.first.seq, 0);

    scroll.position.jumpTo(-300);
    await tester.pump();
    feed
      ..said('A new message', 'new')
      // Kept by the server; the next one not yet.
      ..queued('new');
    await tester.pump();
    expect(scroll.position.pixels, -300);
    expect(find.text('A new message').hitTestable(), findsNothing);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    feed.said('Another message', 'another');
    await tester.pump();
    expect(find.text('Another message').hitTestable(), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    feed.dispose();
    firstClosed = true;
    agents.unread.set('history', 1);
    final cached = await open();
    var cachedClosed = false;
    addTearDown(() {
      if (!cachedClosed) cached.dispose();
    });
    await show(cached);
    expect(latest, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('A new message').hitTestable(), findsOneWidget);
    // What waits on the server comes back with it, its clock on; what
    // was still being sent might yet fail, and is left to the server.
    expect(cached.items.length, 51);
    expect(cached.items.where(TalkFeed.pending).map((i) => i.text), [
      'A new message',
    ]);
    await deliver(reopen, () => !cached.loadingLatest);
    await tester.pump();
    expect(requested[3]['limit'], '30');
    expect(find.text('Message 100').hitTestable(), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    cached.dispose();
    cachedClosed = true;

    final offline = await open();
    addTearDown(offline.dispose);
    await show(offline);
    expect(find.text('Message 100').hitTestable(), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await deliver(unavailable, () => !offline.loadingLatest);
    await tester.pump();
    expect(find.text('Message 100').hitTestable(), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows pictures sent and received using private chat storage', (
    tester,
  ) async {
    final portrait = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABQAAAAoCAIAAABxU02MAAAAJElEQVR4nGMICW8gGzGMah7V'
      'PKp5VPOo5lHNo5pHNY9qJhcBAGZzpo4L92TVAAAAAElFTkSuQmCC',
    );
    final landscape = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
      'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
    );
    final requested = <String>[];
    final client = (await tester.runAsync(() async {
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          requested.add(request.url.path);
          expect(request.headers['authorization'], 'Bearer token');
          return http.Response.bytes(
            request.url.path.endsWith('/reply') ? landscape : portrait,
            200,
          );
        }),
      );
      addTearDown(client.dispose);
      await client.auth.recoverSession(
        jsonEncode({
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        }),
      );
      return client;
    }))!;
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 11, 7);
    final feed = TalkFeed.held('chat', [
      ChatItem(
        id: 'reply',
        seq: 2,
        kind: 'text',
        at: at,
        reaction: (emoji: null, version: 0),
        body: const {
          'text': 'Here it **is**',
          'files': [
            {'name': 'reply.png', 'mime': 'image/png', 'key': 'chat/reply'},
          ],
        },
      ),
      const ChatItem(
        id: 'legacy',
        seq: 1,
        kind: 'user',
        body: {
          'files': [
            {'name': 'old.png', 'mime': 'image/png'},
          ],
        },
      ),
    ], client: client);
    addTearDown(feed.dispose);
    feed.said(
      '',
      'upload',
      files: const [
        {'name': 'upload.png', 'mime': 'image/png', 'key': 'chat/upload'},
      ],
    );
    tester.view.physicalSize = const Size(411, 731);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messageActions = <String>[];
    final selected = <String>[];
    final view = TalkView(
      feed: feed,
      working: false,
      onAnswer: (_, _, _) {},
      onMessage: (item, _) => messageActions.add(item.id),
      onToggle: (item) => selected.add(item.id),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: view)));
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 100 && find.byType(Image).evaluate().length < 2;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(
      requested,
      unorderedEquals([
        '/storage/v1/object/chat-files/me/chat/reply',
        '/storage/v1/object/chat-files/me/chat/upload',
      ]),
    );
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.text('old.png'), findsOneWidget);
    Finder photo(String name) => find.byWidgetPredicate(
      (widget) => widget is Image && widget.semanticLabel == name,
    );
    final incoming = tester.getRect(photo('reply.png'));
    final outgoing = tester.getRect(photo('upload.png'));
    expect(incoming.width / incoming.height, closeTo(1.91, 0.01));
    expect(outgoing.width / outgoing.height, closeTo(0.75, 0.01));
    expect(incoming.left, lessThan(outgoing.left));
    final caption = find.text('Here it is', findRichText: true);
    expect(tester.getTopLeft(caption).dy, closeTo(incoming.bottom + 7, 0.1));
    final sentAt = feed.items.last.at!;
    final time = find.text(Dates.time(sentAt, h24: false));
    expect(
      time.evaluate().any(
        (element) => outgoing.contains(
          tester.getCenter(
            find.byElementPredicate((candidate) => candidate == element),
          ),
        ),
      ),
      isTrue,
    );
    await tester.longPress(photo('reply.png'));
    expect(selected, ['reply']);
    expect(messageActions, isEmpty);
    await tester.longPress(photo('upload.png'));
    expect(selected, ['reply']);
    expect(messageActions, ['uupload']);
    await tester.tap(photo('reply.png'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(messageActions, ['uupload']);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('reply.png'), findsOneWidget);
    final viewerCaption = find.descendant(
      of: find.byType(Dialog),
      matching: find.text('Here it is'),
    );
    expect(viewerCaption, findsOneWidget);
    final captionSpan =
        tester.widget<Text>(viewerCaption).textSpan! as TextSpan;
    expect(
      (captionSpan.children!.last as TextSpan).style!.fontWeight,
      FontWeight.w700,
    );
    await tester.tap(find.byType(InteractiveViewer));
    await tester.pump();
    expect(find.text('reply.png'), findsNothing);
    expect(viewerCaption, findsNothing);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byType(InteractiveViewer));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    // Built again, as when scrolled out and back, a photo already read is
    // drawn at its own size at once: nothing fetched, nothing shoved.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: view)));
    expect(tester.getRect(photo('reply.png')), incoming);
    expect(tester.getRect(photo('upload.png')), outgoing);
    expect(requested, hasLength(2));
  });

  testWidgets('chat history can scroll behind the composer and clear it', (
    tester,
  ) async {
    const overlap = 56.0;
    const composerKey = ValueKey('composer');
    final feed = TalkFeed.held('c', [
      for (var i = 0; i < 30; i++)
        ChatItem(id: 'm$i', seq: i, kind: 'user', body: {'text': 'Message $i'}),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: TalkOverlap(
                  height: overlap,
                  child: TalkView(
                    feed: feed,
                    working: false,
                    onAnswer: (_, _, _) {},
                  ),
                ),
              ),
              const SizedBox(key: composerKey, height: overlap),
            ],
          ),
        ),
      ),
    );

    final latest = find.text('Message 29');
    final composer = tester.getRect(find.byKey(composerKey));
    expect(tester.getBottomLeft(latest).dy, lessThan(composer.top));

    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final foot = scroll.position.maxScrollExtent;
    scroll.jumpTo(foot - 48);
    await tester.pump();
    expect(tester.getTopLeft(latest).dy, greaterThan(composer.top));
    expect(tester.getBottomLeft(latest).dy, lessThan(composer.bottom));

    scroll.jumpTo(foot);
    await tester.pump();
    expect(tester.getBottomLeft(latest).dy, lessThan(composer.top));
  });

  testWidgets('a chat just begun scrolls no higher than its first words', (
    tester,
  ) async {
    final feed = TalkFeed.held('c', const []);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      ),
    );
    // All that comes is live, below the boundary at the foot.
    void hear(int seq, String kind) => feed.hearItem({
      'id': 'i$seq',
      'seq': seq,
      'kind': kind,
      'body': {'text': 'Message $seq'},
    });
    hear(0, 'user');
    hear(1, 'text');
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    // What fits the screen stands at its foot and does not scroll.
    expect(scroll.position.minScrollExtent, scroll.position.maxScrollExtent);
    await tester.drag(find.text('Message 0'), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, scroll.position.maxScrollExtent);

    // Past a screen of it, the top stops at the first words.
    for (var seq = 2; seq < 40; seq++) {
      hear(seq, seq.isEven ? 'user' : 'text');
    }
    await tester.pumpAndSettle();
    expect(find.text('Message 39'), findsOneWidget);
    await tester.fling(find.text('Message 39'), const Offset(0, 4000), 4000);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, scroll.position.minScrollExtent);
    expect(tester.getTopLeft(find.text('Message 0')).dy, lessThan(80));
  });

  testWidgets('a chat says when its words were said', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 9, 5);
    final before = DateTime(now.year, now.month, now.day - 3, 14, 30);
    final feed = TalkFeed.held('c', [
      ChatItem(
        id: 'u1',
        seq: 0,
        kind: 'user',
        body: const {'text': 'Make it red'},
        at: before,
      ),
      ChatItem(
        id: 'm1',
        seq: 1,
        kind: 'text',
        body: const {'text': 'Looking.'},
        at: before,
      ),
      ChatItem(
        id: 't1',
        seq: 2,
        kind: 'tool',
        body: const {'name': 'Read', 'line': 'a.dart'},
        at: before,
      ),
      ChatItem(
        id: 'm2',
        seq: 3,
        kind: 'text',
        body: const {'text': 'Made it red.'},
        at: before.add(const Duration(minutes: 1)),
      ),
      ChatItem(
        id: 'event',
        seq: 4,
        kind: 'user',
        body: const {
          'text': 'Project event',
          'sender': {'title': 'Build', 'event': 'finished'},
        },
        at: before.add(const Duration(minutes: 2)),
      ),
      ChatItem(
        id: 'carry',
        seq: 5,
        kind: 'user',
        body: {'text': CarryOn.words},
        at: before.add(const Duration(minutes: 3)),
      ),
      ChatItem(
        id: 'u2',
        seq: 6,
        kind: 'user',
        body: const {'text': 'Thanks'},
        at: today,
      ),
      ChatItem(
        id: 'm3',
        seq: 7,
        kind: 'text',
        body: const {'text': 'On it'},
        at: today,
      ),
    ]);
    addTearDown(feed.dispose);
    Future<void> show({required bool working}) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(alwaysUse24HourFormat: true),
          child: Scaffold(
            body: TalkView(
              feed: feed,
              working: working,
              onAnswer: (_, _, _) {},
            ),
          ),
        ),
      ),
    );
    await show(working: true);
    // A pill where each day begins, as a messenger dates its messages;
    // the times then by themselves.
    expect(find.text(Dates.day(before)), findsOneWidget);
    expect(find.text(Dates.day(today)), findsOneWidget);
    // The user's words, and the agent's last answer to them, not the
    // one between its tools; the turn still going has none yet.
    expect(find.text('14:30'), findsOneWidget);
    expect(find.text('14:31'), findsOneWidget);
    expect(find.text('14:32'), findsOneWidget);
    expect(find.text('14:33'), findsNothing);
    expect(find.text('09:05'), findsOneWidget);
    // In the user's own bubble, with two ticks once the agent answered.
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Make it red'),
          matching: find.byWidgetPredicate(
            (w) => w is SurfaceBox && w.surface == Surface.bubble,
          ),
        ),
        matching: find.text('14:30'),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.done_all_rounded), findsNWidgets(2));
    await show(working: false);
    expect(find.text('09:05'), findsNWidgets(2));
  });

  testWidgets('outgoing stamps share the last line when there is room', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const messages = [
      'Hi',
      'First line here\n**Short**',
      'Full last line!',
      '# Heading\n\n- A bullet',
    ];
    final now = DateTime.now();
    final feed = TalkFeed.held('c', [
      for (final (i, message) in messages.indexed)
        ChatItem(
          id: 'm$i',
          seq: i,
          kind: 'user',
          body: {'text': message},
          at: DateTime(now.year, now.month, now.day, 14, i),
        ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(alwaysUse24HourFormat: true),
          child: Scaffold(
            body: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
          ),
        ),
      ),
    );
    Rect words(int i) =>
        tester.getRect(find.text(messages[i].replaceAll('**', '')));
    Rect time(int i) => tester.getRect(find.text('14:0$i'));
    expect(time(0).left, greaterThan(words(0).right));
    expect(time(0).center.dy, inInclusiveRange(words(0).top, words(0).bottom));
    expect(time(1).left, lessThan(words(1).right));
    expect(
      time(1).center.dy,
      inInclusiveRange(words(1).center.dy, words(1).bottom),
    );
    expect(time(2).top, greaterThanOrEqualTo(words(2).bottom));
    expect(time(2).right, greaterThan(words(2).center.dx));
    expect(words(2).height, words(0).height);
    expect(find.text('Heading'), findsOneWidget);
    expect(find.text('•'), findsOneWidget);
    expect(
      time(3).top,
      greaterThan(tester.getBottomLeft(find.text('A bullet')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('only the blue arc turns while the chat is working', (
    tester,
  ) async {
    final feed = TalkFeed.held('pulse', [
      const ChatItem(id: 'u', seq: 0, kind: 'user', body: {'text': 'Look'}),
    ]);
    addTearDown(feed.dispose);
    Future<void> show({
      bool working = true,
      bool reduce = false,
      bool visible = true,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: TickerMode(
            enabled: visible,
            child: Scaffold(
              body: TalkView(
                feed: feed,
                working: working,
                onAnswer: (_, _, _) {},
              ),
            ),
          ),
        ),
      ),
    );

    final orbit = find.byType(ChatWorkingOrbit);
    final paint = find.descendant(
      of: orbit,
      matching: find.byType(CustomPaint),
    );
    const blue = Color(0xFF8FC2FF);
    void arc(double rotation) => expect(
      paint,
      paints
        ..circle(
          radius: 6,
          color: blue.withValues(alpha: .21),
          style: PaintingStyle.stroke,
        )
        ..arc(
          rect: const Rect.fromLTWH(1, 1, 12, 12),
          startAngle: -5 * pi / 6 + rotation,
          sweepAngle: 3 * pi / 4,
          useCenter: false,
          color: blue,
          style: PaintingStyle.stroke,
          strokeCap: StrokeCap.round,
          strokeWidth: 2,
        ),
    );

    await show();
    await tester.pump();
    arc(0);
    expect(tester.getSize(orbit), const Size.square(14));
    final label = tester.getRect(find.text('Working'));
    await tester.pump(const Duration(milliseconds: 640));
    arc(pi);
    expect(tester.getRect(find.text('Working')), label);
    await tester.pump(const Duration(milliseconds: 760));
    arc(2 * pi);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 640));
    arc(pi);

    await show(reduce: true);
    arc(0);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.binding.transientCallbackCount, 0);
    await show();
    await tester.pump(const Duration(milliseconds: 640));
    arc(pi);
    await show(visible: false);
    arc(0);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.binding.transientCallbackCount, 0);

    await show();
    feed.pieces.value = {'reply': 'Here'};
    await tester.pump(const Duration(seconds: 3));
    expect(orbit, findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    feed.pieces.value = const {};
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 640));
    arc(pi);
    await show(working: false);
    expect(orbit, findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('a chat folds its runs of tools and marks what is new', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'chatSeen.c': 1});
    final at = DateTime.now();
    ChatItem tool(String id, int seq, String name, {bool done = true}) =>
        ChatItem(
          id: id,
          seq: seq,
          kind: 'tool',
          body: {'name': name, 'line': '$id.dart', 'done': done},
          at: at,
        );
    ChatItem said(String id, int seq, String kind, String text) =>
        ChatItem(id: id, seq: seq, kind: kind, body: {'text': text}, at: at);
    final feed = TalkFeed.held('c', [
      said('u1', 0, 'user', 'Look'),
      said('m1', 1, 'text', 'Looking.'),
      tool('r1', 2, 'Read'),
      tool('r2', 3, 'Read'),
      tool('e1', 4, 'Edit'),
      said('m2', 5, 'text', 'Done:\n\n```dart\nred();\n```'),
      said('u2', 6, 'user', 'And blue'),
      tool('r3', 7, 'Read'),
      tool('b1', 8, 'Bash', done: false),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            feed: feed,
            working: true,
            onAnswer: (_, _, _) {},
            unread: ChatUnread(() {})..set('c', 1),
          ),
        ),
      ),
    );
    // Where it was read through, then where it opens.
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
    // Three tools done: one line, folded, saying which.
    final header = find.text('Ran 3 tools');
    final headerTop = tester.getTopLeft(header).dy;
    expect(find.text('Read ×2 · Edit'), findsOneWidget);
    expect(find.text('r1.dart'), findsNothing);
    await tester.tap(header);
    await tester.pump();
    expect(tester.getTopLeft(header).dy, closeTo(headerTop, 0.01));
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getTopLeft(header).dy, closeTo(headerTop, 0.01));
    expect(find.text('r1.dart'), findsOneWidget);
    expect(find.text('e1.dart'), findsOneWidget);
    // The run under way is open while it goes.
    expect(find.text('Running 2 tools'), findsOneWidget);
    // A code block names its language.
    expect(find.text('dart'), findsOneWidget);
    // Read up to the first answer when last left: one answer came since.
    expect(find.text('1 new since you left'), findsOneWidget);
    // The expanded run can push later rows below the viewport.
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(find.text('b1.dart').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    final orbits = tester.widgetList<ChatWorkingOrbit>(
      find.byType(ChatWorkingOrbit),
    );
    expect(orbits, hasLength(3));
    expect(orbits.map((orbit) => orbit.pulse).toSet(), hasLength(1));
    expect(find.text('Working'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('chatSeen.c'), 8);
  });

  testWidgets('a long tool run folds without leaving a gap below', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final feed = TalkFeed.held('c', [
      for (var i = 0; i < 10; i++)
        ChatItem(id: 'u$i', seq: i, kind: 'user', body: {'text': 'Prompt $i'}),
      for (var i = 0; i < 80; i++)
        ChatItem(
          id: 'tool$i',
          seq: 10 + i,
          kind: 'tool',
          body: {
            'name': 'Shell',
            'line': 'Command $i',
            'output': 'Output $i',
            'done': true,
          },
        ),
      const ChatItem(
        id: 'reply',
        seq: 90,
        kind: 'text',
        body: {'text': 'Finished.'},
      ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      ),
    );

    final header = find.text('Ran 80 tools');
    final top = tester.getTopLeft(header).dy;
    final prompt = find.text('Prompt 9');
    final promptTop = tester.getTopLeft(prompt).dy;
    final reply = find.text('Finished.');
    final foldedReplyTop = tester.getTopLeft(reply).dy;
    await tester.tap(header);
    await tester.pump();

    expect(tester.getTopLeft(header).dy, closeTo(top, 0.01));
    expect(tester.getTopLeft(prompt).dy, closeTo(promptTop, 0.01));
    expect(tester.getTopLeft(reply).dy, closeTo(foldedReplyTop, 0.01));
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.getTopLeft(header).dy, closeTo(top, 0.01));
    expect(find.text('Command 79'), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header).dy, closeTo(top, 0.01));
    final command = find.text('Command 0').hitTestable();
    expect(tester.getTopLeft(command).dy, greaterThan(top));
    expect(find.text('Command 79').hitTestable(), findsNothing);

    final commandTop = tester.getTopLeft(command).dy;
    await tester.tap(command);
    await tester.pump();
    expect(tester.getTopLeft(command).dy, closeTo(commandTop, 0.01));
    expect(
      tester.getTopLeft(find.text('Output 0')).dy,
      greaterThan(commandTop),
    );

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
    await tester.pumpAndSettle();
    final scrolledTop = tester.getTopLeft(header.hitTestable()).dy;
    expect(scrolledTop, lessThan(top - 100));
    await tester.tap(header);
    await tester.pump();
    expect(tester.getTopLeft(header).dy, closeTo(scrolledTop, 0.01));
    expect(find.text('Command 0'), findsOneWidget);
    expect(find.text('Command 0').hitTestable(), findsNothing);

    // Once the last reply reaches its usual position, the header must
    // move down with the remaining rows instead of leaving a gap below.
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getTopLeft(reply).dy, closeTo(foldedReplyTop, 0.01));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header).dy, closeTo(top, 0.01));
    expect(tester.getTopLeft(reply).dy, closeTo(foldedReplyTop, 0.01));
    expect(find.text('Command 0'), findsNothing);
  });

  for (final reducedMotion in [false, true]) {
    testWidgets(
      'a short tool run toggles with reduced motion ${reducedMotion ? 'on' : 'off'}',
      (tester) async {
        final feed = TalkFeed.held('c', [
          for (var i = 0; i < 3; i++)
            ChatItem(
              id: 'tool$i',
              seq: i,
              kind: 'tool',
              body: {'name': 'Shell', 'line': 'Command $i', 'done': true},
            ),
          const ChatItem(
            id: 'reply',
            seq: 3,
            kind: 'text',
            body: {'text': 'Finished.'},
          ),
          for (var i = 4; i < 10; i++)
            ChatItem(
              id: 'm$i',
              seq: i,
              kind: 'text',
              body: {'text': 'Next $i'},
            ),
        ]);
        addTearDown(feed.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reducedMotion),
              child: Scaffold(
                body: TalkView(
                  feed: feed,
                  working: false,
                  onAnswer: (_, _, _) {},
                ),
              ),
            ),
          ),
        );
        final header = find.text('Ran 3 tools');
        final headerTop = tester.getTopLeft(header).dy;
        final reply = find.text('Finished.');
        double replyTop() => tester.getTopLeft(reply).dy;
        final folded = replyTop();
        await tester.tap(header);
        await tester.pump();
        if (!reducedMotion) {
          expect(replyTop(), closeTo(folded, 0.01));
          await tester.pump(const Duration(milliseconds: 40));
          expect(replyTop(), greaterThan(folded));
          final opening = replyTop();
          await tester.tap(header);
          await tester.pump();
          expect(replyTop(), closeTo(opening, 0.01));
          await tester.pump(const Duration(milliseconds: 40));
          expect(replyTop(), inExclusiveRange(folded, opening));
          await tester.pumpAndSettle();
          expect(replyTop(), closeTo(folded, 0.01));
          await tester.tap(header);
          await tester.pumpAndSettle();
        }
        expect(tester.getTopLeft(header).dy, closeTo(headerTop, 0.01));
        expect(find.text('Command 2').hitTestable(), findsOneWidget);
        expect(replyTop(), greaterThan(folded));
        final scroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
        expect(tester.getTopLeft(header).dy, lessThan(headerTop));
        await tester.tap(header);
        await tester.pump();
        if (!reducedMotion) await tester.pumpAndSettle();
        expect(replyTop(), closeTo(folded, 0.01));
        expect(tester.getTopLeft(header).dy, closeTo(headerTop, 0.01));
      },
    );
  }

  group('unread', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    ChatItem said(int seq, {String kind = 'text', bool oversized = false}) =>
        ChatItem(
          id: 'm$seq',
          seq: seq,
          kind: kind,
          // Tall enough that a few fill the screen.
          body: {
            'text': oversized
                ? 'x' * (512 * 1024)
                : 'Message $seq\n\nline\n\nline\n\nline',
          },
          at: DateTime(2026, 12, 8, 9),
        );

    Future<ChatUnread> open(
      WidgetTester tester,
      TalkFeed feed, {
      required int unread,
      ChatUnread? counts,
      bool firstFrameOnly = false,
    }) async {
      tester.view.physicalSize = const Size(390, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      counts ??= ChatUnread(() {})..set(feed.chat, unread);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: S.supported,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: Scaffold(
            body: TalkView(
              feed: feed,
              working: false,
              onAnswer: (_, _, _) {},
              unread: counts,
            ),
          ),
        ),
      );
      if (firstFrameOnly) return counts;
      if (feed.loadingLatest) {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
      return counts;
    }

    testWidgets(
      'a cached chat streams while loading and opens on a continuous page',
      (tester) async {
        const chat = 'cached-stream';
        SharedPreferences.setMockInitialValues({ChatUnread.seenKey(chat): 55});
        final newest = Completer<void>.sync();
        final older = Completer<void>.sync();
        var olderRequested = false;
        var reopening = false;
        late TalkFeed feed;
        await tester.runAsync(() async {
          final client = SupabaseClient(
            'https://cache.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            realtimeClientOptions: RealtimeClientOptions(
              transport: (_, _) => throw StateError('Realtime unavailable'),
            ),
            httpClient: MockClient((request) async {
              final query = request.url.queryParameters;
              final cursor = query['seq'];
              final last = cursor == null
                  ? (reopening ? 90 : 50)
                  : int.parse(cursor.substring(3)) - 1;
              if (request.url.path.endsWith('/chat_items') && reopening) {
                if (cursor == null) {
                  await newest.future;
                } else {
                  olderRequested = true;
                  await older.future;
                }
              }
              return http.Response(
                jsonEncode([
                  if (request.url.path.endsWith('/chat_items'))
                    for (
                      var seq = last;
                      seq > max(0, last - int.parse(query['limit']!));
                      seq--
                    )
                      {
                        'id': 'm$seq',
                        'seq': seq,
                        'kind': 'text',
                        'body': seq == 90
                            ? {'text': 'Streaming reply finished'}
                            : said(seq).body,
                        'at': said(seq).at!.toIso8601String(),
                      },
                ]),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }),
          );
          addTearDown(client.dispose);
          await client.auth.recoverSession(
            jsonEncode({
              'access_token': 'token',
              'token_type': 'bearer',
              'user': {'id': 'me'},
            }),
          );
          TalkFeed start() => TalkFeed(
            client,
            chat,
            client.channel('chat:$chat'),
            () {},
            photoReady: () async {},
            hasUnread: reopening,
          );
          final first = start();
          try {
            await first.readBack(pages: 0);
            expect(first.items.last.seq, 50);
          } finally {
            first.dispose();
          }
          reopening = true;
          feed = start();
          addTearDown(() {
            feed.dispose();
            if (!newest.isCompleted) newest.complete();
            if (!older.isCompleted) older.complete();
          });
        });

        await open(tester, feed, unread: 35);
        expect(feed.openedFromCache, isTrue);
        expect(feed.itemsWhileOpening, isEmpty);
        // The snapshot ends before the read marker. Don't flash its tail.
        expect(find.textContaining('Message 50'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        feed.hear({'id': 'm90', 'at': 0, 'text': 'Streaming reply'});
        await tester.pump();
        expect(feed.itemsWhileOpening, isEmpty);
        expect(
          find.textContaining('Streaming reply').hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        newest.complete();
        for (var i = 0; i < 100 && !olderRequested; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
        expect(olderRequested, isTrue);
        expect(feed.loadingLatest, isFalse);
        expect(feed.reaches(seq: 55), isFalse);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('new since you left'), findsNothing);
        expect(find.textContaining('Message 89'), findsNothing);
        expect(
          find.textContaining('Streaming reply finished').hitTestable(),
          findsOneWidget,
        );
        feed.said('Sent while finding unread history', 'during-backfill');
        await tester.pump();
        expect(
          find.text('Sent while finding unread history').hitTestable(),
          findsOneWidget,
        );

        older.complete();
        final firstUnread = find.textContaining('Message 56').hitTestable();
        for (var i = 0; i < 100 && firstUnread.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
        expect(feed.reaches(seq: 55), isTrue);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final openingPosition = tester.getTopLeft(firstUnread);
        expect(find.text('35 new since you left'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(firstUnread), openingPosition);
        expect(feed.pieces.value, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    for (final scenario in [
      (
        name: 'uses the saved marker',
        start: 0,
        cached: 39,
        fail: false,
        retry: false,
        large: null,
      ),
      (
        name: 'finds the marker beyond the latest 50 rows and holds a scroll',
        start: 0,
        cached: 119,
        fail: false,
        retry: false,
        large: null,
      ),
      (
        name: 'keeps large messages and preserves the saved marker on exit',
        start: 0,
        cached: 39,
        fail: false,
        retry: false,
        large: 11,
      ),
      (
        name: 'reconciles an incomplete cache',
        start: 20,
        cached: 39,
        fail: false,
        retry: false,
        large: null,
      ),
      (
        name: 'keeps the saved marker on exit after older history fails',
        start: 20,
        cached: 39,
        fail: true,
        retry: false,
        large: null,
      ),
      (
        name: 'places again when a later page reaches the saved marker',
        start: 20,
        cached: 39,
        fail: true,
        retry: true,
        large: null,
      ),
    ]) {
      testWidgets(
        'with the unread-count request still pending, reopening cached chat history ${scenario.name}',
        (tester) async {
          const chat = 'cold';
          final seenKey = ChatUnread.seenKey(chat);
          SharedPreferences.setMockInitialValues({seenKey: 9});
          final countRequested = Completer<void>.sync();
          final countReply = Completer<void>.sync();
          final historyReply = Completer<void>.sync();
          final counts = ChatUnread();
          final cached = scenario.cached;
          final latest = scenario.fail ? 69 : cached + 5;
          var olderUnavailable = scenario.fail;
          var olderRequests = 0;
          late Future<void> counting;
          late TalkFeed feed;
          await tester.runAsync(() async {
            final root = await Directory.systemTemp.createTemp(
              'caldo-cold-unread',
            );
            final disk = WidgetChatCache(root.path);
            final client = SupabaseClient(
              'https://cache.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
              ),
              httpClient: MockClient((request) async {
                final List<Object> rows;
                switch (request.url.pathSegments.last) {
                  case 'chat_unread_counts':
                    countRequested.complete();
                    await countReply.future;
                    rows = [
                      {'chat_id': chat, 'unread': latest - 9},
                    ];
                  case 'chat_items':
                    await historyReply.future;
                    final query = request.url.queryParameters;
                    final cursor = query['seq'];
                    final older = cursor?.startsWith('lt.') == true;
                    if (older) {
                      olderRequests++;
                      if (olderUnavailable) {
                        return http.Response(
                          '{"message":"Older history unavailable"}',
                          400,
                          request: request,
                        );
                      }
                    }
                    final newest = older
                        ? int.parse(cursor!.substring(3)) - 1
                        : latest;
                    final oldest = max(
                      0,
                      newest - int.parse(query['limit']!) + 1,
                    );
                    rows = [
                      for (var i = newest; i >= oldest; i--)
                        {
                          'id': 'm$i',
                          'seq': i,
                          'kind': 'text',
                          'body': said(i).body,
                          'at': said(i).at!.toIso8601String(),
                        },
                    ];
                  default:
                    rows = [];
                }
                return http.Response(
                  jsonEncode(rows),
                  200,
                  headers: {'content-type': 'application/json'},
                  request: request,
                );
              }),
            );
            await client.auth.recoverSession(
              jsonEncode({
                'access_token': 'token',
                'token_type': 'bearer',
                'user': {'id': 'me'},
              }),
            );
            final owner = chatCacheOwner(client)!;
            await disk.rememberItems(owner, chat, [
              for (var i = scenario.start; i <= cached; i++)
                said(i, oversized: i == scenario.large),
            ]);
            counting = counts.update(client, [
              Chat(
                id: chat,
                agent: 'claude',
                state: ChatState.idle,
                updatedAt: DateTime.utc(2026, 12, 8, 9),
              ),
            ]);
            await countRequested.future.timeout(const Duration(seconds: 5));
            feed = TalkFeed(
              client,
              chat,
              client.channel('chat:$chat'),
              () {},
              photoReady: () async {},
              disk: disk,
            );
            addTearDown(() async {
              feed.dispose();
              if (!historyReply.isCompleted) historyReply.complete();
              countReply.complete();
              await counting;
              await client.dispose();
              await disk.close();
              await root.delete(recursive: true);
            });
            await feed.cacheReady;
          });

          expect(counts.unreadOf(chat), 0);
          expect(feed.openedFromCache, isTrue);
          await open(tester, feed, unread: 0, counts: counts);
          final firstUnread = find.textContaining('Message 10').hitTestable();
          final tail = find.textContaining('Message $cached');
          expect(tail, findsNothing);
          for (
            var i = 0;
            i < 30 && cached > 50 && feed.items.first.seq > 9;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump();
            expect(tail, findsNothing);
          }
          if (scenario.start == 0) {
            expect(find.byType(CircularProgressIndicator), findsNothing);
            expect(
              find.text('${cached - 9} new since you left'),
              findsOneWidget,
            );
            expect(firstUnread, findsOneWidget);
          } else {
            expect(find.byType(CircularProgressIndicator), findsOneWidget);
            expect(find.textContaining('new since you left'), findsNothing);
          }
          if (scenario.large case final large?) {
            expect(feed.items.map((item) => item.seq), contains(large));
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getInt('$seenKey.${counts.owner}'), 9);
          if (scenario.large != null) return;

          // On a warm reopen the badge and marker are already available.
          // Check the very first frame before the route has time to settle.
          counts.set(chat, latest - 9);
          await open(
            tester,
            feed,
            unread: latest - 9,
            counts: counts,
            firstFrameOnly: true,
          );
          expect(tail, findsNothing);
          if (scenario.start == 0) expect(firstUnread, findsOneWidget);
          await tester.pump();
          if (cached > 50) {
            final position = tester
                .state<ScrollableState>(find.byType(Scrollable).first)
                .position;
            position.jumpTo(position.pixels + 48);
            await tester.pump();
          }
          final beforeRefresh = scenario.start == 0
              ? tester.getTopLeft(firstUnread)
              : null;
          await tester.runAsync(() async {
            historyReply.complete();
            await feed.readBack(pages: 0);
          });
          await tester.pumpAndSettle();
          expect(find.byType(CircularProgressIndicator), findsNothing);
          if (scenario.fail) {
            // Let the bounded read-back attempt finish while older pages fail.
            for (var i = 0; i < 20 && olderRequests < 5; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)),
              );
              await tester.pumpAndSettle();
            }
            expect(olderRequests, greaterThanOrEqualTo(5));
            expect(feed.reaches(), isTrue);
            expect(feed.reaches(seq: 9), isFalse);
            expect(find.textContaining('Message 10'), findsNothing);
            if (!scenario.retry) {
              await tester.pumpWidget(const SizedBox());
              await tester.pump();
              expect(prefs.getInt('$seenKey.${counts.owner}'), 9);
              return;
            }

            olderUnavailable = false;
            feed.wantOlder();
            for (var i = 0; i < 20 && !feed.reaches(seq: 9); i++) {
              await tester.pumpAndSettle();
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)),
              );
            }
            expect(feed.reaches(seq: 9), isTrue);
            await tester.pumpAndSettle();
          }
          for (var i = 0; i < 20 && !feed.reaches(seq: 9); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pumpAndSettle();
          }
          expect(find.text('${latest - 9} new since you left'), findsOneWidget);
          expect(find.textContaining('Message 10'), findsOneWidget);
          if (beforeRefresh != null) {
            expect(tester.getTopLeft(firstUnread), beforeRefresh);
          }
          expect(
            find.textContaining('Message $latest').hitTestable(),
            findsNothing,
          );
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
          expect(
            prefs.getInt('$seenKey.${counts.owner}'),
            inInclusiveRange(10, 20),
          );
        },
      );
    }

    testWidgets('a visible conversation shares only the items in view', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final writes = <int>[];
      late SupabaseClient client;
      await tester.runAsync(() async {
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map;
            if (body['p_reads'] case final List reads) {
              for (final read in reads) {
                writes.add(read['seq'] as int);
              }
              return http.Response(
                jsonEncode({
                  'since': body['p_since'],
                  'reads': {if (writes.isNotEmpty) 'c': writes.last},
                }),
                200,
                request: request,
              );
            }
            final anchor = (body['p_anchors'] as List).single as Map;
            return http.Response(
              jsonEncode([
                {'chat_id': 'c', 'unread': 39 - (anchor['after_seq'] as int)},
              ]),
              200,
              request: request,
            );
          }),
        );
        addTearDown(client.dispose);
        await client.auth.recoverSession(
          jsonEncode({
            'access_token': 'token',
            'token_type': 'bearer',
            'user': {'id': 'me'},
          }),
        );
      });
      final counts = ChatUnread();
      Chat row(int seq) => Chat(
        id: 'c',
        agent: 'claude',
        state: ChatState.finished,
        updatedAt: DateTime.utc(2026, 12, 8),
        readSeq: seq,
      );
      await tester.runAsync(() => counts.update(client, [row(9)]));
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 30, counts: counts);
      final first = find.textContaining('Message 10');
      final top = tester.getTopLeft(first);
      await tester.pump(const Duration(milliseconds: 600));
      expect(writes.single, inInclusiveRange(10, 20));
      expect(find.text('${39 - writes.single}'), findsOneWidget);

      // Reading the rest on another device clears the jump badge in place.
      await tester.runAsync(() => counts.update(client, [row(39)]));
      await tester.pump();
      expect(tester.getTopLeft(first), top);
      expect(find.text('${39 - writes.single}'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(counts.of('c'), 0);
      expect(writes, hasLength(1));
    });

    testWidgets('a chat opens at its first unread message', (tester) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 9});
      final feed = TalkFeed.held('c', [
        for (var i = 0; i < 40; i++) said(i, kind: i == 9 ? 'user' : 'text'),
      ]);
      addTearDown(feed.dispose);
      final counts = await open(tester, feed, unread: 30);
      // The line over what is new at the top, the first unread under it;
      // the latest far below, not in view.
      final line = find.text('30 new since you left');
      expect(line, findsOneWidget);
      expect(tester.getTopLeft(line).dy, lessThan(60));
      expect(find.textContaining('Message 10'), findsOneWidget);
      expect(find.textContaining('Message 39'), findsNothing);
      // Left at once: what was in view is read, the rest is not.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      final through = prefs.getInt('chatSeen.c')!;
      expect(through, inInclusiveRange(10, 20));
      expect(counts.of('c'), 39 - through);
    });

    testWidgets('opened at its first unread, it scrolls no higher than its '
        'first words', (tester) async {
      // One item read above what is new: little to scroll up to.
      SharedPreferences.setMockInitialValues({'chatSeen.c': 0});
      final feed = TalkFeed.held('c', [
        for (var i = 0; i < 40; i++) said(i, kind: i == 0 ? 'user' : 'text'),
      ]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 39);
      final line = find.text('39 new since you left');
      expect(tester.getTopLeft(line).dy, lessThan(60));
      await tester.fling(line, const Offset(0, 4000), 4000);
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      expect(scroll.position.pixels, scroll.position.minScrollExtent);
      expect(
        tester.getTopLeft(find.textContaining('Message 0')).dy,
        lessThan(80),
      );
    });

    testWidgets('a chat whose unread fits opens at its foot', (tester) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 37});
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      final counts = await open(tester, feed, unread: 2);
      expect(find.textContaining('Message 39'), findsOneWidget);
      expect(find.text('2 new since you left'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('chatSeen.c'), 39);
      expect(counts.of('c'), 0);
    });

    testWidgets('the button down goes once the foot is reached', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 9});
      final feed = TalkFeed.held('c', [
        for (var i = 0; i < 40; i++) said(i, kind: i == 9 ? 'user' : 'text'),
      ]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 30);
      final down = find.byTooltip('Go to the latest');
      expect(down, findsOneWidget);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      // Lay out the messages near the foot before using the sliver's
      // measured extent. Its initial estimate includes the unread header.
      position.jumpTo(position.maxScrollExtent - 800);
      await tester.pumpAndSettle();
      // Near the foot, the last message is still unread.
      position.jumpTo(position.maxScrollExtent - 290);
      await tester.pumpAndSettle();
      expect(find.text('Message 39').hitTestable(), findsNothing);
      expect(down, findsOneWidget);
      // At the foot, everything read: no button.
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(down, findsNothing);

      // Taken down by the button from far up, it lands on the foot itself,
      // however tall the items laid out on the way turned out.
      position.jumpTo(position.minScrollExtent);
      await tester.pumpAndSettle();
      final start = position.pixels;
      final screen = position.viewportDimension;
      expect(position.extentAfter, greaterThan(2 * screen));
      await tester.tap(down);
      await tester.pump();
      expect(position.pixels, start);
      await tester.pump(const Duration(milliseconds: 32));
      expect(position.pixels, greaterThan(start));
      expect(position.pixels, lessThan(start + screen));
      await tester.pumpAndSettle();
      expect(position.pixels, position.maxScrollExtent);
      expect(down, findsNothing);
    });

    testWidgets('the button down follows a growing reply in one glide', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 39});
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 0);
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final end = position.maxScrollExtent;
      position.jumpTo(end - position.viewportDimension);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Go to the latest'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect(position.pixels, lessThan(end));
      feed.pieces.value = {'reply': 'More words\n\n' * 8};
      await tester.pump();
      expect(position.maxScrollExtent, greaterThan(end));
      await tester.pump(const Duration(milliseconds: 240));
      expect(position.pixels, position.maxScrollExtent);
    });

    testWidgets('a drag takes over the glide to the latest message', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 9});
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 30);
      final down = find.byTooltip('Go to the latest');
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      await tester.tap(down);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      final beforeDrag = position.pixels;
      await tester.drag(find.byType(TalkView), const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(beforeDrag));
      expect(down, findsOneWidget);
    });

    testWidgets('the button down respects reduced motion', (tester) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      SharedPreferences.setMockInitialValues({'chatSeen.c': 9});
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 30);
      await tester.tap(find.byTooltip('Go to the latest'));
      await tester.pump();
      expect(find.textContaining('Message 39').hitTestable(), findsOneWidget);
    });

    testWidgets('a chat with nothing unread opens at its foot', (tester) async {
      SharedPreferences.setMockInitialValues({'chatSeen.c': 39});
      final feed = TalkFeed.held('c', [for (var i = 0; i < 40; i++) said(i)]);
      addTearDown(feed.dispose);
      await open(tester, feed, unread: 0);
      expect(find.textContaining('Message 39'), findsOneWidget);
      expect(find.textContaining('new since you left'), findsNothing);
    });

    test('a count the server refuses is not asked for again at once', () async {
      SharedPreferences.setMockInitialValues({});
      var asked = 0;
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          asked++;
          return http.Response('', 500, request: request);
        }),
      );
      addTearDown(client.dispose);
      final counts = ChatUnread(() {});
      final chat = Chat(
        id: 'a',
        agent: 'claude',
        state: ChatState.ended,
        updatedAt: DateTime.utc(2026, 12, 8, 9),
      );
      await counts.update(client, [chat]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(asked, 1);
      expect(counts.of('a'), 0);
      // The list read again: asked again.
      await counts.update(client, [chat], live: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(asked, 2);
    });

    test('counts are asked for only of chats changed since', () async {
      SharedPreferences.setMockInitialValues({
        'chatSeen.a': 4,
        'chatSeenSince': '2026-12-01T00:00:00.000Z',
      });
      final asked = <Map<String, dynamic>>[];
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/rest/v1/rpc/chat_unread_counts');
          final anchors =
              ((jsonDecode(request.body) as Map)['p_anchors'] as List)
                  .cast<Map<String, dynamic>>();
          asked.addAll(anchors);
          return http.Response(
            jsonEncode([
              for (final anchor in anchors)
                {
                  'chat_id': anchor['chat_id'],
                  'unread': anchor['chat_id'] == 'a' ? 3 : 1,
                },
            ]),
            200,
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      var heard = 0;
      final counts = ChatUnread(() => heard++);
      Chat chat(String id, DateTime at, [ChatState state = ChatState.ended]) =>
          Chat(id: id, agent: 'claude', state: state, updatedAt: at);
      final at = DateTime.utc(2026, 12, 8, 9);
      await counts.update(client, [chat('a', at), chat('b', at)]);
      expect(counts.of('a'), 3);
      expect(counts.of('b'), 1);
      // The list told once what is under way is done.
      expect(heard, 0);
      await Future<void>.delayed(Duration.zero);
      expect(heard, 1);
      // Read through an item where kept; else since counting began.
      final a = asked.firstWhere((q) => q['chat_id'] == 'a');
      expect(a['after_seq'], 4);
      final b = asked.firstWhere((q) => q['chat_id'] == 'b');
      expect(b['after_at'], '2026-12-01T00:00:00.000Z');

      // Nothing changed: nothing asked; one changed: it alone; a running
      // one on each read of the list.
      asked.clear();
      await counts.update(client, [chat('a', at), chat('b', at)]);
      expect(asked, isEmpty);
      final later = at.add(const Duration(minutes: 1));
      await counts.update(client, [
        chat('a', later),
        chat('b', at, ChatState.running),
      ]);
      expect(asked.map((q) => q['chat_id']), ['a']);
      asked.clear();
      await counts.update(client, [
        chat('a', later),
        chat('b', at, ChatState.running),
      ], live: true);
      expect(asked.map((q) => q['chat_id']), ['b']);

      // Read in its conversation: its count and place kept at once.
      await counts.read('a', 9, left: 1);
      expect(counts.of('a'), 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('chatSeen.a'), 9);
      // And kept for the list's next opening.
      final again = ChatUnread(() {});
      asked.clear();
      await again.update(client, [chat('a', later), chat('b', at)]);
      expect(again.of('a'), 1);
      expect(asked, isEmpty);
    });
  });

  testWidgets('a chat shows where its subchats were begun', (tester) async {
    final now = DateTime.now();
    DateTime at(int minute) =>
        DateTime(now.year, now.month, now.day, 9, minute);
    // The server's time of a chat's beginning is read with it.
    final chat = Chat.fromJson({
      'id': 's',
      'agent': 'claude',
      'updated_at': at(9).toUtc().toIso8601String(),
      'created_at': at(4).toUtc().toIso8601String(),
    });
    expect(chat.createdAt, at(4));
    ChatItem item(String id, int seq, String kind, int minute) => ChatItem(
      id: id,
      seq: seq,
      kind: kind,
      body: kind == 'tool'
          ? {'name': 'Read', 'line': '$id.dart', 'done': true}
          : {'text': id},
      at: at(minute),
    );
    final feed = TalkFeed.held('c', [
      item('Look', 0, 'user', 1),
      item('t1', 1, 'tool', 2),
      item('t2', 2, 'tool', 3),
      item('t3', 3, 'tool', 5),
      item('Found it.', 4, 'text', 6),
    ]);
    addTearDown(feed.dispose);
    TalkMark mark(String id, int minute) =>
        (id: id, at: at(minute), line: Text('begun $id'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            feed: feed,
            working: false,
            onAnswer: (_, _, _) {},
            marks: [mark('late', 8), mark('mid', 4), mark('first', 1)],
          ),
        ),
      ),
    );
    await tester.pump();
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    // Each where it was begun: inside a folded run, above its head; after
    // everything said, at the foot.
    expect(top('begun first'), lessThan(top('Ran 3 tools')));
    expect(top('Look'), lessThan(top('begun first')));
    expect(top('begun mid'), lessThan(top('Ran 3 tools')));
    expect(top('begun late'), greaterThan(top('Found it.')));
    // Opened, the run shows it between the tools it came between.
    await tester.tap(find.text('Ran 3 tools'));
    await tester.pumpAndSettle();
    expect(top('t2.dart'), lessThan(top('begun mid')));
    expect(top('begun mid'), lessThan(top('t3.dart')));
  });

  testWidgets('edits appear only on the original message', (tester) async {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 9, 1);
    final feed = TalkFeed.held('c', [
      ChatItem(
        id: 'u1',
        seq: 0,
        kind: 'user',
        body: const {'text': 'Fix the bug'},
        at: at,
      ),
      const ChatItem(
        id: 't1',
        seq: 1,
        kind: 'tool',
        body: {'name': 'Read', 'line': 'a.dart', 'done': true},
      ),
      const ChatItem(
        id: 'u2',
        seq: 2,
        kind: 'user',
        body: {'text': 'Fix the bug', 'edit': 'u1'},
      ),
      const ChatItem(
        id: 't2',
        seq: 3,
        kind: 'tool',
        body: {'name': 'Read', 'line': 'b.dart', 'done': true},
      ),
    ]);
    addTearDown(feed.dispose);
    final tapped = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            feed: feed,
            working: false,
            onAnswer: (_, _, _) {},
            onMessage: (item, _) => tapped.add(item.id),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('edited'), findsNothing);
    await tester.tap(find.text('Fix the bug'));
    expect(tapped, ['u1']);

    expect(find.text('Ran 2 tools'), findsOneWidget);
    expect(find.textContaining('Edited:'), findsNothing);

    // Keep the edit in place when the worker echoes the correction.
    feed.edited('u1', 'Fix the bug and test it');
    await tester.pump();
    expect(find.text('Fix the bug and test it'), findsOneWidget);
    expect(find.text('edited'), findsOneWidget);
    feed.hearItem({
      'id': 'u3',
      'seq': 4,
      'kind': 'user',
      'body': {'text': 'Fix the bug and test it', 'edit': 'u1'},
    });
    await tester.pump();
    expect(feed.items.map((item) => item.seq), [0, 1, 3]);
    expect(feed.latestConfirmedSeq, 4);
    expect(find.text('Fix the bug and test it'), findsOneWidget);
    expect(find.text('edited'), findsOneWidget);
    expect(find.textContaining('Edited:'), findsNothing);
  });

  testWidgets('a chat distinguishes subscription and assistant messages', (
    tester,
  ) async {
    final now = DateTime.now();
    DateTime at(int minute) =>
        DateTime(now.year, now.month, now.day, 9, minute);
    final feed = TalkFeed.held('c', [
      ChatItem(
        id: 'user',
        seq: 0,
        kind: 'user',
        body: const {'text': 'Please review the change.'},
        at: at(1),
      ),
      ChatItem(
        id: 'agent',
        seq: 1,
        kind: 'user',
        body: const {
          'text': 'The checks passed.',
          'sender': {'chat': 'a', 'title': 'Reviewer'},
        },
        at: at(2),
      ),
      ChatItem(
        id: 'event',
        seq: 2,
        kind: 'user',
        body: const {
          'text': 'Pull request #42 opened.',
          'sender': {'event': 'github', 'title': 'egor/Caldo'},
        },
        at: at(3),
      ),
      const ChatItem(
        id: 'outside',
        seq: 3,
        kind: 'user',
        body: {
          'text': CarryOn.words,
          'sender': {'chat': null},
        },
      ),
      const ChatItem(
        id: 'answer',
        seq: 4,
        kind: 'text',
        body: {'text': 'I will take a look.'},
      ),
    ]);
    addTearDown(feed.dispose);
    final s = S.forCode('en');
    for (final theme in [
      AppTheme.light(AppAccent.presets.first),
      AppTheme.dark(AppAccent.presets.first),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: MediaQuery(
            data: const MediaQueryData(alwaysUse24HourFormat: true),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 340,
                  child: TalkView(
                    feed: feed,
                    working: false,
                    onAnswer: (_, _, _) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text(s.chatFrom('Reviewer')), findsOneWidget);
      expect(find.text(s.chatFromEvent('egor/Caldo')), findsOneWidget);
      expect(find.text(s.chatFromOutside), findsOneWidget);
      expect(find.text(CarryOn.words), findsOneWidget);
      expect(find.text('I will take a look.'), findsOneWidget);

      final user = tester.getRect(find.text('Please review the change.'));
      final agent = tester.getRect(find.text('The checks passed.'));
      final event = tester.getRect(find.text('Pull request #42 opened.'));
      expect(agent.left, lessThan(user.left));
      expect(event.width, greaterThan(user.width));
      // One of the chat's cards, unrimmed, its corners all round.
      final eventCard = tester.widget<SurfaceBox>(
        find
            .ancestor(
              of: find.text(s.chatFromEvent('egor/Caldo')),
              matching: find.byType(SurfaceBox),
            )
            .first,
      );
      expect(eventCard.surface, Surface.chatCards);
      expect(eventCard.rim, isNull);
      expect(eventCard.radius, BorderRadius.circular(16));

      final agentTime = tester.getRect(find.text('09:02'));
      final eventTime = tester.getRect(find.text('09:03'));
      final userTime = tester.getRect(find.text('09:01'));
      expect(agentTime.left, eventTime.left);
      expect(userTime.right, greaterThan(eventTime.right));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets("a swipe over Claude's own screen scrolls it", (tester) async {
    final out = <String>[];
    final t = Terminal(maxLines: 1000)
      ..onOutput = (data) => out.add(TermSwipe.wheelFixed(data));
    // Claude's: its own screen, every move of the mouse reported, in SGR.
    t.write('\x1b[?1049h\x1b[?1003h\x1b[?1006h');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TermSwipe(
            terminal: t,
            lineHeight: 12,
            cellWidth: 6,
            padding: Offset.zero,
            enabled: true,
            child: TerminalView(t, readOnly: true),
          ),
        ),
      ),
    );
    final finger = await tester.startGesture(const Offset(100, 100));
    for (var i = 0; i < 6; i++) {
      await finger.moveBy(const Offset(0, 10));
    }
    await finger.up();
    expect(out, isNotEmpty);
    expect(out.every((o) => o.startsWith('\x1b[<64;')), isTrue, reason: '$out');

    // A wheel on a desk: set right on its way out.
    out.clear();
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(100, 100),
        scrollDelta: Offset(0, 40),
      ),
    );
    await tester.pump();
    expect(out, isNotEmpty);
    expect(out.every((o) => o.startsWith('\x1b[<65;')), isTrue, reason: '$out');
  });

  group('rules', () {
    test('start a chat left without a message with their openings', () {
      const review = AgentRule(
        id: 'r',
        name: 'Reviewer',
        body: 'Review the open PRs.',
        opening: ' Begin the first round. ',
      );
      const brief = AgentRule(id: 'b', name: 'Brief', body: 'Be brief.');
      const ship = AgentRule(id: 's', name: 'Ship', body: '', opening: 'Go');
      expect(firstMessage('', [review]), 'Begin the first round.');
      expect(firstMessage('  ', [brief]), '');
      expect(
        firstMessage('', [review, brief, ship]),
        'Begin the first round.\n\nGo',
      );
      // What is written wins.
      expect(firstMessage(' Look at #12 ', [review]), 'Look at #12');
      expect(
        AgentRule.fromJson({'id': 'x', 'name': 'n', 'body': 'b'}).opening,
        '',
      );
    });

    test('none, or only empty ones, are no rules', () {
      expect(rulesText(null), isNull);
      expect(rulesText([]), isNull);
      expect(
        rulesText([
          {'name': 'x', 'body': ''},
        ]),
        isNull,
      );
    });

    test("a chat's roles' rules follow its own, each told once", () {
      final all = withRoleRules(
        [
          {'name': 'Mine', 'body': 'Own words.'},
          {'name': 'Both', 'body': 'Shared.'},
        ],
        [
          {'name': 'Both', 'body': 'Shared.'},
          {'name': 'Role', 'body': 'From the role.'},
        ],
      );
      expect([for (final r in all) r['name']], ['Mine', 'Both', 'Role']);
      expect(
        withRoleRules(null, [
          {'name': 'R', 'body': 'b'},
        ]),
        [
          {'name': 'R', 'body': 'b'},
        ],
      );
      expect(
        Chat.fromJson({
          'id': 'c',
          'agent': 'claude',
          'state': 'running',
          'updated_at': '2026-12-01T00:00:00Z',
          'roles': ['r1'],
        }).roles,
        ['r1'],
      );
    });

    test("reach Codex as its developer instructions, a shell's not at all", () {
      const codex = AgentSpec(
        id: 'codex',
        label: 'Codex',
        command: [
          'codex',
          ['-c', 'developer_instructions={rules}'],
          '{prompt}',
        ],
      );
      final ask = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'codex',
        'prompt': 'Go',
        'rules': [
          {'name': '', 'body': 'Be brief.'},
        ],
      });
      expect(codex.takesRules, isTrue);
      final argv = launchOf(codex, ask);
      final rules =
          argv[argv.indexWhere(
            (arg) => arg.startsWith('developer_instructions='),
          )];
      expect(rules, endsWith('Be brief."'));
      expect(argv.last, 'Go');
      expect(
        launchOf(codex, ask, resume: 'th1'),
        containsAllInOrder(['resume', '-c', rules, 'th1']),
      );
      expect(
        launchOf(codex, const ChatAsk(id: 'x', agent: 'codex', prompt: 'Go')),
        [
          'codex',
          ...codexInCaldo(null),
          // Its own folder only, by Caldo's box, not Codex's sandbox.
          '-c',
          'approval_policy="never"',
          '--sandbox',
          'danger-full-access',
          'Go',
        ],
      );

      const shell = AgentSpec(id: 'shell', label: 'Shell', command: ['bash']);
      expect(shell.takesRules, isFalse);
      expect(launchOf(shell, ask), ['bash']);
    });
  });

  group('projects', () {
    tearDown(() => Agents.instance.projects = const []);

    test('a chat keeps its project\'s name, colour, words and folders', () {
      const caldo = AgentProject(
        id: 'p',
        name: 'Caldo',
        colour: 'teal',
        context: 'A calendar app.',
        sources: ['~/dev/src/Caldo', ' ', '~/dev/src/Caldo'],
      );
      Agents.instance.projects = const [caldo];
      expect(Agents.instance.snapshotOf(caldo), {
        'name': 'Caldo',
        'colour': 'teal',
        'context': [
          {'name': 'Caldo', 'body': 'A calendar app.'},
        ],
        'sources': ['~/dev/src/Caldo'],
      });
      const bare = AgentProject(id: 'q', name: 'Notes');
      expect(Agents.instance.snapshotOf(bare), {
        'name': 'Notes',
        'colour': null,
        'context': <Object>[],
        'sources': <Object>[],
      });
    });

    test('reach the agent after its rules, with its own folder', () {
      final ask = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'claude',
        'rules': [
          {'name': 'Brief', 'body': 'Be brief.'},
        ],
        'project': {
          'name': 'Caldo › Sync',
          'context': [
            {'name': 'Caldo', 'body': 'A calendar app.'},
            {'name': 'Sync', 'body': 'Supabase.'},
          ],
          'sources': ['~/dev/src/Caldo', '~/notes'],
        },
        'workspace': {
          'root': '/w/x',
          'places': [
            {
              'source': '/h/dev/src/Caldo',
              'path': '/w/x/Caldo',
              'branch': 'caldo/x',
            },
            {'source': '/h/notes', 'path': '/h/notes'},
          ],
        },
      });
      expect(ask.ownFolder, isTrue);
      expect(ask.sources, ['~/dev/src/Caldo', '~/notes']);
      // The one worktree is where it starts, so its CLAUDE.md is read.
      expect(ask.dir, '/w/x/Caldo');
      expect(ask.added, ['/h/notes']);
      final rules = ask.rules!;
      expect(
        rules.indexOf('Be brief.'),
        lessThan(rules.indexOf('project="Caldo › Sync"')),
      );
      expect(
        rules.indexOf('A calendar app.'),
        lessThan(rules.indexOf('Supabase.')),
      );
      expect(rules, contains('caldo/x'));
      expect(rules, contains("/h/notes is the user's own folder"));
      const claude = AgentSpec(id: 'claude', label: 'Claude', command: []);
      expect(claudeChoices(claude, ask), contains('--add-dir=/h/notes'));

      // Asked for, not yet made: no folder to start in yet.
      final asked = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'claude',
        'workspace': <String, Object?>{},
      });
      expect(asked.ownFolder, isTrue);
      expect(asked.dir, isNull);
      expect(asked.rules, isNull);
      // A chat from before has none.
      expect(
        ChatAsk.fromJson({
          'id': 'x',
          'agent': 'claude',
          'dir': '~/a',
        }).ownFolder,
        isFalse,
      );
    });

    test('a chat is told its project, its parents and its own context', () {
      final told = contextText(
        {
          'name': 'Caldo',
          'instructions': 'Ask before releasing.',
          'context': [
            {'name': 'Caldo', 'body': 'A calendar app.'},
          ],
        },
        [
          {
            'id': '11111111-aaaa',
            'title': 'Release',
            'context': 'Ship it.',
            'notes': 'Built 2.31.',
          },
          {'id': '22222222-bbbb', 'title': '', 'context': '  '},
          {'id': '33333333-cccc', 'title': 'Notes "fix"', 'context': 'Fix.'},
        ],
        'Only the sync.',
        'Half done.',
      )!;
      expect(told, contains('stands in for CLAUDE.md'));
      expect(told, contains('update_project_info'));
      expect(told, contains('update_chat_notes'));
      expect(
        told,
        contains(
          '<project-instructions project="Caldo">\nAsk before releasing.\n',
        ),
      );
      expect(
        told,
        contains('<project-info project="Caldo">\nA calendar app.\n'),
      );
      expect(
        told,
        contains('<parent-instructions chat="11111111" title="Release">'),
      );
      expect(
        told,
        contains(
          '<parent-notes chat="11111111" title="Release">\nBuilt 2.31.\n',
        ),
      );
      // One with nothing written is left out; quotes can't end the title.
      expect(told, isNot(contains('22222222')));
      expect(told, contains('title="Notes \'fix\'"'));
      expect(
        told,
        contains('<own-instructions>\nOnly the sync.\n</own-instructions>'),
      );
      expect(told, contains('<own-notes>\nHalf done.\n</own-notes>'));
      final order = [
        'Ask before releasing.',
        'A calendar app.',
        'Ship it.',
        'Built 2.31.',
        'Fix.',
        'Only the sync.',
        'Half done.',
      ].map(told.indexOf).toList();
      expect(order, orderedEquals([...order]..sort()));
      expect(order.first, greaterThan(0));
      // Notes alone are told too.
      expect(contextText(null, null, '', 'Mine.'), contains('Mine.'));
      expect(contextText(null, null, ''), isNull);
      expect(contextText({'name': ''}, const [], null), isNull);
      // A project with nothing written is still named.
      expect(contextText({'name': 'Notes'}, null, null), contains('Notes'));
      // Sized roughly: four Latin letters to a token, two of others.
      expect(roughTokens('abcd' * 100), 100);
      expect(roughTokens('привет'), 3);
      expect(roughTokens(''), 0);

      final ask = ChatAsk.fromJson({
        'id': 'c',
        'agent': 'claude',
        'rules': [
          {'name': 'Brief', 'body': 'Be brief.'},
        ],
        'project': {'name': 'Caldo', 'context': <Object>[]},
        'context': 'Only the sync.',
        'parents': [
          {'id': '11111111', 'title': 'Release', 'context': 'Ship it.'},
        ],
      });
      expect(ask.context, contains('Ship it.'));
      expect(
        ask.rules!.indexOf('Be brief.'),
        lessThan(ask.rules!.indexOf('Only the sync.')),
      );
      final changed = ChatAsk.fromJson({...ask.row!, 'context': 'All of it.'});
      expect(settingsChanged(ask, changed), 'Settings changed: context.');
      // Not said in the chat: its project's info and notes change often.
      expect(settingsChanged(ask, changed, context: false), isNull);
      final noted = ChatAsk.fromJson({...ask.row!, 'notes': 'Kept.'});
      expect(noted.context, contains('<own-notes>\nKept.\n</own-notes>'));
      final ruled = ChatAsk.fromJson({...ask.row!, 'rules': <Object>[]});
      expect(settingsChanged(ask, ruled), 'Settings changed: no rules.');
    });
  });

  group("a chat's settings", () {
    test('are read back as the chat keeps them', () {
      final chat = Chat.fromJson({
        'id': 'c',
        'agent': 'claude',
        'updated_at': '2026-11-22T10:00:00Z',
        'model': 'opus',
        'carry_on': true,
        'plugins': ['a@b'],
        'skills': ['clean-code'],
        'rules': [
          {'name': 'Brief', 'body': 'Be brief.'},
          'not a rule',
        ],
      });
      expect(chat.plugins, ['a@b']);
      expect(chat.carryOn, isTrue);
      expect(chat.skills, ['clean-code']);
      expect(chat.rules, [(name: 'Brief', body: 'Be brief.')]);
      final plain = Chat.fromJson({
        'id': 'c',
        'agent': 'shell',
        'updated_at': '2026-11-22T10:00:00Z',
      });
      expect(plain.plugins, isNull);
      expect(plain.carryOn, isFalse);
      expect(plain.rules, isEmpty);
      expect(
        AgentKind.fromJson({'id': 'claude', 'settings': true}).settings,
        isTrue,
      );
      expect(AgentKind.fromJson({'id': 'claude'}).settings, isFalse);
      expect(
        Chat.fromJson({
          'id': 'c',
          'agent': 'claude',
          'updated_at': '2026-11-22T10:00:00Z',
          'account': 'a1',
        }).account,
        'a1',
      );
    });

    test('changed are said in the chat, once each', () {
      final was = ChatAsk.fromJson({
        'id': 'c',
        'agent': 'claude',
        'model': 'opus',
        'effort': 'high',
        'skills': ['clean-code'],
        'rules': [
          {'name': 'Brief', 'body': 'Be brief.'},
        ],
      });
      expect(settingsChanged(was, was), isNull);
      expect(
        settingsChanged(was, was.withRow({'agent': 'codex', 'model': null})),
        'Settings changed: agent codex, model default.',
      );
      // The title and the size are not what it runs with.
      expect(
        settingsChanged(
          was,
          ChatAsk.fromJson({
            'id': 'c',
            'agent': 'claude',
            'title': 'New',
            'cols': 120,
            'model': 'opus',
            'effort': 'high',
            'skills': ['clean-code'],
            'rules': [
              {'name': 'Brief', 'body': 'Be brief.'},
            ],
          }),
        ),
        isNull,
      );
      expect(
        settingsChanged(
          was,
          ChatAsk.fromJson({
            'id': 'c',
            'agent': 'claude',
            'model': 'sonnet',
            'permission': 'plan',
            'plugins': ['a@b'],
          }),
        ),
        'Settings changed: model sonnet, effort default, permissions plan, '
        'plugins, no skills, no rules.',
      );
      // Another account carries the session on: the program starts again.
      expect(
        settingsChanged(
          was,
          ChatAsk.fromJson({
            'id': 'c',
            'agent': 'claude',
            'model': 'opus',
            'effort': 'high',
            'skills': ['clean-code'],
            'rules': [
              {'name': 'Brief', 'body': 'Be brief.'},
            ],
            'account': 'a1',
          }),
        ),
        'Settings changed: account.',
      );
    });
  });

  group('accounts', () {
    test("Claude's usage answer is read for its windows only", () {
      final rows = claudeLimitRows({
        'five_hour': {
          'utilization': 65.0,
          'resets_at': '2026-11-23T01:40:00.716195+00:00',
        },
        'seven_day': {'utilization': 6.0, 'resets_at': null},
        'seven_day_opus': null,
        'seven_day_cowork': {'utilization': 50.0},
        'limits': [],
      });
      expect(rows.map((r) => r['name']), ['five_hour', 'seven_day']);
      expect(rows.first['used'], 0.65);
      expect(
        rows.first['resets'],
        DateTime.utc(2026, 11, 23, 1, 40, 0, 716, 195).millisecondsSinceEpoch /
            1000,
      );
      expect(rows.last.containsKey('resets'), isFalse);
      final limit = UsageLimit.of(rows.first)!;
      expect(limit.span, 300);
    });

    test("Codex's limits are read as its chats read them", () {
      final rows = codexLimitRows({
        'primary': {
          'usedPercent': 40,
          'windowDurationMins': 300,
          'resetsAt': 1795400000,
        },
        'secondary': {'usedPercent': 'x'},
      });
      expect(rows, [
        limitRow('primary', 0.4, resets: 1795400000, minutes: 300),
      ]);
    });

    test('a single Codex weekly window replaces the earlier two windows', () {
      final previous = [
        limitRow('primary', 0.4, minutes: 300),
        limitRow('secondary', 0.3, minutes: 10080),
      ];
      final weekly = codexLimitRows({
        'planType': 'prolite',
        'primary': {
          'usedPercent': 42,
          'windowDurationMins': 10080,
          'resetsAt': 1795400000,
        },
        'secondary': null,
      });
      final limits = mergeAccountLimits('codex', previous, weekly);
      expect(limits, [
        limitRow('primary', 0.42, minutes: 10080, resets: 1795400000),
      ]);
      expect(mergeAccountLimits('codex', limits, previous), previous);
    });

    test('a partial Claude update keeps the other account windows', () {
      final fiveHours = limitRow('five_hour', 0.2);
      final weekly = limitRow('seven_day', 0.4);
      expect(
        mergeAccountLimits(
          'claude',
          [fiveHours, limitRow('seven_day', 0.3)],
          [weekly],
        ),
        [fiveHours, weekly],
      );
    });

    test('a limit whose window started again reads as used up to nothing', () {
      final past = DateTime.now().subtract(const Duration(minutes: 1));
      final ahead = DateTime.now().add(const Duration(hours: 1));
      final gone = UsageLimit.of(
        limitRow('five_hour', 0.9, resets: past.millisecondsSinceEpoch / 1000),
      )!;
      final still = UsageLimit.of(
        limitRow('five_hour', 0.9, resets: ahead.millisecondsSinceEpoch / 1000),
      )!;
      expect((gone.passed, gone.usedNow), (true, 0));
      expect((still.passed, still.usedNow), (false, 0.9));
    });

    test("a chat's figures take its account's limits, newer than its own", () {
      final own = ChatUsage.of({
        'turns': 3,
        'cost': 1.5,
        'limits': [limitRow('five_hour', 0.2)],
        'limitsAt': 1,
      })!;
      final account = ChatUsage.of({
        'limits': [limitRow('five_hour', 0.7), limitRow('seven_day', 0.1)],
        'limitsAt': 2,
      })!;
      final both = own.withLimitsOf(account);
      expect(both.turns, 3);
      expect(both.cost, 1.5);
      expect(both.limits.map((l) => l.used), [0.7, 0.1]);
      expect(own.withLimitsOf(null), same(own));
      expect(own.withLimitsOf(const ChatUsage()), same(own));
    });

    test('the sign-in page is read off the screen', () {
      const claude =
          'Opening browser to sign in…\n'
          'If the browser didn\'t open, visit: '
          'https://claude.com/cai/oauth/authorize?code=true&client_id=x&state=y\n'
          'Paste code here if prompted >';
      expect(AgentLogins.loginScreen('claude', claude), (
        url:
            'https://claude.com/cai/oauth/authorize?code=true&client_id=x&state=y',
        hint: null,
      ));
      const codex =
          '1. Open this link in your browser and sign in to your account\n'
          '   https://auth.openai.com/codex/device\n'
          '2. Enter this one-time code (expires in 15 minutes)\n'
          '   AB12-CD3EF\n';
      expect(AgentLogins.loginScreen('codex', codex), (
        url: 'https://auth.openai.com/codex/device',
        hint: 'AB12-CD3EF',
      ));
      expect(
        AgentLogins.lastWords(
          'Opening browser to sign in…\n'
          'If the browser didn\'t open, visit: https://claude.com/x\n'
          'Paste code here if prompted > Login failed: Request failed with '
          'status code 400\n\n'
          'Pane is dead (status 1, Mon Nov 23 21:36:04 2026)\n',
        ),
        'Opening browser to sign in… '
        'Login failed: Request failed with status code 400',
      );
      expect(AgentLogins.loginScreen('claude', 'Starting…'), (
        url: null,
        hint: null,
      ));
    });

    test("an account's folder shares all of the agent's own but the login", () {
      final home = Directory.systemTemp.createTempSync('caldo-logins');
      addTearDown(() => home.deleteSync(recursive: true));
      final own = Directory('${home.path}/.claude')..createSync();
      File('${own.path}/settings.json').writeAsStringSync('{}');
      File('${own.path}/.credentials.json').writeAsStringSync('mine');
      Directory('${own.path}/plugins').createSync();
      File('${home.path}/.claude.json').writeAsStringSync(
        jsonEncode({
          'oauthAccount': {'emailAddress': 'me@x'},
          'mcpServers': {'caldo': {}},
        }),
      );
      final logins = AgentLogins(
        home: home.path,
        root: '${home.path}/accounts',
      );
      final folder = logins.folderOf('11111111-2222-4333-8444-555555555555');
      logins.mirror('claude', folder);
      expect(
        Link('$folder/settings.json').targetSync(),
        '${own.path}/settings.json',
      );
      expect(Link('$folder/plugins').existsSync(), isTrue);
      // Sessions are kept with the rest, made first if there were none.
      expect(Link('$folder/projects').targetSync(), '${own.path}/projects');
      expect(File('$folder/.credentials.json').existsSync(), isFalse);
      final config = jsonDecode(
        File('$folder/.claude.json').readAsStringSync(),
      );
      expect(config, {
        'mcpServers': {'caldo': {}},
      });
      expect(AgentLogins.envOf('claude', folder), [
        'env',
        'CLAUDE_CONFIG_DIR=$folder',
      ]);
      expect(AgentLogins.envOf('codex', null), isEmpty);

      // Removed on the server: its folder goes, and nothing it linked to.
      expect(logins.strays(const []), ['11111111-2222-4333-8444-555555555555']);
      expect(
        logins.strays(const ['11111111-2222-4333-8444-555555555555']),
        isEmpty,
      );
    });

    test('removing a folder leaves what it linked to', () async {
      final home = Directory.systemTemp.createTempSync('caldo-logins');
      addTearDown(() => home.deleteSync(recursive: true));
      final own = Directory('${home.path}/.codex')..createSync();
      File('${own.path}/config.toml').writeAsStringSync('x');
      File('${own.path}/auth.json').writeAsStringSync('{}');
      final logins = AgentLogins(
        home: home.path,
        root: '${home.path}/accounts',
      );
      final folder = logins.folderOf('11111111-2222-4333-8444-555555555555');
      logins.mirror('codex', folder);
      expect(Link('$folder/sessions').existsSync(), isTrue);
      expect(File('$folder/auth.json').existsSync(), isFalse);
      await logins.remove(folder);
      expect(Directory(folder).existsSync(), isFalse);
      expect(File('${own.path}/config.toml').existsSync(), isTrue);
      expect(File('${own.path}/auth.json').existsSync(), isTrue);
      expect(Directory('${own.path}/sessions').existsSync(), isTrue);
    });
  });

  group("a chat's title", () {
    String said(Object? title, {bool error = false}) => jsonEncode({
      'type': 'result',
      'is_error': error,
      'result': 'not this',
      'structured_output': {'title': title},
    });

    test('is the structured title, tidied', () {
      expect(
        titleIn(said('Gradle build running out of memory')),
        'Gradle build running out of memory',
      );
      expect(
        titleIn(said('"Падение приложения."\nmore')),
        'Падение приложения',
      );
      expect(titleIn(said('**Poem about cats**')), 'Poem about cats');
      final long = titleIn(said('word ' * 30))!;
      expect(long.length, lessThanOrEqualTo(60));
      expect(long, endsWith('word'));
    });

    test('is none when Claude gave none', () {
      expect(titleIn(said('  ')), isNull);
      expect(titleIn(said(null)), isNull);
      expect(titleIn(said('Fine', error: true)), isNull);
      expect(titleIn('{"result": "Fine"}'), isNull);
      expect(titleIn('claude: not logged in'), isNull);
    });

    test('is asked of Haiku with the message shown, not addressed', () {
      final args = namingArgs();
      expect(args, containsAllInOrder(['--model', 'haiku']));
      expect(args, contains('--no-session-persistence'));
      expect(args, containsAllInOrder(['--tools', '']));
      expect(args.join(' '), contains('the language the message is written'));
      final shown = namingInput('  help me ${'x' * 3000}');
      expect(shown, contains('<message>\nhelp me x'));
      expect(shown.length, lessThan(2100));
    });

    test("is written in the app's language when the chat says it", () {
      final ask = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'claude',
        'language': 'ru',
      });
      expect(ask.language, 'ru');
      expect(namingArgs(ask.language).join(' '), contains('in Russian,'));
      expect(namingArgs('xx').join(' '), contains('in xx,'));
      expect(ChatAsk.fromJson({'id': 'x', 'agent': 'claude'}).language, isNull);
    });

    test("comes from Claude's own program", () async {
      final dir = Directory.systemTemp.createTempSync('naming');
      addTearDown(() => dir.deleteSync(recursive: true));
      final claude = File('${dir.path}/claude')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'cat > "${dir.path}/in"\n'
          'printf \'{"structured_output":{"title":"Asked by %s"}}\' "\$3"\n',
        );
      Process.runSync('chmod', ['+x', claude.path]);
      expect(
        await nameChat('Tidy the repo', command: claude.path),
        'Asked by haiku',
      );
      expect(
        File('${dir.path}/in').readAsStringSync(),
        contains('Tidy the repo'),
      );

      File('${dir.path}/fails').writeAsStringSync('#!/bin/sh\nexit 1\n');
      Process.runSync('chmod', ['+x', '${dir.path}/fails']);
      expect(await nameChat('Tidy', command: '${dir.path}/fails'), isNull);
    });
  });

  group("a terminal's output", () {
    late StringBuffer drawn;
    late TermOrder order;
    setUp(() {
      drawn = StringBuffer();
      order = TermOrder(drawn.write);
    });

    Map<String, dynamic> piece(int seq, int start, int at, String data) => {
      'life': 1,
      'seq': seq,
      'start': start,
      'at': at,
      'data': data,
    };

    test('is drawn from pieces before their row comes', () {
      order.row(0, 'hello ');
      order.piece(piece(1, 6, 6, 'wor'));
      order.piece(piece(1, 6, 9, 'ld'));
      expect('$drawn', 'hello world');
      // The row brings what the pieces did, and is passed over.
      order.row(1, 'world');
      expect('$drawn', 'hello world');
    });

    test('takes the rest of a row the pieces left out', () {
      order.row(0, 'ab');
      order.piece(piece(1, 2, 2, 'cd'));
      order.row(1, 'cdef');
      expect('$drawn', 'abcdef');
    });

    test('carries on past a row not heard yet', () {
      order.row(0, 'a');
      order.piece(piece(1, 1, 1, 'bc'));
      // Row 1 went up; the next row's piece comes before it is heard.
      order.piece(piece(2, 3, 3, 'de'));
      order.row(1, 'bc');
      order.row(2, 'def');
      expect('$drawn', 'abcdef');
    });

    test('holds a piece after a gap until the gap is filled', () {
      order.row(0, 'a');
      order.piece(piece(1, 1, 1, 'b'));
      order.piece(piece(1, 1, 3, 'd'));
      expect('$drawn', 'ab');
      order.row(1, 'bcd');
      expect('$drawn', 'abcd');
    });

    test('draws rows whole when no pieces come', () {
      order.row(0, 'a');
      order.row(1, 'b');
      expect('$drawn', 'ab');
    });

    test('counts afresh for a worker started again', () {
      order.row(0, 'abc');
      order.piece(piece(1, 3, 3, 'd'));
      order.row(1, 'd');
      order.piece({...piece(2, 0, 0, 'x'), 'life': 2});
      order.row(2, 'xy');
      expect('$drawn', 'abcdxy');
    });

    test('passes over a snapshot after the first', () {
      order.row(4, 'SCREEN', snap: true, snapsToo: true);
      order.row(5, 'a');
      order.row(6, 'ALSO', snap: true);
      order.piece(piece(7, 9, 9, 'b'));
      order.row(7, 'b');
      expect('$drawn', 'SCREENab');
    });
  });

  test("the terminal is spared Claude's private requests", () {
    final clean = TermCleaner();
    expect(clean.add('a\x1b[>4;2mb\x1b[<uc'), 'abc');
    // Cut across two pieces: held, then dropped whole.
    expect(clean.add('d\x1b[>4'), 'd');
    expect(clean.add(';2me\x1b[1mf'), 'e\x1b[1mf');
    expect(clean.add('\x1b[?2004h'), '\x1b[?2004h');

    // An ended chat's last screen stays where Claude drew it.
    final ended = TermCleaner(keepAlternate: () => true);
    expect(ended.add('\x1b[?1049hhi\x1b[?1049l'), '\x1b[?1049hhi');
  });

  test("a sent task's mark names the model, as the watcher's do", () {
    const claude = AgentKind(id: 'claude', label: 'Claude');
    const codex = AgentKind(id: 'codex', label: 'Codex');
    expect(agentMark(claude, 'opus'), 'Opus');
    expect(agentMark(claude, null), 'Claude');
    expect(agentMark(codex, 'gpt-5'), 'Codex · gpt-5');
    expect(agentMark(codex, null), 'Codex');
    // The watcher's model first, then what it was sent to.
    const task = Task(listId: 1, title: 'x', createdAt: 0, agent: 'Codex');
    expect(ClaudeMark.of(task), 'Codex');
    expect(ClaudeMark.of(task.copyWith(claude: 'haiku')), 'Haiku');
    expect(ClaudeMark.of(task.copyWith(clearAgent: true)), isNull);
  });

  test("a task's chat is told what is written, then the task", () {
    final task = Task(
      listId: 1,
      title: 'Tidy the downloads',
      notes: 'Keep the PDFs.',
      dueAt: DateTime(2026, 11, 23).millisecondsSinceEpoch,
      createdAt: 0,
      subtasks: const [Subtask('Sort', done: true), Subtask('Delete')],
    );
    final told = taskMessage(task, '  Be careful.  ');
    expect(
      told,
      startsWith('Be careful.\n\nTask from Caldo: Tidy the downloads\n'),
    );
    expect(told, contains('Due: '));
    expect(told, contains('Notes:\nKeep the PDFs.'));
    expect(told, endsWith('Checklist:\n- [x] Sort\n- [ ] Delete'));
    expect(
      taskMessage(Task(listId: 1, title: 'Call', createdAt: 0), ''),
      'Task from Caldo: Call',
    );
  });

  test('editing a task preface preserves the supplied task details', () {
    const task = Task(
      listId: 1,
      title: 'Call',
      notes: 'Ask about Monday.',
      createdAt: 0,
    );
    Chat chat(String? preface) => Chat.fromJson({
      'id': 'chat',
      'agent': 'claude',
      'state': 'waiting',
      'updated_at': '2026-11-25T12:00:00Z',
      'task_uuid': 'task',
      'preface': preface,
      'prompt': taskMessage(task, preface ?? 'Original instructions'),
    });

    expect(
      chat('Old\nmessage').promptWith('  New\nmessage  '),
      taskMessage(task, 'New\nmessage'),
    );
    expect(chat('Old').promptWith('  '), taskMessage(task, ''));
    expect(chat('').promptWith('New'), taskMessage(task, 'New'));
    expect(chat(null).promptWith('Replacement'), 'Replacement');
  });

  group('a new chat', () {
    final agents = Agents.instance;
    late SupabaseClient client;
    late Completer<void> server;
    late List<String> sent;
    var refuse = false;
    // Holds the list's read back until completed.
    Completer<void>? listed;

    setUp(() async {
      server = Completer<void>();
      sent = [];
      refuse = false;
      listed = null;
      client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: RealtimeClientOptions(
          transport: (_, _) => throw StateError('Realtime unavailable'),
        ),
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/rest/v1/chats' && request.method == 'POST') {
            await server.future;
            if (refuse) {
              return http.Response(
                jsonEncode({'code': '08006', 'message': 'Offline'}),
                503,
                request: request,
              );
            }
            sent.add('chats');
            final at = DateTime.now().toUtc().toIso8601String();
            return http.Response(
              jsonEncode({
                ...jsonDecode(request.body) as Map,
                'state': 'new',
                'created_at': at,
                'updated_at': at,
              }),
              201,
              request: request,
            );
          }
          if (path == '/rest/v1/chat_in') {
            sent.add('chat_in ${(jsonDecode(request.body) as Map)['chat_id']}');
            return http.Response('', 201, request: request);
          }
          if (path == '/rest/v1/chats') await listed?.future;
          return http.Response('[]', 200, request: request);
        }),
      );
      await client.auth.recoverSession(
        jsonEncode({
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        }),
      );
      agents.clientForTest = client;
    });

    tearDown(() async {
      agents
        ..clientForTest = null
        ..chats = const [];
      await client.dispose();
    });

    test('opens before the server has it; what is said to it waits', () async {
      final chat = await agents.start(
        worker: 'desk',
        agent: 'claude',
        title: 'Tidy up',
        prompt: 'Tidy up',
        inChat: true,
      );
      // Listed and open at once, its row still on its way.
      expect(agents.chat(chat.id)?.title, 'Tidy up');
      expect(sent, isEmpty);

      final said = agents.line(chat.id, 'And the notes');
      await Future<void>.delayed(Duration.zero);
      expect(sent, isEmpty);

      server.complete();
      await said;
      expect(sent, ['chats', 'chat_in ${chat.id}']);
      // The server's own row in place of the one shown.
      expect(agents.chat(chat.id)?.state, ChatState.asked);
    });

    test('a list read from before its row went up keeps it listed', () async {
      final chat = await agents.start(
        worker: 'desk',
        agent: 'claude',
        title: 'Tidy up',
        prompt: 'Tidy up',
        inChat: true,
      );
      listed = Completer<void>();
      final read = agents.load();
      await pumpEventQueue();
      server.complete();
      await pumpEventQueue();
      expect(sent, ['chats']);
      // Answered from before the row was there: the chat stays, opened.
      listed!.complete();
      await read;
      expect(agents.chat(chat.id)?.title, 'Tidy up');
    });

    test('its live channel is joined once the server has its row', () async {
      final chat = await agents.start(
        worker: 'desk',
        agent: 'claude',
        title: 'Tidy up',
        prompt: 'Tidy up',
        inChat: true,
      );
      // Opened at once: a join now would be refused for good, the server
      // letting a device in by the chat's row.
      final feed = agents.talk(chat.id);
      addTearDown(feed.dispose);
      expect(agents.lineJoined(chat.id), isFalse);
      server.complete();
      await pumpEventQueue();
      expect(sent, ['chats']);
      expect(agents.lineJoined(chat.id), isTrue);
    });

    test('one that cannot go is shown failed, and Again sends it', () async {
      refuse = true;
      server.complete();
      final chat = await agents.start(
        worker: 'desk',
        agent: 'claude',
        title: 'Tidy up',
        inChat: true,
      );
      await expectLater(agents.line(chat.id, 'Hello'), throwsA(anything));
      expect(agents.chat(chat.id)?.state, ChatState.failed);
      expect(sent, isEmpty);

      refuse = false;
      await agents.again(chat.id);
      expect(sent, ['chats']);
      expect(agents.chat(chat.id)?.state, ChatState.asked);
      expect(agents.chat(chat.id)?.note, isNull);
    });
  });

  group('subchats', () {
    test('are listed under their parents, a family where its first is', () {
      final now = DateTime.utc(2026, 11, 26);
      Chat chat(String id, ChatState state, int minutes, {String? parent}) =>
          Chat(
            id: id,
            agent: 'claude',
            state: state,
            parentId: parent,
            updatedAt: now.add(Duration(minutes: minutes)),
          );
      final family = Chat.families([
        chat('old', ChatState.finished, 0),
        chat('new', ChatState.finished, 9),
        chat('old.1', ChatState.finished, 1, parent: 'old'),
        chat('old.1.1', ChatState.asking, 2, parent: 'old.1'),
        chat('old.2', ChatState.finished, 3, parent: 'old'),
        chat('lost', ChatState.finished, 4, parent: 'deleted'),
      ]);
      expect(
        [for (final (c, depth) in family) '${c.id}:$depth'],
        [
          // Brought up by its grandchild, who asks for the user.
          'old:0',
          'old.2:1',
          'old.1:1',
          'old.1.1:2',
          'new:0',
          // A parent not listed: it stands alone.
          'lost:0',
        ],
      );
    });

    test('are deleted with their parents', () {
      final agents = Agents.instance;
      final now = DateTime.now();
      agents.chats = [
        for (final (id, parent) in [
          ('a', null),
          ('b', 'a'),
          ('c', 'b'),
          ('d', null),
          ('e', 'd'),
        ])
          Chat(
            id: id,
            agent: 'claude',
            parentId: parent,
            state: ChatState.idle,
            updatedAt: now,
          ),
      ];
      addTearDown(() => agents.chats = const []);
      expect([for (final c in agents.subchatsOf('a')) c.id], ['b', 'c']);
      expect(agents.subchatsOf('c'), isEmpty);
    });

    test("work in their parent's folder, told so", () {
      final ask = ChatAsk.fromJson({
        'id': '11111111-2222-3333-4444-555555555555',
        'agent': 'claude',
        'parent_id': 'abcdef12-0000-0000-0000-000000000000',
        'workspace': {
          'root': '/home/me/.local/share/caldo/work/abcdef12',
          'places': [
            {
              'source': '/home/me/dev/app',
              'path': '/home/me/.local/share/caldo/work/abcdef12/app',
              'branch': 'caldo/abcdef12',
            },
          ],
        },
      });
      // Not a folder of its own to make: its parent's, as it is.
      expect(ask.ownFolder, isFalse);
      expect(ask.parentId, 'abcdef12-0000-0000-0000-000000000000');
      expect(ask.dir, '/home/me/.local/share/caldo/work/abcdef12/app');
      expect(ask.rules, contains('subchat in Caldo'));
      expect(ask.rules, contains('chat abcdef12'));
      expect(ask.rules, contains('shared with it and its other subchats'));
      expect(ask.rules, contains('a branch of the chat this one is part of'));
      expect(ask.rules, isNot(contains('a folder of your own')));

      final own = ChatAsk.fromJson({
        'id': '11111111-2222-3333-4444-555555555555',
        'agent': 'claude',
        'workspace': <String, Object?>{},
      });
      expect(own.ownFolder, isTrue);
      expect(own.rules, isNull);
    });

    test("begin from their parent's session as one of their own", () {
      const claude = AgentSpec(
        id: 'claude',
        label: 'Claude',
        command: ['claude'],
      );
      const ask = ChatAsk(id: 'c', agent: 'claude');
      final argv = ClaudeTalk.argv(claude, ask, resume: 'parent', fork: true);
      final at = argv.indexOf('--resume');
      expect(argv.sublist(at, at + 3), [
        '--resume',
        'parent',
        '--fork-session',
      ]);
      expect(
        ClaudeTalk.argv(claude, ask, resume: 'own'),
        isNot(contains('--fork-session')),
      );
      expect(
        claudeChoices(claude, ask, fork: true),
        isNot(contains('--fork-session')),
      );
    });

    test('are offered by agents told so by their first message', () {
      Map<String, Object?> json(String id, String prompt) =>
          AgentSpec(id: id, label: id, command: [id], prompt: prompt).toJson();
      expect(json('claude', 'arg')['subchats'], isTrue);
      expect(json('llama', 'arg')['subchats'], isTrue);
      expect(json('shell', 'type')['subchats'], isFalse);
      expect(json('top', 'none')['subchats'], isFalse);
      expect(json('codex', 'arg')['switches'], isTrue);
      expect(json('shell', 'type')['switches'], isFalse);
    });

    test("are told their parent's words when its session can't be theirs", () {
      final parent = {
        'id': 'abcdef12-0000-0000-0000-000000000000',
        'title': 'Release',
        'prompt': 'Ship 2.0',
      };
      final words = parentWords(parent, [
        {
          'kind': 'user',
          'body': {'text': 'Ship 2.0'},
        },
        {
          'kind': 'text',
          'body': {'text': 'Built it; the tests pass.'},
        },
        {
          'kind': 'user',
          'body': {
            'text': 'Review this.',
            'sender': {'chat': 'x', 'title': 'Reviewer'},
          },
        },
        {'kind': 'text', 'body': 'not a map'},
      ]);
      expect(words, contains('subchat of chat "Release" (abcdef12)'));
      expect(
        words,
        contains(
          'User: Ship 2.0\n\nAgent: Built it; the tests pass.\n\n'
          'Another chat: Review this.',
        ),
      );
      expect(words, isNot(contains('latest part')));

      final cut = parentWords(parent, [
        for (var i = 0; i < 10; i++)
          {
            'kind': 'text',
            'body': {'text': 'Line $i ${'x' * 100}'},
          },
      ], most: 350);
      expect(cut, contains('(its latest part)'));
      expect(cut, contains('Line 9'));
      expect(cut, isNot(contains('Line 6')));

      expect(
        parentWords(parent, const []),
        contains('Nothing was said there yet; it was begun with:\n\nShip 2.0'),
      );
      // Moved to another agent: its own words, told as its own.
      final moved = switchWords('Claude', [
        {
          'kind': 'user',
          'body': {'text': 'Ship 2.0'},
        },
        {
          'kind': 'text',
          'body': {'text': 'Built it.'},
        },
      ])!;
      expect(moved, contains('run by Claude until now'));
      expect(moved, contains('User: Ship 2.0\n\nAgent: Built it.'));
      expect(switchWords('Claude', const []), isNull);
      expect(withBefore('[Context]', 'Do it.'), '[Context]\n\nDo it.');
      expect(withBefore(null, 'Do it.'), 'Do it.');
    });
  });
}
