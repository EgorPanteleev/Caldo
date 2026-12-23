import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/mcp/accounts.dart';
import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/codex_rpc.dart';
import 'package:caldo/mcp/context_files.dart';
import 'package:caldo/mcp/kept.dart';
import 'package:caldo/mcp/project_files.dart';
import 'package:caldo/mcp/reach.dart';
import 'package:caldo/mcp/talk.dart';
import 'package:caldo/mcp/terminal.dart';
import 'package:caldo/mcp/usage.dart';
import 'package:caldo/mcp/workspace.dart';
import 'package:caldo/mcp/worker.dart' show answerOf, editOf, withoutNul;
import 'package:caldo/models/chat_context.dart';
import 'package:caldo/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/chat_cache.dart';
import 'package:caldo/services/chat_unread.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart' show Effect, EffectKind, Surface;
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/surface_places.dart';
import 'package:caldo/widgets/chat_composer.dart';
import 'package:caldo/widgets/chat_usage.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/limit_ring.dart';
import 'package:caldo/widgets/markdown_text.dart' show MarkdownText;
import 'package:caldo/widgets/quick_add_bar.dart' show BarFoot, BarRoom;
import 'package:caldo/widgets/selection.dart';
import 'package:caldo/widgets/settings_glyph.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart' show ClaudeMark;
import 'package:caldo/utils/dates.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:caldo_chat/caldo_chat.dart' show Wire;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ClipRRectLayer;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';
import 'package:xterm/xterm.dart';

import 'support/text_runs.dart';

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
class _Projects implements ProjectStore {
  final rows = <Map<String, dynamic>>[];
  final saved = <(String, int, String)>[];
  final unmerged = <(String, int, String)>[];
  bool refuse = false;

  @override
  Future<List<Map<String, dynamic>>> projects() async => [
    for (final r in rows) {...r},
  ];

  @override
  Future<int?> save(String id, String text, int expect, String by) async {
    final row = rows.firstWhere((r) => r['id'] == id);
    if (refuse || row['version'] != expect) return null;
    saved.add((text, expect, by));
    row
      ..['context'] = text
      ..['version'] = expect + 1;
    return expect + 1;
  }

  @override
  Future<void> keepUnmerged(
    String id,
    String text,
    int version,
    String by,
  ) async => unmerged.add((text, version, by));
}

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
    expect(latest, findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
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
    expect(find.text('Message 100'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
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
    final view = TalkView(
      feed: feed,
      working: false,
      onAnswer: (_, _, _) {},
      onMessage: (item, _, _) => messageActions.add(item.id),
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
    expect(messageActions, ['reply']);
    await tester.tap(photo('reply.png'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(messageActions, ['reply']);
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
                child: TalkView(
                  feed: feed,
                  working: false,
                  onAnswer: (_, _, _) {},
                  bottomOverlap: overlap,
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
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('chatSeen.c'), 8);
  });

  testWidgets('a long tool run keeps its header in place when toggled', (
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

    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header).dy, closeTo(scrolledTop, 0.01));
    expect(find.text('Command 0'), findsNothing);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final heldFoot = scroll.position.maxScrollExtent;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 220));
    await tester.pumpAndSettle();
    expect(scroll.position.maxScrollExtent, lessThan(heldFoot));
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
        await tester.tap(header);
        await tester.pump();
        if (!reducedMotion) await tester.pumpAndSettle();
        expect(replyTop(), closeTo(folded, 0.01));
        expect(tester.getTopLeft(header).dy, closeTo(headerTop, 0.01));
      },
    );
  }

  group('unread', () {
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
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        feed.hear({'id': 'm90', 'at': 0, 'text': 'Streaming reply'});
        await tester.pump();
        expect(feed.itemsWhileOpening, isEmpty);
        expect(
          find.textContaining('Streaming reply').hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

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
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.textContaining('new since you left'), findsNothing);
        expect(find.textContaining('Message '), findsNothing);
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
        fail: false,
        retry: false,
        omitted: null,
      ),
      (
        name:
            'keeps the saved marker on exit when an oversized unread message was omitted',
        start: 0,
        fail: false,
        retry: false,
        omitted: 11,
      ),
      (
        name: 'reconciles an incomplete cache',
        start: 20,
        fail: false,
        retry: false,
        omitted: null,
      ),
      (
        name: 'keeps the saved marker on exit after older history fails',
        start: 20,
        fail: true,
        retry: false,
        omitted: null,
      ),
      (
        name: 'places again when a later page reaches the saved marker',
        start: 20,
        fail: true,
        retry: true,
        omitted: null,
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
          final latest = scenario.fail ? 69 : 44;
          var olderUnavailable = scenario.fail;
          var olderRequests = 0;
          late Future<void> counting;
          late TalkFeed feed;
          await tester.runAsync(() async {
            final root = await Directory.systemTemp.createTemp(
              'caldo-cold-unread',
            );
            final disk = ChatHistoryCache(root: Future.value(root.path));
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
              for (var i = scenario.start; i < 40; i++)
                said(i, oversized: i == scenario.omitted),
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
              await disk.readItems(owner, chat);
              await root.delete(recursive: true);
            });
            await feed.cacheReady;
          });

          expect(counts.unreadOf(chat), 0);
          expect(feed.openedFromCache, isTrue);
          await open(tester, feed, unread: 0, counts: counts);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(find.textContaining('new since you left'), findsNothing);
          expect(find.textContaining('Message '), findsNothing);
          if (scenario.omitted case final omitted?) {
            expect(
              feed.items.map((item) => item.seq),
              isNot(contains(omitted)),
            );
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getInt(seenKey), 9);
          if (scenario.omitted != null) return;

          await open(tester, feed, unread: 0, counts: counts);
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
              expect(prefs.getInt(seenKey), 9);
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
          expect(
            find.textContaining('Message $latest').hitTestable(),
            findsNothing,
          );
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
          expect(prefs.getInt(seenKey), inInclusiveRange(10, 20));
        },
      );
    }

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
      await tester.tap(down);
      await tester.pumpAndSettle();
      expect(position.pixels, position.maxScrollExtent);
      expect(down, findsNothing);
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

  testWidgets('a message of the user\'s is edited, and the edit noted', (
    tester,
  ) async {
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
      ChatItem(
        id: 'a1',
        seq: 1,
        kind: 'text',
        body: const {'text': 'Fixed.'},
        at: at,
      ),
      // What the agent was told of the edit, shown as a note of it.
      ChatItem(
        id: 'u2',
        seq: 2,
        kind: 'user',
        body: const {'text': 'Fix the bug and test it', 'edit': 'u1'},
        at: at,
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
            onMessage: (item, _, _) => tapped.add(item.id),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('edited'), findsNothing);
    await tester.tap(find.text('Fix the bug'));
    expect(tapped, ['u1']);

    // Shown edited at once; then the worker's note of what it told.
    feed.edited('u1', 'Fix the bug and test it');
    await tester.pump();
    expect(find.text('Fix the bug and test it'), findsOneWidget);
    expect(find.text('edited'), findsOneWidget);
    expect(feed.items.first.seq, 0);
    expect(find.text('Edited: “Fix the bug and test it”'), findsOneWidget);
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

  group('a command line', () {
    const llama = AgentSpec(
      id: 'llama',
      label: 'Llama',
      command: [
        'llama-cli',
        ['-m', '{model}'],
        ['--reasoning', '{effort}'],
        '{prompt}',
      ],
    );

    test('leaves out each part naming an empty blank, with its words', () {
      expect(
        llama.argv({'model': '~/q.gguf', 'effort': null, 'prompt': 'hi'}),
        ['llama-cli', '-m', '~/q.gguf', 'hi'],
      );
      expect(llama.argv({}), ['llama-cli']);
    });

    test('is read from agents.json as written', () {
      final spec = AgentSpec.fromJson('llama', {
        'label': 'Local',
        'command': [
          'llama-cli',
          ['-m', '{model}'],
        ],
        'models': ['a.gguf'],
        'prompt': 'type',
      });
      expect(spec.label, 'Local');
      expect(spec.models, ['a.gguf']);
      expect(spec.argv({'model': 'a.gguf'}), ['llama-cli', '-m', 'a.gguf']);
    });
  });

  group("Claude's", () {
    const claude = AgentSpec(
      id: 'claude',
      label: 'Claude',
      command: ['claude'],
      plugins: ['a@market', 'b@market'],
      pluginsOn: ['a@market'],
    );

    test('carries the choices, its hooks, and the first message last', () {
      final argv = launchOf(
        claude,
        const ChatAsk(
          id: 'x',
          agent: 'claude',
          model: 'opus',
          effort: 'high',
          permission: 'ask',
          title: 'Fix it',
          plugins: ['b@market'],
          skills: ['clean-code'],
          prompt: 'Look at the tests',
        ),
        events: "/tmp/it's.events",
      );
      String after(String flag) => argv[argv.indexOf(flag) + 1];
      expect(argv.first, 'claude');
      expect(after('--model'), 'opus');
      expect(after('--effort'), 'high');
      expect(after('--permission-mode'), 'default');
      expect(after('-n'), 'Fix it');
      expect(after('--append-system-prompt'), contains('clean-code'));
      expect(argv.last, 'Look at the tests');
      expect(argv, isNot(contains('--resume')));

      final settings = jsonDecode(after('--settings')) as Map;
      expect(settings['enabledPlugins'], {'a@market': false, 'b@market': true});
      final stop = settings['hooks']['Stop'][0]['hooks'][0]['command'];
      // Quoted for the shell, an apostrophe and all.
      expect(stop, r"{ cat; echo; } >> '/tmp/it'\''s.events'");
    });

    test("leaves the plugins be when the chat doesn't choose", () {
      final argv = launchOf(
        claude,
        const ChatAsk(id: 'x', agent: 'claude'),
        resume: 'session-1',
      );
      expect(argv, [
        'claude',
        '--permission-mode',
        'bypassPermissions',
        '--resume',
        'session-1',
        '--settings',
        '{"skipDangerousModePermissionPrompt":true}',
      ]);
    });

    test('reads the files sent to it without asking, the message kept', () {
      final argv = launchOf(
        claude,
        const ChatAsk(id: 'x', agent: 'claude', prompt: 'Look at this'),
        given: '/tmp/x.files',
      );
      // Joined: the flag takes every word after it up to the next flag.
      expect(argv, contains('--add-dir=/tmp/x.files'));
      expect(argv.last, 'Look at this');
      expect(
        ClaudeTalk.argv(
          claude,
          const ChatAsk(id: 'x', agent: 'claude'),
          given: '/tmp/x.files',
        ),
        contains('--add-dir=/tmp/x.files'),
      );
    });

    test('is told where the files sent with a message are', () {
      const files = [
        Given(
          path: '/tmp/x.files/1/photo.jpg',
          name: 'photo.jpg',
          mime: 'image/jpeg',
          size: 2202010,
          key: 'x/1',
          shape: (width: 3024, height: 4032),
        ),
        Given(path: null, name: 'notes.txt', mime: 'text/plain'),
      ];
      final told = withFiles('What is this?', files);
      expect(told, startsWith('What is this?\n\n'));
      expect(told, contains('- /tmp/x.files/1/photo.jpg (image/jpeg, 2.1 MB)'));
      expect(told, contains('- notes.txt: could not be fetched'));
      expect(withFiles('Just words', const []), 'Just words');
      expect(withFiles('  ', files), startsWith('[The user attached files'));
      final heard = _Heard();
      ClaudeTalk(
        claude,
        const ChatAsk(id: 'x', agent: 'claude'),
        heard,
        dir: '/tmp',
      ).say('What is this?', id: 'u1', files: files);
      // The chat shows the user's words and the files by their own names,
      // not this computer's paths.
      final (kind, body) = heard.items['u1']!;
      expect(kind, 'user');
      expect(body['text'], 'What is this?');
      expect(body['files'], [
        {
          'name': 'photo.jpg',
          'mime': 'image/jpeg',
          'size': 2202010,
          'key': 'x/1',
          'width': 3024,
          'height': 4032,
        },
        {'name': 'notes.txt', 'mime': 'text/plain', 'size': 0},
      ]);
    });

    test("is told another chat's message is not the user's", () {
      const sender = {'chat': 'abcd1234-ffff', 'title': 'Tests', 'waits': true};
      final told = withSender('Do the tests pass?', sender);
      expect(told, endsWith('\n\nDo the tests pass?'));
      expect(told, contains('"Tests" (chat abcd1234)'));
      expect(told, contains('not from the user'));
      expect(told, contains('handed back to it'));
      final later = withSender('FYI', {...sender, 'waits': false});
      expect(later, contains('message_chat tool to chat abcd1234'));
      expect(
        withSender('Hi', const {'chat': null, 'title': null, 'waits': false}),
        contains('outside Caldo'),
      );
      expect(withSender('Hi', null), 'Hi');

      final heard = _Heard();
      ClaudeTalk(
        claude,
        const ChatAsk(id: 'x', agent: 'claude'),
        heard,
        dir: '/tmp',
      ).say('Do the tests pass?', id: 'u1', sender: sender);
      // The app shows the words as sent, and whose they are.
      final (kind, body) = heard.items['u1']!;
      expect(kind, 'user');
      expect(body['text'], 'Do the tests pass?');
      expect(body['sender'], sender);
    });

    test('reads the files said with its first message off its row', () {
      final ask = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'claude',
        'prompt': 'What is this?',
        'files': [
          {'key': 'x/1', 'name': 'photo.jpg', 'mime': 'image/jpeg', 'size': 3},
          'not a file',
        ],
      });
      expect(ask.files, hasLength(1));
      expect(ask.files.single['key'], 'x/1');
      expect(ChatAsk.fromJson({'id': 'y', 'agent': 'claude'}).files, isEmpty);
    });

    test('is told the skills and the rules in one appended prompt', () {
      final ask = ChatAsk.fromJson({
        'id': 'x',
        'agent': 'claude',
        'skills': ['clean-code'],
        'rules': [
          {'name': 'Tests', 'body': 'Run them first.'},
          {'name': 'Empty', 'body': '  '},
        ],
      });
      final argv = launchOf(claude, ask);
      expect(argv.where((w) => w == '--append-system-prompt'), hasLength(1));
      final text = argv[argv.indexOf('--append-system-prompt') + 1];
      expect(text, contains('clean-code'));
      expect(text, contains('## Tests\n\nRun them first.'));
      expect(text, isNot(contains('Empty')));
    });
  });

  group("a chat's program", () {
    const claude = AgentSpec(
      id: 'claude',
      label: 'Claude',
      command: ['claude'],
    );
    late Directory dir;
    late String base;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('kept');
      base = '${dir.path}/c.talk';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('lives on without its writer, and is read on by another', () async {
      final kept = await Kept.start(base, [
        'sh',
        '-c',
        r'while read l; do echo "$l"; done',
      ], cwd: dir.path);
      // A worker that wrote and went: its end of the pipe closed.
      File('$base.in').openSync(mode: FileMode.write)
        ..writeStringSync('one\n')
        ..closeSync();
      final out = File('$base.out');
      await _until(() => out.readAsStringSync() == 'one\n');

      final again = Kept.find(base, out.lengthSync())!;
      final heard = <String>[];
      again.listen(heard.add, (_, _, _) {});
      again.write('two');
      await _until(() => heard.isNotEmpty);
      expect(heard, ['two']);
      expect(again.written(), ['two']);

      await kept.stop();
      expect(File('$base.pid').existsSync(), isFalse);
    });

    test('quiet a while, is still heard when written to', () async {
      final kept = await Kept.start(base, [
        'sh',
        '-c',
        r'while read l; do echo "$l"; done',
      ], cwd: dir.path);
      final heard = <String>[];
      kept.listen(heard.add, (_, _, _) {});
      // Long enough to have slowed to its quietest.
      await Future<void>.delayed(const Duration(seconds: 4));
      kept.write('ping');
      await _until(() => heard.isNotEmpty);
      expect(heard, ['ping']);
      await kept.stop();
    });

    test('given up on, leaves nothing running behind it', () async {
      // A start called failed used to leave its program running, and the
      // next message started a second on the same session.
      final mark = 'kept-abandoned-${DateTime.now().microsecondsSinceEpoch}';
      Kept.startWithin = Duration.zero;
      addTearDown(() => Kept.startWithin = const Duration(seconds: 30));
      await expectLater(
        Kept.start(base, ['sh', '-c', 'sleep 30 # $mark'], cwd: dir.path),
        throwsStateError,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final left = Process.runSync('pgrep', ['-f', mark]);
      expect('${left.stdout}'.trim(), isEmpty);
      expect(File('$base.pid').existsSync(), isFalse);
    });

    test(
      'Stop at the startup handshake keeps the agent from executing',
      () async {
        final launched = File('$base.launched');
        var checked = false;
        await expectLater(
          Kept.start(
            base,
            ['touch', launched.path],
            cwd: dir.path,
            beforeLaunch: () async {
              checked = true;
              throw StateError('Stopped during startup.');
            },
          ),
          throwsStateError,
        );
        expect(checked, isTrue);
        expect(launched.existsSync(), isFalse);
        expect(Kept.find(base, 0), isNull);
      },
    );

    test('a late launcher cannot touch a retry after timing out', () async {
      final entered = File('$base.entered');
      final release = File('$base.release');
      final left = File('$base.left');
      final unintended = File('$base.unintended');
      addTearDown(() => release.createSync());
      // Stall before entering the real sh, like a scope waiting to start.
      final shell = File('${dir.path}/sh')
        ..writeAsStringSync(r'''#!/bin/sh
if [ -n "$CALDO_TEST_STALLED" ]; then
  unset CALDO_TEST_STALLED
  touch "$CALDO_TEST_ENTERED"
  while [ ! -f "$CALDO_TEST_RELEASE" ]; do sleep 0.02; done
  /usr/bin/sh "$@"
  touch "$CALDO_TEST_LEFT"
else
  exec /usr/bin/sh "$@"
fi
''');
      expect((await Process.run('chmod', ['+x', shell.path])).exitCode, 0);
      final previous = Kept.startWithin;
      Kept.startWithin = const Duration(milliseconds: 300);
      addTearDown(() => Kept.startWithin = previous);

      await expectLater(
        Kept.start(
          base,
          ['touch', unintended.path],
          cwd: dir.path,
          environment: {
            'PATH': '${dir.path}:${Platform.environment['PATH']}',
            'CALDO_TEST_STALLED': '1',
            'CALDO_TEST_ENTERED': entered.path,
            'CALDO_TEST_RELEASE': release.path,
            'CALDO_TEST_LEFT': left.path,
          },
        ).timeout(const Duration(seconds: 5)),
        throwsStateError,
      );
      expect(entered.existsSync(), isTrue);
      expect(left.existsSync(), isFalse);
      expect(File('$base.pid').existsSync(), isFalse);

      Kept.startWithin = previous;
      final retry = await Kept.start(base, [
        'sh',
        '-c',
        r'while read line; do echo "$line"; done',
      ], cwd: dir.path);
      addTearDown(retry.stop);
      final recorded = File('$base.pid').readAsStringSync();
      release.createSync();
      await _until(left.existsSync);
      expect(unintended.existsSync(), isFalse);
      expect(File('$base.pid').readAsStringSync(), recorded);

      retry.write('still here');
      final out = File('$base.out');
      await _until(() => out.readAsStringSync() == 'still here\n');
    });

    test('is taken up where the last worker left it', () async {
      String line(Map json) => '${jsonEncode(json)}\n';
      Map ask(String id) => {
        'type': 'control_request',
        'request_id': id,
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'Bash',
          'input': {'command': 'ls'},
        },
      };
      final before = [
        line({'type': 'system', 'subtype': 'init', 'session_id': 's1'}),
        line(ask('r1')),
        line(ask('r2')),
      ].join();
      File('$base.out').writeAsStringSync(
        before +
            line({
              'type': 'result',
              'subtype': 'success',
              'result': 'Done.',
              'is_error': false,
            }),
      );
      // r1 was answered by the last worker; r2 still waits.
      File('$base.written').writeAsStringSync(
        line({
          'type': 'control_response',
          'response': {'subtype': 'success', 'request_id': 'r1'},
        }),
      );
      // Ended while no worker was there.
      File('$base.pid').writeAsStringSync('999999999 999999999');
      File('$base.code').writeAsStringSync('0');

      final heard = _Heard();
      final talk = ClaudeTalk(
        claude,
        const ChatAsk(id: 'c', agent: 'claude'),
        heard,
        dir: dir.path,
      )..takeUp(Kept.find(base, utf8.encode(before).length)!);
      // What was handed on before is not said again.
      expect(heard.items, isEmpty);
      expect(heard.states, isEmpty);
      // The question answered then is not open; the one waiting is.
      talk
        ..answer('ask:r1', 'allow')
        ..answer('ask:r2', 'allow');
      expect(heard.items.keys, ['ask:r2']);

      await _until(() => heard.code != null);
      expect(heard.code, 0);
      expect(heard.answer, 'Done.');
      expect(heard.states.last, 'finished');
      expect(File('$base.out').existsSync(), isFalse);
    });

    test('ended with its shell, says it was ended from outside', () async {
      final kept = await Kept.start(base, ['sleep', '60'], cwd: dir.path);
      final pids = File('$base.pid').readAsStringSync().trim().split(' ');
      // The program, its shell, and the shell's parent naming its scope.
      expect(pids, hasLength(3));
      Cut? cut;
      int? code;
      kept.listen((_) {}, (c, _, how) {
        code = c;
        cut = how;
      });
      Process.killPid(int.parse(pids[1]), ProcessSignal.sigkill);
      Process.killPid(int.parse(pids[0]), ProcessSignal.sigkill);
      await _until(() => code != null);
      expect(code, -1);
      expect(cut, Cut.outside);
      expect(cut!.carriesOn, isFalse);
    });

    test('begun before the computer last started, was cut off by it', () {
      // As a worker finds it after a restart: its shell long gone.
      File('$base.pid')
        ..writeAsStringSync('999999999 999999999 999999999')
        ..setLastModifiedSync(DateTime(2000));
      final kept = Kept.find(base, 0)!;
      expect(kept.hasExited, isTrue);
      expect(kept.cutOf(), Kept.bootedAt() == null ? Cut.outside : Cut.restart);
      expect(Cut.restart.carriesOn, isTrue);
    });

    test("a scope's journal tells an end for memory", () {
      expect(
        Cut.saysMemory(
          'caldo-agent-14537.scope: systemd-oomd killed 70 process(es) in '
          "this unit.\ncaldo-agent-14537.scope: Failed with result 'oom-kill'.",
        ),
        isTrue,
      );
      expect(
        Cut.saysMemory('Consumed 3min CPU time, 2G memory peak.'),
        isFalse,
      );
      expect(Cut.memory.carriesOn, isTrue);
    });
  });

  group('a limit', () {
    final now = DateTime(2026, 11, 29, 14, 30);

    test("is lifted when its own words say", () {
      expect(
        liftsFrom("You've hit your limit · resets 11pm (Europe/Berlin)", now),
        DateTime(2026, 11, 29, 23),
      );
      expect(
        liftsFrom('… or try again at 8:05 PM.', now),
        DateTime(2026, 11, 29, 20, 5),
      );
      // Gone by today: tomorrow's.
      expect(
        liftsFrom('try again at 9:15 AM.', now),
        DateTime(2026, 11, 30, 9, 15),
      );
      expect(
        liftsFrom('try again at 12:10 AM', now),
        DateTime(2026, 11, 30, 0, 10),
      );
      expect(
        liftsFrom('try again at Dec 2nd, 2026 8:05 PM.', now),
        DateTime(2026, 12, 2, 20, 5),
      );
      expect(
        liftsFrom('resets Jan 3, 4am', DateTime(2026, 12, 31, 10)),
        DateTime(2027, 1, 3, 4),
      );
      expect(liftsFrom('resets 17:45', now), DateTime(2026, 11, 29, 17, 45));
      expect(
        liftsFrom('Claude AI usage limit reached|1795380000', now),
        DateTime.fromMillisecondsSinceEpoch(1795380000000),
      );
      expect(liftsFrom("You've hit your usage limit.", now), isNull);
      expect(liftsFrom('resets soon', now), isNull);
    });

    test("is lifted as its account's limits were last read", () {
      double at(DateTime t) => t.millisecondsSinceEpoch / 1000;
      final soon = DateTime(2026, 11, 29, 16);
      final later = DateTime(2026, 12, 2, 9);
      expect(
        liftedOf([
          limitRow('five_hour', 1.0, resets: at(soon)),
          limitRow('seven_day', 0.4, resets: at(later)),
        ], now),
        soon,
      );
      // Both used up: the latest, as only then does a turn go through.
      expect(
        liftedOf([
          limitRow('five_hour', 1.0, resets: at(soon)),
          limitRow('seven_day', 1.0, resets: at(later)),
        ], now),
        later,
      );
      // None used up, or its reset gone by: not said.
      expect(
        liftedOf([limitRow('five_hour', 0.5, resets: at(soon))], now),
        isNull,
      );
      expect(
        liftedOf([limitRow('five_hour', 1.0, resets: at(now) - 60)], now),
        isNull,
      );
      expect(liftedOf(null, now), isNull);
    });

    test('carried on and refused again waits longer each time', () {
      final reset = now.add(const Duration(hours: 2));
      expect(CarryOn.at(reset, now), reset.add(const Duration(minutes: 1)));
      expect(CarryOn.at(null, now), now.add(const Duration(minutes: 15)));
      // Ticked after the reset: at once.
      final past = now.subtract(const Duration(minutes: 5));
      expect(CarryOn.at(past, now), now);
      // Refused even so: never at once again, and slower each time.
      expect(
        CarryOn.at(past, now, tries: 1),
        now.add(const Duration(minutes: 30)),
      );
      expect(
        CarryOn.at(null, now, tries: 2),
        now.add(const Duration(hours: 1)),
      );
      expect(
        CarryOn.at(null, now, tries: 9),
        now.add(const Duration(hours: 2)),
      );
      // A reset still to come is waited for, however many tries.
      expect(
        CarryOn.at(reset, now, tries: 3),
        reset.add(const Duration(minutes: 1)),
      );
    });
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

  group('reach', () {
    tearDown(() => Box.command = null);

    test("reads the agents' own modes a chat was given before", () {
      const saved = {
        Reach.read: ['read', 'plan', 'read-only'],
        Reach.ask: [
          'ask',
          'manual',
          'default',
          'acceptEdits',
          'untrusted',
          'on-request',
        ],
        Reach.worktree: ['worktree', 'auto', 'never', null, 'unknown'],
        Reach.full: ['full', 'bypassPermissions', 'full-access'],
      };
      for (final entry in saved.entries) {
        for (final permission in entry.value) {
          expect(Reach.of(permission), entry.key, reason: 'Saved: $permission');
        }
      }
      expect(Reach.ids, ['read', 'ask', 'worktree', 'full']);
      expect(Reach.values.map((r) => r.name), Reach.ids);
      expect(Reach.usual, Reach.worktree);
    });

    const modes = [
      ('read', true, false, 'bypassPermissions', 'never', 'danger-full-access'),
      ('ask', false, false, 'default', 'on-request', 'read-only'),
      (
        'worktree',
        true,
        true,
        'bypassPermissions',
        'never',
        'danger-full-access',
      ),
      (
        'full',
        false,
        false,
        'bypassPermissions',
        'never',
        'danger-full-access',
      ),
    ];
    const claude = AgentSpec(
      id: 'claude',
      label: 'Claude',
      command: ['claude'],
    );
    const codex = AgentSpec(id: 'codex', label: 'Codex', command: ['codex']);

    List<String> valuesFor(List<String> argv, String flag) => [
      for (var i = 0; i < argv.length; i++)
        if (argv[i] == flag) argv[i + 1],
    ];

    for (final (permission, inBox, canWrite, mode, approval, sandbox)
        in modes) {
      test('$permission reaches both agents on fresh and resumed launches', () {
        final temp = Directory.systemTemp.createTempSync('reach');
        addTearDown(() => temp.deleteSync(recursive: true));
        final dir = Directory('${temp.path}/chat')..createSync();
        final home = Directory('${temp.path}/home')..createSync();
        Box.command = '/test/bwrap';

        void expectBox(ChatAsk ask, List<String> argv) {
          final launch = boxedFor(ask, argv, home: home.path);
          if (!inBox) {
            expect(launch, argv);
            return;
          }
          expect(launch.take(4), ['/test/bwrap', '--ro-bind', '/', '/']);
          final command = launch.indexOf('--');
          expect(command, greaterThan(0));
          expect(launch.skip(command + 1), argv);
          final mounts = launch.take(command).toList();
          expect(
            valuesFor(mounts, '--bind').where((p) => p.startsWith(temp.path)),
            canWrite ? [dir.path] : isEmpty,
          );
        }

        final claudeAsk = ChatAsk(
          id: 'claude',
          agent: 'claude',
          dir: dir.path,
          permission: permission,
        );
        final codexAsk = ChatAsk(
          id: 'codex',
          agent: 'codex',
          dir: dir.path,
          permission: permission,
        );
        for (final resume in [null, 'session-id']) {
          for (final argv in [
            launchOf(claude, claudeAsk, resume: resume),
            ClaudeTalk.argv(claude, claudeAsk, resume: resume),
          ]) {
            expect(valuesFor(argv, '--permission-mode'), [mode]);
            expectBox(claudeAsk, argv);
          }

          final argv = launchOf(codex, codexAsk, resume: resume);
          expect(
            valuesFor(
              argv,
              '-c',
            ).where((v) => v.startsWith('approval_policy=')),
            ['approval_policy="$approval"'],
          );
          expect(valuesFor(argv, '--sandbox'), [sandbox]);
          expectBox(codexAsk, argv);
        }
      });

      test('$permission reaches the Codex app server', () async {
        final temp = Directory.systemTemp.createTempSync('reach');
        addTearDown(() => temp.deleteSync(recursive: true));
        final box = File('${temp.path}/bwrap')
          ..writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$@" > box-args
while [ "$1" != "--" ] && [ "$#" -gt 0 ]; do shift; done
shift
exec "$@"
''');
        expect((await Process.run('chmod', ['+x', box.path])).exitCode, 0);
        Box.command = box.path;

        final ask = ChatAsk(
          id: 'codex',
          agent: 'codex',
          dir: temp.path,
          permission: permission,
        );
        final boxArgs = File('${temp.path}/box-args');
        for (final (resume, fork, method) in [
          (null, false, 'thread/start'),
          ('session-id', false, 'thread/resume'),
          ('session-id', true, 'thread/fork'),
        ]) {
          if (boxArgs.existsSync()) boxArgs.deleteSync();
          final talk = CodexTalk(ask, _Heard(), dir: temp.path)
            // A stand-in speaks just enough JSON-RPC to open the thread.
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
printf '%s\n' "$thread" > thread-request
reply "$thread" '{"thread":{"id":"session-id"}}'
IFS= read -r unused
''',
            ];
          try {
            await talk.start(
              files: '${temp.path}/codex',
              resume: resume,
              fork: fork,
            );
            final request =
                jsonDecode(
                      File('${temp.path}/thread-request').readAsStringSync(),
                    )
                    as Map;
            expect(request['method'], method);
            expect(request['params'], containsPair('approvalPolicy', approval));
            expect(request['params'], containsPair('sandbox', sandbox));
            expect(boxArgs.existsSync(), inBox);
            if (inBox) {
              expect(
                valuesFor(
                  boxArgs.readAsLinesSync(),
                  '--bind',
                ).contains(temp.path),
                canWrite,
              );
            }
          } finally {
            await talk.close();
          }
        }
      });
    }

    test('boxes its folder and its git, the hooks kept the user\'s', () {
      final temp = Directory.systemTemp.createTempSync('reach');
      addTearDown(() => temp.deleteSync(recursive: true));
      final repo = Directory('${temp.path}/repo/.git/worktrees/w')
        ..createSync(recursive: true);
      Directory('${temp.path}/repo/.git/hooks').createSync();
      final tree = Directory('${temp.path}/tree')..createSync();
      File('${tree.path}/.git').writeAsStringSync('gitdir: ${repo.path}\n');
      Box.command = '/usr/bin/bwrap';
      final home = '${temp.path}/home';
      Directory('$home/.claude').createSync(recursive: true);
      Directory('$home/.supabase').createSync();

      final argv = boxed(
        Reach.worktree,
        ['claude', '-p'],
        home: home,
        own: [tree.path],
      );
      List<String> bound(String flag) => [
        for (var i = 0; i < argv.length; i++)
          if (argv[i] == flag) argv[i + 1],
      ];
      expect(argv.first, '/usr/bin/bwrap');
      expect(argv.sublist(argv.length - 3), ['--', 'claude', '-p']);
      expect(
        bound('--bind'),
        containsAll([
          tree.path,
          '${temp.path}/repo/.git',
          '$home/.claude',
          // `supabase start` writes its state there before anything.
          '$home/.supabase',
        ]),
      );
      // Only what is there: bwrap stops on a folder that isn't.
      expect(bound('--bind'), isNot(contains('$home/.codex')));
      expect(bound('--ro-bind'), ['/', '${temp.path}/repo/.git/hooks']);
      expect(argv, contains('--die-with-parent'));

      final read = boxed(Reach.read, ['x'], home: home, own: [tree.path]);
      expect(read, isNot(contains(tree.path)));
      expect(boxed(Reach.full, ['x'], home: home, own: [tree.path]), ['x']);
      expect(boxed(Reach.ask, ['x'], home: home), ['x']);
    });

    test("boxes Claude's and Codex's programs, never a shell", () {
      Box.command = '/usr/bin/bwrap';
      const claude = ChatAsk(id: 'x', agent: 'claude', dir: '/tmp');
      expect(boxedFor(claude, ['claude']).first, '/usr/bin/bwrap');
      const full = ChatAsk(
        id: 'x',
        agent: 'codex',
        dir: '/tmp',
        permission: 'full',
      );
      expect(boxedFor(full, ['codex']), ['codex']);
      const shell = ChatAsk(id: 'x', agent: 'shell', dir: '/tmp');
      expect(boxedFor(shell, ['bash']), ['bash']);

      // Its repository's git found from its worktree, inside its folder.
      final temp = Directory.systemTemp.createTempSync('reach');
      addTearDown(() => temp.deleteSync(recursive: true));
      final repo = Directory('${temp.path}/repo/.git/worktrees/w')
        ..createSync(recursive: true);
      final tree = Directory('${temp.path}/chat/repo')
        ..createSync(recursive: true);
      File('${tree.path}/.git').writeAsStringSync('gitdir: ${repo.path}\n');
      final placed = const ChatAsk(id: 'x', agent: 'claude').placed(
        Workspace('${temp.path}/chat', [
          Place(source: '~/repo', path: tree.path, branch: 'caldo/x'),
        ]),
      );
      expect(
        boxedFor(placed, ['claude']),
        containsAllInOrder([
          '--bind',
          '${temp.path}/chat',
          '${temp.path}/chat',
          '--bind',
          '${temp.path}/repo/.git',
        ]),
      );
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

    group("a project's file", () {
      late Directory home;
      late Directory repo;
      late _Projects store;
      late ProjectSync sync;
      late List<String> said;
      const id = '3a9fb51c-0000-4000-8000-000000000001';

      String fileText() => File(sync.fileOf(id)).readAsStringSync();
      String body(String file) =>
          file.substring(file.indexOf('-->') + 3).trim();
      Future<void> edit(String path, String text) async {
        // A second later, as an editor's write would be.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final f = File(path);
        final now = f.readAsStringSync();
        f.writeAsStringSync(now.replaceFirst(body(now), text));
      }

      setUp(() async {
        home = Directory.systemTemp.createTempSync('home');
        repo = Directory('${home.path}/dev/Caldo')..createSync(recursive: true);
        await Process.run('git', ['init', '-q'], workingDirectory: repo.path);
        store = _Projects()
          ..rows.add({
            'id': id,
            'name': 'Caldo',
            'context': 'Line one.\n\nLine two.\n\nLine three.',
            'version': 1,
            'sources': ['~/dev/Caldo'],
          });
        said = [];
        sync = ProjectSync(
          home: home.path,
          store: store,
          computer: 'desk',
          log: said.add,
        );
      });
      tearDown(() => home.deleteSync(recursive: true));

      test(
        'is written, linked where Claude and Codex read, out of git',
        () async {
          expect(await sync.run(), isEmpty);
          expect(
            sync.fileOf(id),
            '${home.path}/.local/share/caldo/projects/3a9fb51c.md',
          );
          expect(fileText(), startsWith(ProjectSync.mark));
          expect(body(fileText()), 'Line one.\n\nLine two.\n\nLine three.');
          for (final name in ProjectSync.names) {
            expect(Link('${repo.path}/$name').targetSync(), sync.fileOf(id));
          }
          final status = await Process.run('git', [
            'status',
            '--porcelain',
          ], workingDirectory: repo.path);
          expect('${status.stdout}', isEmpty);
          expect(sync.folders, {
            id: [repo.path],
          });
          // Nothing changed: nothing saved, nothing told.
          expect(await sync.run(), isEmpty);
          expect(store.saved, isEmpty);
        },
      );

      test('an edit of it is saved to Caldo, through a link too', () async {
        await sync.run();
        await edit('${repo.path}/CLAUDE.local.md', 'Line one.\n\nNew two.');
        expect(await sync.run(), {id});
        expect(store.saved, [('Line one.\n\nNew two.', 1, 'computer:desk')]);
        expect(store.rows.single['version'], 2);
        expect(said.last, contains('saved from its file'));
        // Saved once: the next pass finds them agreeing.
        expect(await sync.run(), isEmpty);
        expect(store.saved, hasLength(1));
      });

      test("Caldo's change is written in, a deleted file put back", () async {
        await sync.run();
        store.rows.single
          ..['context'] = 'From the phone.'
          ..['version'] = 2;
        expect(await sync.run(), {id});
        expect(body(fileText()), 'From the phone.');
        File(sync.fileOf(id)).deleteSync();
        await sync.run();
        expect(body(fileText()), 'From the phone.');
        expect(store.saved, isEmpty);
      });

      test('changed in both, apart lines are merged', () async {
        await sync.run();
        await edit(sync.fileOf(id), 'Line one.\n\nLine two.\n\nFile three.');
        store.rows.single
          ..['context'] = 'Phone one.\n\nLine two.\n\nLine three.'
          ..['version'] = 2;
        await sync.run();
        const merged = 'Phone one.\n\nLine two.\n\nFile three.';
        expect(store.saved, [(merged, 2, 'computer:desk')]);
        expect(body(fileText()), merged);
      });

      test("changed in both on one line, Caldo's stands", () async {
        await sync.run();
        await edit(sync.fileOf(id), 'File one.\n\nLine two.\n\nLine three.');
        store.rows.single
          ..['context'] = 'Phone one.\n\nLine two.\n\nLine three.'
          ..['version'] = 2;
        await sync.run();
        expect(store.saved, isEmpty);
        expect(store.unmerged, [
          ('File one.\n\nLine two.\n\nLine three.', 2, 'computer:desk'),
        ]);
        expect(body(fileText()), startsWith('Phone one.'));
      });

      test("the user's instructions are in it, read only", () async {
        store.rows.single['instructions'] = 'Never push to master.';
        await sync.run();
        expect(fileText(), contains('Never push to master.'));
        expect(
          fileText().indexOf('Never push to master.'),
          lessThan(fileText().indexOf('Line one.')),
        );
        // The info after them is edited and saved, without them.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final path = '${repo.path}/CLAUDE.local.md';
        File(path).writeAsStringSync(
          File(path)
              .readAsStringSync()
              .replaceFirst('Line three.', 'Line 3.')
              .replaceFirst('Never push', 'Always push'),
        );
        expect(await sync.run(), {id});
        expect(store.saved, [
          ('Line one.\n\nLine two.\n\nLine 3.', 1, 'computer:desk'),
        ]);
        // Their edit is not taken: the file has them as Caldo does.
        expect(fileText(), contains('Never push to master.'));
        expect(fileText(), isNot(contains('Always push')));
        // Changed in Caldo, they are written in, nothing saved.
        store.rows.single['instructions'] = 'Ask first.';
        await sync.run();
        expect(fileText(), contains('Ask first.'));
        expect(store.saved, hasLength(1));
        // With the end of them taken away, nothing of the file is saved.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final text = fileText();
        File(sync.fileOf(id)).writeAsStringSync(
          '${text.replaceFirst(RegExp(r'<!-- End of[^>]*-->'), '')}\nMore.',
        );
        await sync.run();
        expect(store.saved, hasLength(1));
        expect(fileText(), text);
      });

      test('a save refused by a change just made waits for it', () async {
        await sync.run();
        await edit(sync.fileOf(id), 'Mine.');
        store.refuse = true;
        expect(await sync.run(), isEmpty);
        expect(body(fileText()), 'Mine.');
        store.refuse = false;
        await sync.run();
        expect(store.saved.single.$1, 'Mine.');
      });

      test(
        "a link written over by an editor is saved and linked again",
        () async {
          await sync.run();
          final place = '${repo.path}/AGENTS.override.md';
          final edited = fileText().replaceFirst('Line three.', 'Codex three.');
          await Future<void>.delayed(const Duration(milliseconds: 20));
          Link(place).deleteSync();
          File(place).writeAsStringSync(edited);
          await sync.run();
          expect(store.saved.single.$1, endsWith('Codex three.'));
          expect(Link(place).targetSync(), sync.fileOf(id));
          expect(body(fileText()), endsWith('Codex three.'));
        },
      );

      test("the user's own files stay; one-way copies become links", () async {
        File('${repo.path}/CLAUDE.local.md').writeAsStringSync('Mine.');
        File('${repo.path}/AGENTS.override.md').writeAsStringSync(
          '<!-- Written by Caldo from the project info of "Caldo". -->\n\n'
          'Line one.\n\nLine two.\n\nLine three.\n',
        );
        await sync.run();
        expect(
          File('${repo.path}/CLAUDE.local.md').readAsStringSync(),
          'Mine.',
        );
        expect(said.single, contains('not Caldo'));
        expect(
          Link('${repo.path}/AGENTS.override.md').targetSync(),
          sync.fileOf(id),
        );
        expect(store.saved, isEmpty);
      });

      test('a folder takes the first project; gone, its links go', () async {
        store.rows.add({
          'id': 'ffff0000-0000-4000-8000-000000000002',
          'name': 'Sync',
          'context': 'Other.',
          'version': 1,
          'sources': ['~/dev/Caldo/'],
        });
        await sync.run();
        expect(
          body(File('${repo.path}/CLAUDE.local.md').readAsStringSync()),
          startsWith('Line one.'),
        );
        expect(said.single, contains('only the first'));
        expect(File(sync.fileOf('ffff0000')).existsSync(), isTrue);

        store.rows.removeAt(0);
        await sync.run();
        expect(File(sync.fileOf(id)).existsSync(), isFalse);
        expect(
          body(File('${repo.path}/CLAUDE.local.md').readAsStringSync()),
          'Other.',
        );
        store.rows.clear();
        await sync.run();
        for (final name in ProjectSync.names) {
          expect(
            FileSystemEntity.typeSync('${repo.path}/$name', followLinks: false),
            FileSystemEntityType.notFound,
          );
        }
      });

      test('a worker started again knows which side changed', () async {
        await sync.run();
        await edit(sync.fileOf(id), 'Edited while it was down.');
        final again = ProjectSync(
          home: home.path,
          store: store,
          computer: 'desk',
          log: said.add,
        );
        await again.run();
        expect(store.saved.single.$1, 'Edited while it was down.');
      });
    });

    test("Caldo's Codex has Caldo's tools, knowing its chat", () {
      final args = codexCaldo();
      if (caldoMcp == null) {
        expect(args, isEmpty);
        return;
      }
      expect(args, [
        '-c',
        'mcp_servers.caldo.command="$caldoMcp"',
        '-c',
        'mcp_servers.caldo.env_vars=["CALDO_CHAT"]',
        '-c',
        'mcp_servers.caldo.tool_timeout_sec=7260',
      ]);
      expect(codexInCaldo(null), containsAllInOrder([...codexQuiet, ...args]));
    });

    test("Caldo's Codex reads no project files", () {
      const codex = AgentSpec(
        id: 'codex',
        label: 'Codex',
        command: ['codex', '{prompt}'],
      );
      final ask = ChatAsk.fromJson({'id': 'c', 'agent': 'codex'});
      for (final argv in [
        launchOf(codex, ask, prompt: 'hi'),
        launchOf(codex, ask, resume: 't1'),
      ]) {
        final at = argv.indexOf('project_doc_max_bytes=0');
        expect(at, greaterThan(0));
        expect(argv[at - 1], '-c');
      }
      // In a project, it may write the project's file, outside its folder.
      final inProject = ChatAsk.fromJson({
        'id': 'c',
        'agent': 'codex',
        'project': {
          'name': 'Caldo',
          'file': '/h/.local/share/caldo/projects/a.md',
        },
      });
      expect(inProject.projectFile, '/h/.local/share/caldo/projects/a.md');
      expect(
        launchOf(codex, inProject, prompt: 'hi'),
        contains(
          'sandbox_workspace_write.writable_roots=["/h/.local/share/caldo/projects"]',
        ),
      );
      const claude = AgentSpec(id: 'claude', label: 'Claude', command: []);
      expect(
        claudeChoices(claude, inProject),
        contains('--add-dir=/h/.local/share/caldo/projects'),
      );
      expect(inProject.rules, contains('edit its file, /h/.local/share'));
      expect(ask.rules, isNull);
    });

    test("Claude is told it from a file, rendered afresh when resumed", () {
      final dir = Directory.systemTemp.createTempSync('prompt');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = '${dir.path}/c.prompt';
      final ask = ChatAsk.fromJson({
        'id': 'c',
        'agent': 'claude',
        'context': 'x' * 200000,
      });
      const old = AgentSpec(id: 'claude', label: 'Claude', command: []);
      const now = AgentSpec(
        id: 'claude',
        label: 'Claude',
        command: [],
        promptFile: true,
        freshPrompt: true,
      );
      // A Claude that knows neither flag is given the words as before.
      final before = claudeChoices(old, ask, promptFile: file);
      expect(before, contains('--append-system-prompt'));
      expect(before, isNot(contains('--system-prompt-snapshot')));
      expect(File(file).existsSync(), isFalse);
      final args = claudeChoices(now, ask, promptFile: file, resume: 's1');
      final at = args.indexOf('--append-system-prompt-file');
      expect(args[at + 1], file);
      expect(args, isNot(contains('--append-system-prompt')));
      expect(File(file).readAsStringSync(), contains('x' * 200000));
      final snapshot = args.indexOf('--system-prompt-snapshot');
      expect(args[snapshot + 1], 'off');
      // Nothing to tell: no file.
      final bare = ChatAsk.fromJson({'id': 'd', 'agent': 'claude'});
      expect(
        claudeChoices(now, bare, promptFile: '${dir.path}/d.prompt'),
        isNot(contains('--append-system-prompt-file')),
      );
      expect(quietEnv['CLAUDE_CODE_DISABLE_CLAUDE_MDS'], '1');
      expect(quietEnv['CLAUDE_CODE_DISABLE_AUTO_MEMORY'], '1');
    });

    group('a workspace', () {
      late String home;
      const chat = '0f1e2d3c-4b5a-4968-8776-655443322110';

      Future<String> git(String dir, List<String> args) async {
        final r = await Process.run('git', [
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@t',
          ...args,
        ], workingDirectory: dir);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return '${r.stdout}';
      }

      setUp(() async {
        home = Directory.systemTemp.createTempSync('caldo_work').path;
        final repo = Directory('$home/src/app/lib')
          ..createSync(recursive: true);
        File('${repo.path}/a.txt').writeAsStringSync('a');
        await git('$home/src/app', ['init', '-q', '-b', 'main']);
        await git('$home/src/app', ['add', '.']);
        await git('$home/src/app', ['commit', '-qm', 'first']);
        Directory('$home/notes').createSync();
      });
      tearDown(() => Directory(home).deleteSync(recursive: true));

      test('is a worktree per repository, on a branch of its own', () async {
        final made = await Workspace.make(home, chat, [
          '$home/src/app',
          '$home/src/app/lib',
          '$home/notes',
        ]);
        final root = Workspace.rootOf(home, chat);
        expect(made.root, root);
        expect(made.places.map((p) => p.path), [
          '$root/app',
          '$root/app/lib',
          '$home/notes',
        ]);
        expect(made.cwd, '$root/app');
        expect(made.added, ['$home/notes']);
        expect(File('$root/app/lib/a.txt').readAsStringSync(), 'a');
        expect(
          (await git('$root/app', ['branch', '--show-current'])).trim(),
          'caldo/0f1e2d3c',
        );
        // The user's checkout stays where it was.
        expect(
          (await git('$home/src/app', ['branch', '--show-current'])).trim(),
          'main',
        );
        // Made again, it is found again; gone, made again on its branch.
        final again = await Workspace.make(home, chat, [
          '$home/src/app',
          '$home/src/app/lib',
          '$home/notes',
        ]);
        expect(again.toJson(), made.toJson());
        File('$root/app/follow-up').writeAsStringSync('kept');
        await git('$root/app', ['add', 'follow-up']);
        await git('$root/app', ['commit', '-qm', 'chat work']);
        await git('$home/src/app', ['worktree', 'remove', '$root/app']);
        await Workspace.of(made.toJson())!.restoreIfMissing(home);
        expect(File('$root/app/follow-up').readAsStringSync(), 'kept');
        expect(File('$root/app/lib/a.txt').existsSync(), isTrue);

        expect(Workspace.of(made.toJson())!.toJson(), made.toJson());
        expect(Workspace.made(home), [chat]);
      });

      test(
        'is given the user\'s checkout and the worktrees beside it',
        () async {
          await git('$home/src/app', [
            'worktree',
            'add',
            '-q',
            '../app-review',
          ]);
          // A sibling by name that is no worktree of it, and another project.
          Directory('$home/src/app-copy').createSync();
          Directory('$home/src/other').createSync();
          final made = await Workspace.make(home, chat, [
            '$home/src/app/lib',
            '$home/notes',
          ]);
          expect(made.beside, ['$home/src/app', '$home/src/app-review']);
          // One made later is given at the next start.
          await git('$home/src/app', ['worktree', 'add', '-q', '../app-fix']);
          expect(made.beside, contains('$home/src/app-fix'));
          final ask = ChatAsk.fromJson({
            'id': chat,
            'agent': 'claude',
            'workspace': made.toJson(),
          });
          expect(
            claudeChoices(
              const AgentSpec(id: 'claude', label: 'Claude', command: []),
              ask,
            ),
            containsAll([
              '--add-dir=$home/src/app',
              '--add-dir=$home/src/app-fix',
            ]),
          );
        },
      );

      test('two repositories: it starts in its own folder', () async {
        Directory('$home/src/other').createSync(recursive: true);
        File('$home/src/other/b.txt').writeAsStringSync('b');
        await git('$home/src/other', ['init', '-q']);
        await git('$home/src/other', ['add', '.']);
        await git('$home/src/other', ['commit', '-qm', 'first']);
        final made = await Workspace.make(home, chat, [
          '$home/src/app',
          '$home/src/other',
        ]);
        expect(made.cwd, made.root);
        expect(made.added, isEmpty);
        // None at all: its own empty folder.
        final none = await Workspace.make(
          home,
          '${chat.substring(0, 35)}9',
          [],
        );
        expect(none.cwd, none.root);
        expect(Directory(none.root).existsSync(), isTrue);
      });

      test(
        'restores a missing checkout when the launch folder still exists',
        () async {
          final other = '$home/src/other';
          Directory(other).createSync(recursive: true);
          File('$other/b.txt').writeAsStringSync('b');
          await git(other, ['init', '-q']);
          await git(other, ['add', '.']);
          await git(other, ['commit', '-qm', 'first']);
          final made = await Workspace.make(home, chat, [
            '$home/src/app',
            other,
          ]);
          final missing = '${made.root}/other';
          File('${made.root}/app/local.txt').writeAsStringSync('kept');
          await git(other, ['worktree', 'remove', missing]);
          expect(Directory(made.cwd).existsSync(), isTrue);
          expect(Directory(missing).existsSync(), isFalse);

          await Workspace.of(made.toJson())!.restoreIfMissing(home);

          expect(File('$missing/b.txt').readAsStringSync(), 'b');
          expect(File('${made.root}/app/local.txt').readAsStringSync(), 'kept');
        },
      );

      test('a folder not there is said', () async {
        expect(
          () => Workspace.make(home, chat, ['$home/nowhere']),
          throwsA(isA<FileSystemException>()),
        );
      });

      test('goes with its chat, keeping a branch with work on it', () async {
        await Workspace.make(home, chat, ['$home/src/app']);
        final root = Workspace.rootOf(home, chat);
        await Workspace.remove(home, chat);
        expect(Directory(root).existsSync(), isFalse);
        expect(await git('$home/src/app', ['branch', '--list', 'caldo/*']), '');
        expect(
          (await git('$home/src/app', ['worktree', 'list'])).trim().split('\n'),
          hasLength(1),
        );

        await Workspace.make(home, chat, ['$home/src/app']);
        File('$root/app/c.txt').writeAsStringSync('c');
        await git('$root/app', ['add', '.']);
        await git('$root/app', ['commit', '-qm', 'work']);
        await Workspace.remove(home, chat);
        expect(Directory(root).existsSync(), isFalse);
        expect(
          (await git('$home/src/app', ['branch', '--list', 'caldo/*'])).trim(),
          'caldo/0f1e2d3c',
        );
      });
    });

    group("a project's files", () {
      late String home;
      late String memory;

      Future<void> git(String dir, List<String> args) async {
        final r = await Process.run('git', [
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@t',
          ...args,
        ], workingDirectory: dir);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      setUp(() async {
        home = Directory.systemTemp.createTempSync('caldo_context').path;
        Directory('$home/src/app/lib').createSync(recursive: true);
        File('$home/src/app/CLAUDE.md').writeAsStringSync('An app.');
        await git('$home/src/app', ['init', '-q', '-b', 'main']);
        await git('$home/src/app', ['add', '.']);
        await git('$home/src/app', ['commit', '-qm', 'first']);
        Directory('$home/notes').createSync();
        File('$home/.claude/CLAUDE.md')
          ..createSync(recursive: true)
          ..writeAsStringSync('Mine.');
        memory = ContextFiles.memoryOf(home, '$home/src/app');
        Directory(memory).createSync(recursive: true);
        File('$memory/b.md').writeAsStringSync('B.');
        File('$memory/MEMORY.md').writeAsStringSync('- [B](b.md)');
      });
      tearDown(() => Directory(home).deleteSync(recursive: true));

      test("are what Claude reads, the user's own first", () async {
        // Claude names a folder's memory by its path.
        expect(
          ContextFiles.memoryOf('/home/a', '/home/a/dev/src/Caldo'),
          '/home/a/.claude/projects/-home-a-dev-src-Caldo/memory',
        );
        final mem = ContextFiles.shorten(home, memory);
        final files = await ContextFiles.read(home, [
          '~/src/app/lib',
          '~/notes',
          '~/nowhere',
        ]);
        expect(
          [for (final f in files) (f.kind, f.path, f.source, f.body)],
          [
            ('user', '~/.claude/CLAUDE.md', null, 'Mine.'),
            ('folder', '~/src/app/CLAUDE.md', '~/src/app/lib', 'An app.'),
            ('memory', '$mem/MEMORY.md', '~/src/app/lib', '- [B](b.md)'),
            ('memory', '$mem/b.md', '~/src/app/lib', 'B.'),
            // None yet: one to write is offered.
            ('folder', '~/notes/CLAUDE.md', '~/notes', null),
          ],
        );
        expect(files.any((f) => f.uncommitted), isFalse);

        // A chat's worktree reads its checkout's memory.
        await git('$home/src/app', ['worktree', 'add', '-q', '$home/tree']);
        final tree = await ContextFiles.read(home, ['~/tree']);
        expect(tree.map((f) => f.path), contains('$mem/b.md'));
      });

      test('are written only over what was read', () async {
        final read = await ContextFiles.read(home, ['~/src/app']);
        final claude = read.firstWhere((f) => f.kind == 'folder');
        final written = await ContextFiles.write(
          home,
          claude.path,
          body: 'An app in Dart.',
          was: claude.body,
        );
        expect(written.body, 'An app in Dart.');
        // Not committed: a chat's worktree doesn't see it yet.
        expect(written.uncommitted, isTrue);
        await expectLater(
          ContextFiles.write(home, claude.path, body: 'x', was: claude.body),
          throwsA(isA<ContextChanged>()),
        );
        expect(
          File('$home/src/app/CLAUDE.md').readAsStringSync(),
          'An app in Dart.',
        );

        // One not there yet is made.
        await ContextFiles.write(
          home,
          '~/notes/CLAUDE.md',
          body: 'Notes.',
          was: null,
        );
        expect(File('$home/notes/CLAUDE.md').readAsStringSync(), 'Notes.');

        // A memory is taken away; a CLAUDE.md is not.
        final mem = ContextFiles.shorten(home, '$memory/b.md');
        await ContextFiles.write(home, mem, body: null, was: 'B.');
        expect(File('$memory/b.md').existsSync(), isFalse);
        expect(
          () => ContextFiles.write(
            home,
            '~/notes/CLAUDE.md',
            body: null,
            was: 'Notes.',
          ),
          throwsArgumentError,
        );

        // Nothing else is written.
        for (final path in [
          '~/src/app/lib/a.dart',
          '~/.bashrc',
          '~/src/../.claude/CLAUDE.md',
          '/etc/CLAUDE.md',
          '~/.claude/projects/x/memory/../../../.bashrc',
        ]) {
          expect(
            () => ContextFiles.write(home, path, body: 'x', was: null),
            throwsArgumentError,
            reason: path,
          );
        }
      });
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

  group('the tab', () {
    test('groups chats by priority and promotes a newly finished turn', () {
      final now = DateTime.utc(2026, 11, 25);
      Chat chat(String id, ChatState state, int minutes, {int? pinned}) => Chat(
        id: id,
        agent: 'codex',
        state: state,
        updatedAt: now.add(Duration(minutes: minutes)),
        pinnedAt: pinned == null ? null : now.add(Duration(minutes: pinned)),
      );

      final chats = [
        chat('finished', ChatState.finished, 5),
        chat('limited', ChatState.limited, 4),
        chat('working', ChatState.running, 3),
        chat('your turn', ChatState.yourTurn, 1),
        chat('question', ChatState.asking, 2),
        chat('pinned earlier', ChatState.asking, 7, pinned: 0),
        chat('pinned later', ChatState.finished, 0, pinned: 1),
        chat('ready', ChatState.idle, 8),
      ];
      List<String> ids(Iterable<Chat> chats) => [
        for (final chat in Chat.listOrder(chats)) chat.id,
      ];

      expect(ids(chats), [
        'pinned later',
        'pinned earlier',
        'question',
        'your turn',
        'working',
        'limited',
        'ready',
        'finished',
      ]);
      expect(
        ids([
          for (final current in chats)
            if (current.id == 'working')
              chat('working', ChatState.finished, 9)
            else
              current,
        ]),
        [
          'pinned later',
          'pinned earlier',
          'question',
          'your turn',
          'limited',
          'ready',
          'working',
          'finished',
        ],
      );
    });

    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() {
      S.use('en');
      Agents.instance.workers = const [];
      Agents.instance.rules = const [];
      Agents.instance.projects = const [];
      Agents.instance.accounts = const [];
    });

    Future<void> pump(
      WidgetTester tester,
      String code,
      Widget home, {
      ThemeData? theme,
      bool wide = false,
    }) async {
      tester.view.physicalSize = wide
          ? const Size(1240, 780)
          : const Size(960, 1920);
      tester.view.devicePixelRatio = wide ? 1 : 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(code),
          supportedLocales: S.supported,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: theme ?? AppTheme.dark(AppAccent.presets.first),
          home: wide ? Desk(wide: true, child: home) : home,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('renames a chat from its header menu', (tester) async {
      const id = 'rename-chat';
      final row = <String, dynamic>{
        'id': id,
        'title': '',
        'prompt': '',
        'first_message_excerpt':
            'First message from the chat composer\nMore details',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'ended',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      final writes = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            Object result = const [];
            if (request.url.pathSegments.last == 'chats') {
              if (request.method == 'PATCH') {
                expect(request.url.queryParameters['id'], 'eq.$id');
                final fields = jsonDecode(request.body) as Map<String, dynamic>;
                writes.add(fields);
                row.addAll(fields);
                result = row;
              } else {
                result = [row];
              }
            }
            return http.Response(
              jsonEncode(result),
              200,
              headers: {'content-type': 'application/json'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      final dialog = find.byType(Dialog);
      final field = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      Future<void> openRename() async {
        await tester.tap(find.byTooltip(s.chatMore));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.chatRename));
        await tester.pumpAndSettle();
      }

      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(find.text('First message from the chat composer'), findsOneWidget);
      await openRename();
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        'First message from the chat composer',
      );
      await tester.enterText(field, '  A shorter title  ');
      await tester.tap(find.text(s.save));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.text('A shorter title'), findsOneWidget);
      expect(writes, [
        {'title': 'A shorter title'},
      ]);

      await openRename();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'A shorter title',
      );
      await tester.enterText(field, 'Discard this');
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(find.text('A shorter title'), findsOneWidget);
      expect(writes, hasLength(1));

      await openRename();
      await tester.enterText(field, ' ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.text('First message from the chat composer'), findsOneWidget);
      expect(writes.last, {'title': ''});
      expect(writes, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a right swipe reveals the stationary list or previous chat', (
      tester,
    ) async {
      final now = DateTime.now();
      Chat chat(String id, String title, {String? parent}) => Chat(
        id: id,
        title: title,
        parentId: parent,
        agent: 'claude',
        workerId: 'desk',
        state: ChatState.idle,
        inChat: true,
        updatedAt: now,
      );
      final agents = Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'desk',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [chat('p', 'Parent'), chat('c', 'Child', parent: 'p')]
        ..talksForTest = ((id) => TalkFeed.held(id, [
          for (var i = 1; i <= 20; i++)
            ChatItem(
              id: '$i',
              seq: i,
              kind: 'text',
              body: {
                'text': i == 20 ? '```\n${'long line ' * 20}\n```' : 'Reply $i',
              },
              at: now,
            ),
        ]));
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
      });
      await pump(tester, 'en', const AgentsScreen());

      Future<void> open(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      String shownChat() =>
          tester.widget<ChatScreen>(find.byType(ChatScreen)).chat;

      double chatLeft() => tester.getTopLeft(find.byType(ChatScreen).last).dx;
      final list = find.byType(AgentsScreen);
      Finder replyMessage() =>
          find.textContaining(RegExp(r'^Reply \d+$')).hitTestable().first;

      Future<void> flickRight() async {
        // Replay the shortest flick that moved the page in the phone recording.
        final finger = await tester.startGesture(
          tester.getCenter(replyMessage()),
        );
        for (final (ms, delta) in const [
          (7, Offset.zero),
          (16, Offset.zero),
          (24, Offset.zero),
          (33, Offset(3.7, -0.2)),
          (41, Offset(8.4, -2.0)),
          (49, Offset(10.5, -3.3)),
        ]) {
          await finger.moveBy(delta, timeStamp: Duration(milliseconds: ms));
          await tester.pump(const Duration(milliseconds: 8));
        }
        await finger.up(timeStamp: const Duration(milliseconds: 57));
        await tester.pumpAndSettle();
      }

      Future<void> swipeRight(Finder previousPage) async {
        expect(
          tester.widget<TalkView>(find.byType(TalkView).last).replyAction,
          isNotNull,
        );
        final finger = await tester.startGesture(
          tester.getCenter(replyMessage()),
        );
        await finger.moveBy(const Offset(40, 0));
        await tester.pump();
        expect(chatLeft(), closeTo(40 - kTouchSlop, 0.1));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await finger.moveBy(const Offset(100, 0));
        await tester.pump();
        const releasedAt = 140 - kTouchSlop;
        expect(chatLeft(), closeTo(releasedAt, 0.1));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await finger.up();
        await tester.pump();
        expect(chatLeft(), closeTo(releasedAt, 0.1));
        await tester.pump(const Duration(milliseconds: 16));
        expect(chatLeft(), inExclusiveRange(releasedAt, releasedAt + 8));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await tester.pump(const Duration(milliseconds: 120));
        expect(chatLeft(), inExclusiveRange(releasedAt + 8, 320));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await tester.pumpAndSettle();
      }

      await open('Child');
      expect(shownChat(), 'c');
      final code = find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      );
      final codeScroll = tester.state<ScrollableState>(
        find.descendant(of: code, matching: find.byType(Scrollable)),
      );
      final codeEnd = codeScroll.position.maxScrollExtent;
      codeScroll.position.jumpTo(codeEnd);
      await tester.pumpAndSettle();
      await tester.dragFrom(tester.getCenter(code), const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(codeScroll.position.pixels, lessThan(codeEnd));
      expect(shownChat(), 'c');

      final transcript = find.descendant(
        of: find.byType(TalkView),
        matching: find.byType(CustomScrollView),
      );
      final scroll = tester.widget<CustomScrollView>(transcript).controller!;
      final initialOffset = scroll.offset;
      await tester.dragFrom(const Offset(65, 320), const Offset(0, 170));
      await tester.pumpAndSettle();
      expect(scroll.offset, lessThan(initialOffset));

      final short = await tester.startGesture(const Offset(65, 320));
      await short.moveBy(
        const Offset(kTouchSlop - 1, 0),
        timeStamp: const Duration(milliseconds: 80),
      );
      await tester.pump();
      expect(chatLeft(), 0);
      await short.moveBy(
        const Offset(3, 0),
        timeStamp: const Duration(milliseconds: 96),
      );
      await tester.pump();
      expect(chatLeft(), closeTo(2, 0.1));
      await short.moveBy(
        const Offset(35 - kTouchSlop - 2, 0),
        timeStamp: const Duration(milliseconds: 144),
      );
      await tester.pump();
      const shortRelease = 35 - kTouchSlop;
      expect(chatLeft(), closeTo(shortRelease, 0.1));
      await short.up(timeStamp: const Duration(milliseconds: 152));
      await tester.pump();
      expect(chatLeft(), closeTo(shortRelease, 0.1));
      await tester.pump(const Duration(milliseconds: 60));
      expect(chatLeft(), inExclusiveRange(0, shortRelease));
      expect(tester.getTopLeft(list).dx, 0);
      await tester.pumpAndSettle();
      expect(chatLeft(), 0);
      await tester.dragFrom(const Offset(220, 320), const Offset(-140, 0));
      final returned = await tester.startGesture(const Offset(65, 320));
      await returned.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(chatLeft(), closeTo(140 - kTouchSlop, 0.1));
      await returned.moveBy(const Offset(-130, 0));
      await tester.pump();
      expect(chatLeft(), 0);
      await returned.up();
      await tester.pumpAndSettle();
      expect(chatLeft(), 0);

      final cancelled = await tester.startGesture(const Offset(65, 320));
      await cancelled.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(chatLeft(), closeTo(140 - kTouchSlop, 0.1));
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(shownChat(), 'c');
      expect(chatLeft(), 0);
      await swipeRight(list);
      expect(find.byType(AgentsScreen), findsOneWidget);

      await open('Parent');
      await open('Child');
      expect(shownChat(), 'c');
      await swipeRight(
        find.byWidgetPredicate((w) => w is ChatScreen && w.chat == 'p'),
      );
      expect(shownChat(), 'p');
      await swipeRight(list);
      expect(find.byType(AgentsScreen), findsOneWidget);

      await open('Child');
      await flickRight();
      expect(list, findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);

      final dispatcher = tester.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await open('Child');
      final reduced = await tester.startGesture(const Offset(65, 320));
      await reduced.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(chatLeft(), 0);
      await reduced.up();
      await tester.pumpAndSettle();
      expect(list, findsOneWidget);

      await open('Child');
      await flickRight();
      expect(list, findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);
    });

    testWidgets('reactions can be set, replaced and removed from messages', (
      tester,
    ) async {
      const id = 'chat-reactions';
      final now = DateTime.now().toIso8601String();
      final chat = {
        'id': id,
        'title': 'Reactions chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'finished',
        'updated_at': now,
      };
      final rows = [
        {
          'id': 'reply',
          'seq': 2,
          'kind': 'text',
          'body': {'text': 'Agent reply'},
          'at': now,
          'reaction': null,
          'reaction_version': 0,
        },
        {
          'id': 'u1',
          'seq': 1,
          'kind': 'user',
          'body': {'text': 'Sent message'},
          'at': now,
          'reaction': null,
          'reaction_version': 0,
        },
        {
          'id': 'legacy',
          'seq': 0,
          'kind': 'text',
          'body': {'text': 'Legacy reply'},
          'at': now,
        },
      ];
      final writes = <(String, String?)>[];
      var fail = false;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_items' && request.method == 'PATCH') {
              final query = request.url.queryParameters;
              expect(query['chat_id'], 'eq.$id');
              final row = rows.singleWhere(
                (row) => 'eq.${row['id']}' == query['id'],
              );
              final body = jsonDecode(request.body) as Map;
              expect(body.keys, ['reaction']);
              final emoji = body['reaction'] as String?;
              if (fail) {
                return http.Response(
                  '{"message":"Unavailable"}',
                  503,
                  request: request,
                );
              }
              writes.add((row['id'] as String, emoji));
              row['reaction'] = emoji;
              row['reaction_version'] = (row['reaction_version'] as int) + 1;
              return http.Response(
                jsonEncode({
                  'reaction': emoji,
                  'reaction_version': row['reaction_version'],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
                request: request,
              );
            }
            return http.Response(
              jsonEncode(switch (table) {
                'chat_items' => rows,
                'chats' => [chat],
                _ => [],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..chats = [Chat.fromJson(chat)]
        ..signedInForTest = true
        ..clientForTest = client;
      addTearDown(() async {
        agents
          ..chats = const []
          ..signedInForTest = null
          ..clientForTest = null;
        await client.dispose();
      });

      final s = S.forCode('en');
      final chip = find.byTooltip(s.chatReaction);
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      Future<void> pick(String emoji) => tap(
        find.ancestor(
          of: find.text(emoji),
          matching: find.byWidgetPredicate(
            (w) => w is IconButton && w.isSelected != null,
          ),
        ),
      );

      Future<void> open() async {
        await pump(tester, 'en', const ChatScreen(chat: id));
        await tester.runAsync(() async {
          for (
            var i = 0;
            i < 10 && find.text('Agent reply').evaluate().isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        expect(find.byType(TalkView), findsOneWidget);
        expect(
          tester.widget<TalkView>(find.byType(TalkView)).feed.items,
          hasLength(3),
        );
      }

      await open();
      await tap(find.text('Legacy reply'));
      expect(find.text('👍'), findsNothing);
      expect(find.text(s.chatCopy), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await tap(find.text('Agent reply'));
      await pick('👍');
      expect(chip, findsOneWidget);
      await tap(chip);
      await pick('❤️');
      expect(
        find.descendant(of: chip, matching: find.text('❤️')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await open();
      expect(
        find.descendant(of: chip, matching: find.text('❤️')),
        findsOneWidget,
      );
      await tap(chip);
      await pick('❤️');
      expect(chip, findsNothing);

      await tester.tap(
        find.text('Sent message'),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text(s.chatCopy), findsOneWidget);
      await pick('🎉');
      expect(chip, findsOneWidget);
      expect(writes, [
        ('reply', '👍'),
        ('reply', '❤️'),
        ('reply', null),
        ('u1', '🎉'),
      ]);

      fail = true;
      await tap(chip);
      await pick('👎');
      expect(find.text(s.chatReactionFailed), findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.text('🎉')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a saved Codex duplicate shows one weekly limit', (
      tester,
    ) async {
      final usage = ChatUsage.of({
        'limits': [
          limitRow('primary', 0.42, minutes: 10080),
          limitRow('secondary', 0.3, minutes: 10080),
        ],
      })!;
      final s = S.forCode('en');
      await pump(tester, 'en', Scaffold(body: AccountLimits(usage: usage)));
      expect(find.text(s.usageWeekly), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(limitsLine(s, usage), '${s.usageWeekShort} 42%');
    });

    testWidgets('lends the tab bar its plus for a new chat', (tester) async {
      final s = S.forCode('en');
      final now = DateTime.now();
      Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'a',
            workerId: 'w',
            agent: 'claude',
            title: 'Alpha',
            state: ChatState.ended,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        Agents.instance
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      final foot = BarFoot();
      await pump(
        tester,
        'en',
        BarRoom(height: BarRoom.room, foot: foot, child: const AgentsScreen()),
      );
      // The bar's plus, not one at the head's end.
      expect(find.byTooltip(s.newChat), findsNothing);
      expect(foot.open, isNotNull);
      foot.open!();
      await tester.pumpAndSettle();
      expect(find.byType(NewChatScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(NewChatScreen))).pop();
      await tester.pumpAndSettle();

      // Gone while chats are picked out, back once they are put down.
      await tester.longPress(find.text('Alpha'));
      await tester.pump();
      expect(foot.open, isNull);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(foot.open, isNotNull);

      await tester.pumpWidget(const SizedBox());
      foot.dispose();
    });

    testWidgets('subchat lines repaint when their colour changes', (
      tester,
    ) async {
      final now = DateTime.now();
      final agents = Agents.instance;
      agents
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'parent',
            workerId: 'w',
            agent: 'claude',
            title: 'Parent chat',
            state: ChatState.finished,
            updatedAt: now,
            projectColour: 'orange',
          ),
          Chat(
            id: 'child',
            workerId: 'w',
            agent: 'claude',
            title: 'Child chat',
            state: ChatState.finished,
            updatedAt: now,
            parentId: 'parent',
          ),
        ];
      final settings = SettingsProvider();
      addTearDown(() {
        settings.dispose();
        Look.current = Look.defaults;
        agents
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      await pump(
        tester,
        'en',
        ChangeNotifierProvider.value(
          value: settings,
          child: const AgentsScreen(),
        ),
      );
      final line = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == S.forCode('en').subchats &&
            widget.child is CustomPaint,
      );
      expect(line, findsOneWidget);
      final project = ListStyle.byId('orange').color.withValues(alpha: 0.7);
      expect(line, paints..path(color: project));

      const custom = Color(0xFF3366CC);
      final look = Look.defaults.withColour(
        Surface.subchatLines,
        Brightness.dark,
        custom,
      );
      await tester.runAsync(() => settings.update(look: look));
      await tester.pump();
      expect(line, paints..path(color: custom));

      await tester.runAsync(() => settings.update(look: Look.defaults));
      await tester.pump();
      expect(line, paints..path(color: project));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('chat rows keep their height when usage appears', (
      tester,
    ) async {
      final now = DateTime.now();
      Chat chat(String id, String title, ChatState state, {ChatUsage? usage}) =>
          Chat(
            id: id,
            workerId: 'w',
            agent: 'claude',
            title: title,
            state: state,
            updatedAt: now,
            usage: usage,
          );
      final agents = Agents.instance;
      agents
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          chat('held', 'Held chat', ChatState.waiting),
          chat(
            'started',
            'Started chat',
            ChatState.finished,
            usage: const ChatUsage(context: 2000, window: 10000),
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
      });

      await pump(tester, 'en', const AgentsScreen());
      double height(String title) => tester
          .getSize(
            find.ancestor(of: find.text(title), matching: find.byType(InkWell)),
          )
          .height;
      expect(height('Held chat'), height('Started chat'));
      expect(
        find.text(S.forCode('en').usageContextShort('20%')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('counts each chat\'s unread messages under its time', (
      tester,
    ) async {
      final now = DateTime.now();
      Chat chat(String id, String title) => Chat(
        id: id,
        workerId: 'w',
        agent: 'claude',
        title: title,
        state: ChatState.finished,
        updatedAt: now,
      );
      Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [chat('a', 'Alpha'), chat('b', 'Beta')];
      Agents.instance.unread.set('a', 3);
      addTearDown(() {
        Agents.instance
          ..signedInForTest = null
          ..chats = const [];
        Agents.instance.unread.set('a', 0);
      });
      await pump(tester, 'en', const AgentsScreen());
      final badge = find.text('3');
      expect(badge, findsOneWidget);
      // On the right, under the time.
      final time = find.text(Dates.time(now)).first;
      expect(
        tester.getCenter(badge).dy,
        greaterThan(tester.getBottomLeft(time).dy),
      );
      expect(
        (tester.getTopRight(badge).dx - tester.getTopRight(time).dx).abs(),
        lessThan(12),
      );
      // None on a chat read through.
      final beta = find.ancestor(
        of: find.text('Beta'),
        matching: find.byType(InkWell),
      );
      expect(find.descendant(of: beta, matching: find.text('0')), findsNothing);
      final otherRow = tester.widget(beta);
      final alpha = find.ancestor(
        of: find.text('Alpha'),
        matching: find.byType(InkWell),
      );
      final alphaHeight = tester.getSize(alpha).height;
      final betaTop = tester.getTopLeft(beta).dy;
      Agents.instance.unread.set('a', 7);
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);
      expect(tester.widget(beta), same(otherRow));

      Agents.instance.unread.set('a', 0);
      await tester.pumpAndSettle();
      expect(find.text('7'), findsNothing);
      expect(tester.getSize(alpha).height, alphaHeight);
      expect(tester.getTopLeft(beta).dy, betaTop);

      await tester.pumpWidget(const SizedBox());
    });

    for (final dark in [false, true]) {
      testWidgets('shows project color in ${dark ? 'dark' : 'light'} mode', (
        tester,
      ) async {
        final agents = Agents.instance;
        final now = DateTime.now();
        const colour = 'teal';
        const trackColour = Color(0xCC233F60);
        final brightness = dark ? Brightness.dark : Brightness.light;
        final previousLook = Look.current;
        Look.current = Look.defaults
            .withColour(Surface.islands, brightness, trackColour)
            .withColour(Surface.chatIslands, brightness, Colors.orange);
        addTearDown(() => Look.current = previousLook);
        agents
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'worker',
              name: 'Desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'shell', label: 'Shell')],
            ),
          ]
          ..projects = const [
            AgentProject(id: 'caldo', name: 'Caldo', colour: colour),
          ]
          ..chats = [
            Chat(
              id: 'a',
              title: 'Grouped chat',
              agent: 'shell',
              state: ChatState.ended,
              updatedAt: now,
              projectId: 'caldo',
            ),
            Chat(
              id: 'b',
              title: 'Ungrouped chat',
              agent: 'shell',
              state: ChatState.ended,
              updatedAt: now,
            ),
          ];
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..chats = const [];
        });

        final accent = AppAccent.presets.first;
        await pump(
          tester,
          'en',
          const AgentsScreen(),
          theme: dark ? AppTheme.dark(accent) : AppTheme.light(accent),
        );
        final grouped = find.text('Grouped chat');
        final ungrouped = find.text('Ungrouped chat');
        Color? background(Finder title) => tester
            .element(title)
            .findAncestorWidgetOfExactType<Material>()!
            .color;

        final palette = AppTheme.of(tester.element(grouped));
        // Rows on the ground, as a messenger lists its chats, not cards.
        expect(background(grouped), Colors.transparent);
        expect(background(ungrouped), Colors.transparent);
        final projectColour = ListStyle.byId(colour).color;
        final status = tester.widget<Text>(find.textContaining('Caldo · '));
        final spans = (status.textSpan! as TextSpan).children!;
        // Its project in the project's colour, its state, what runs it.
        expect(spans, hasLength(3));
        final project = spans.first as TextSpan;
        expect(project.text, 'Caldo · ');
        expect(
          project.style?.color,
          Color.lerp(projectColour, palette.text, 0.35),
        );
        // No bar beside it any more: the name carries the colour.
        expect(find.byKey(const ValueKey('projectBar')), findsNothing);
        // A tab for each project under the title, the chats listed lit.
        expect(find.text('All projects'), findsOneWidget);
        final track = find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.islands,
        );
        expect(
          SurfaceBox.drawnOf(tester.element(track), Surface.islands).colour,
          trackColour,
        );

        double timeRight(Finder title) => tester
            .getTopRight(
              find.descendant(
                of: find.ancestor(of: title, matching: find.byType(InkWell)),
                matching: find.text(Dates.time(now)),
              ),
            )
            .dx;
        // Times line up whether a chat has a project or not.
        expect(timeRight(grouped), timeRight(ungrouped));

        // A project's tab lists its chats alone, All every one again.
        await tester.tap(find.text('Caldo'));
        await tester.pump();
        expect(ungrouped, findsNothing);
        await tester.tap(find.text('All projects'));
        await tester.pump();
        expect(ungrouped, findsOneWidget);

        await tester.longPress(grouped);
        await tester.pump();
        // Picked, a row keeps its colour: only its logo is marked.
        expect(background(grouped), Colors.transparent);
        expect(background(ungrouped), Colors.transparent);
      });
    }

    testWidgets('names the computer only when there are two', (tester) async {
      final agents = Agents.instance;
      final now = DateTime.now();
      AgentWorker worker(String id, String name) => AgentWorker(
        id: id,
        name: name,
        home: '/home/someone',
        seenAt: now,
        dirs: const [],
        agents: const [AgentKind(id: 'shell', label: 'Shell')],
      );
      agents
        ..signedInForTest = true
        ..workers = [worker('w', 'Desk')]
        ..chats = [
          Chat(
            id: 'a',
            title: 'A chat',
            agent: 'shell',
            workerId: 'w',
            state: ChatState.ended,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Ended · Shell'), findsOneWidget);

      agents.workers = [worker('w', 'Desk'), worker('v', 'Laptop')];
      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Ended · Shell · Desk'), findsOneWidget);
    });

    testWidgets('checks a stale heartbeat before showing a chat as offline', (
      tester,
    ) async {
      final agents = Agents.instance;
      final wasLoaded = agents.loaded;
      final now = DateTime.now();
      final heartbeat = Completer<DateTime>();
      const id = 'worker';
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final rows = switch (request.url.pathSegments.last) {
              'workers' => [
                {
                  'id': id,
                  'name': 'Desk',
                  'seen_at': (await heartbeat.future).toIso8601String(),
                  'agents': [
                    {'id': 'shell', 'label': 'Shell'},
                  ],
                },
              ],
              'chats' => [
                {
                  'id': 'chat',
                  'title': 'Working chat',
                  'agent': 'shell',
                  'state': 'running',
                  'worker_id': id,
                  'updated_at': now.toIso8601String(),
                },
              ],
              _ => const [],
            };
            return http.Response(jsonEncode(rows), 200, request: request);
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..loaded = true
        ..workers = [
          AgentWorker(
            id: id,
            name: 'Desk',
            agents: const [],
            dirs: const [],
            seenAt: now.subtract(const Duration(minutes: 5)),
          ),
        ]
        ..chats = [
          Chat(
            id: 'chat',
            title: 'Working chat',
            agent: 'shell',
            state: ChatState.running,
            workerId: id,
            updatedAt: now,
          ),
        ];
      final shown = ValueNotifier(false);
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..loaded = wasLoaded
          ..chats = const [];
        shown.dispose();
        await client.dispose();
      });

      final loading = agents.load(recheckWorkers: true);
      await pump(tester, 'en', AgentsScreen(shown: shown));
      expect(find.text('Working chat'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsNothing);
      expect(find.textContaining('Offline'), findsNothing);

      heartbeat.complete(now);
      await loading;
      await tester.pump();
      expect(agents.error, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Working · Shell'), findsOneWidget);
    });

    testWidgets("a chat whose computer stopped answering says so", (
      tester,
    ) async {
      final agents = Agents.instance;
      final now = DateTime.now();
      AgentWorker desk(DateTime seen) => AgentWorker(
        id: 'worker',
        name: 'Desk',
        seenAt: seen,
        dirs: const [],
        agents: const [AgentKind(id: 'shell', label: 'Shell')],
      );
      agents
        ..signedInForTest = true
        ..workers = [desk(now.subtract(const Duration(minutes: 5)))]
        ..chats = [
          Chat(
            id: 'away-chat',
            title: 'Left working',
            agent: 'shell',
            workerId: 'worker',
            state: ChatState.running,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
      });

      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Offline · Shell'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);

      await pump(tester, 'en', const ChatScreen(chat: 'away-chat'));
      expect(find.text('Offline · Shell'), findsOneWidget);
      expect(
        find.textContaining('Desk has been offline since'),
        findsOneWidget,
      );

      // Back, it says how the chat stands again.
      agents
        ..workers = [desk(now)]
        ..load();
      await tester.pump();
      expect(find.text('Working · Shell'), findsOneWidget);
      expect(find.textContaining('has been offline'), findsNothing);
    });

    testWidgets('fetched history waits for the chat to finish sliding in', (
      tester,
    ) async {
      final now = DateTime.now();
      final row = {
        'id': 'sliding-chat',
        'title': 'Sliding chat',
        'agent': 'claude',
        'mode': 'chat',
        'state': 'finished',
        'worker_id': 'worker',
        'updated_at': now.toIso8601String(),
      };
      var requestedHistory = false;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_items') requestedHistory = true;
            final rows = switch (table) {
              'chats' => [row],
              'chat_items' => [
                {
                  'id': 'tool',
                  'seq': 2,
                  'kind': 'tool',
                  'body': {'name': 'Shell', 'done': false},
                },
                {
                  'id': 'old',
                  'seq': 1,
                  'kind': 'text',
                  'body': {'text': 'Fetched reply'},
                },
                {
                  'id': 'edited-reply',
                  'seq': 0,
                  'kind': 'text',
                  'body': {'text': 'Earlier reply'},
                  'reaction': '👍',
                  'reaction_version': 1,
                },
              ],
              _ => const [],
            };
            return http.Response(
              jsonEncode(rows),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      await pump(
        tester,
        'en',
        Builder(
          builder: (context) => TextButton(
            onPressed: () => openChat(context, 'sliding-chat'),
            child: const Text('Open chat'),
          ),
        ),
      );
      await tester.tap(find.text('Open chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(requestedHistory, isTrue);
      expect(find.text('Fetched reply'), findsNothing);
      final talk = tester.widget<TalkView>(find.byType(TalkView));
      talk.feed
        ..said('Local message', 'local')
        ..hearItem({
          'id': 'tool',
          'seq': 2,
          'kind': 'tool',
          'body': {'name': 'Shell', 'done': true, 'output': 'Finished'},
        })
        ..hearItem({
          'id': 'edited-reply',
          'seq': 0,
          'kind': 'text',
          'body': {'text': 'New version of the reply'},
        });
      await tester.pump();
      expect(find.text('Local message'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(
        talk.feed.items.map((item) => item.text),
        contains('Fetched reply'),
      );
      expect(find.text('Fetched reply'), findsOneWidget);
      final tool = talk.feed.items.singleWhere((item) => item.id == 'tool');
      final reply = talk.feed.items.singleWhere(
        (item) => item.id == 'edited-reply',
      );
      expect(reply.text, 'New version of the reply');
      expect(reply.reaction?.emoji, '👍');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(client.realtime.disconnect);
      expect(tool.body, {'name': 'Shell', 'done': true, 'output': 'Finished'});
    });

    testWidgets('the chat fades behind its floating islands and message field', (
      tester,
    ) async {
      const insets = FakeViewPadding(top: 90, bottom: 72);
      tester.view.viewPadding = insets;
      tester.view.padding = insets;
      const ground = Color(0xFF1B2433);
      const islandBase = Color(0x33111112);
      const islandEffect = Color(0xCC233F60);
      const messageBar = Color(0xFF542871);
      final previousLook = Look.current;
      Look.current = Look.defaults
          .withColour(Surface.ground, Brightness.dark, ground)
          .withColour(Surface.islands, Brightness.dark, Colors.green)
          .withColour(Surface.chatIslands, Brightness.dark, islandBase)
          .withColour(Surface.messageBar, Brightness.dark, messageBar)
          .withEffects(Surface.chatIslands, [
            Effect(EffectKind.blur, const {'radius': 12.0}),
            Effect(EffectKind.color, {'colour': islandEffect.toARGB32()}),
            Effect(EffectKind.noise, const {'noise': 0.12}),
          ]);
      addTearDown(() => Look.current = previousLook);
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..talksForTest = ((chat) => TalkFeed.held(chat, [
          ChatItem(
            id: 'hello',
            seq: 1,
            kind: 'text',
            body: const {'text': 'Hello'},
            at: now,
          ),
        ]))
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'floating',
            title: 'Floating',
            agent: 'claude',
            workerId: 'worker',
            inChat: true,
            state: ChatState.idle,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
      });
      await pump(tester, 'en', const ChatScreen(chat: 'floating'));
      // The talk runs up under the islands, kept clear at rest by its padding.
      final head = tester.getRect(
        find.ancestor(of: find.text('Floating'), matching: find.byType(Island)),
      );
      final talk = tester.getRect(find.byType(TalkView));
      expect(talk.top, lessThan(head.top));
      expect(
        tester.widget<TalkView>(find.byType(TalkView)).padding.top,
        greaterThanOrEqualTo(head.bottom - talk.top),
      );
      // Each uses the in-chat surface for its own fill and effects.
      for (final island in tester.widgetList<Island>(find.byType(Island))) {
        expect(island.surface, Surface.chatIslands);
        expect(island.onGround, isTrue);
      }
      final headSurface = find.descendant(
        of: find.ancestor(
          of: find.text('Floating'),
          matching: find.byType(Island),
        ),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.chatIslands,
        ),
      );
      expect(
        SurfaceBox.drawnOf(
          tester.element(headSurface),
          Surface.chatIslands,
        ).colour,
        islandBase,
      );
      final viewport = find.descendant(
        of: find.byType(TalkView),
        matching: find.byType(CustomScrollView),
      );
      final screen = tester.getRect(find.byType(ChatScreen));
      expect(tester.getRect(viewport).top, screen.top);
      expect(head.top, greaterThanOrEqualTo(screen.top + 30));
      final bottom = screen.bottom;
      expect(tester.getRect(viewport).bottom, closeTo(bottom, 1));
      final field = find.byType(TextField);
      final fieldBounds = tester.getRect(field);
      expect(fieldBounds.bottom, lessThan(bottom - 24));

      final topFade = find.byWidgetPredicate((w) => w is EdgeFade && w.atTop);
      final bottomFade = find.byWidgetPredicate(
        (w) => w is EdgeFade && !w.atTop,
      );
      final topBounds = tester.getRect(topFade);
      final bottomBounds = tester.getRect(bottomFade);
      expect(topBounds.top, screen.top);
      expect(topBounds.bottom, greaterThan(head.bottom));
      expect(bottomBounds.top, lessThan(fieldBounds.top));
      expect(bottomBounds.bottom, bottom);
      final islands = Color.alphaBlend(
        islandBase,
        Color.alphaBlend(islandEffect, ground),
      );
      for (final (fade, inner, edge, colour) in [
        (topFade, Alignment.bottomCenter, Alignment.topCenter, islands),
        (bottomFade, Alignment.topCenter, Alignment.bottomCenter, messageBar),
      ]) {
        final paint = find.descendant(
          of: fade,
          matching: find.byType(DecoratedBox),
        );
        expect(paint.hitTestable(), findsNothing);
        final box =
            tester.widget<DecoratedBox>(paint).decoration as BoxDecoration;
        final gradient = box.gradient! as LinearGradient;
        expect(gradient.begin, inner);
        expect(gradient.end, edge);
        expect(gradient.colors, [
          colour.withValues(alpha: 0),
          colour.withValues(alpha: 0.8),
        ]);
      }

      // The bottom fade stays behind the field as the keyboard lifts it.
      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      tester.view.padding = const FakeViewPadding(top: 90);
      await tester.pump();
      final lift = fieldBounds.bottom - tester.getRect(field).bottom;
      expect(lift, closeTo(176, 1));
      expect(tester.getRect(bottomFade), bottomBounds.translate(0, -lift));
      expect(tester.getRect(topFade), topBounds);
      tester.view.resetViewInsets();
      tester.view.padding = insets;
      await tester.pump();

      agents.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Desk',
          seenAt: now.subtract(const Duration(minutes: 5)),
          dirs: const [],
          agents: const [AgentKind(id: 'claude', label: 'Claude')],
        ),
      ];
      await agents.load();
      await tester.pump();

      final notice = find.textContaining('Desk has been offline since');
      expect(notice, findsOneWidget);
      expect(bottomFade, findsNothing);
      expect(tester.widget<TalkView>(find.byType(TalkView)).bottomOverlap, 0);
      expect(
        tester.getRect(viewport).bottom,
        lessThan(tester.getRect(notice).top),
      );
    });

    Future<TalkFeed> sendWhileAway(
      WidgetTester tester, {
      int status = 201,
      Future<int>? answer,
      bool workerOnline = false,
      ChatState initialState = ChatState.running,
      Map<String, Object?> Function()? readChat,
    }) async {
      final now = DateTime.now();
      final feed = TalkFeed.held('away-talk', const []);
      final agents = Agents.instance
        ..signedInForTest = true
        ..talksForTest = ((_) => feed)
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: workerOnline
                ? now
                : now.subtract(const Duration(minutes: 5)),
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'away-talk',
            title: 'Left working',
            agent: 'claude',
            workerId: 'worker',
            session: 'opened-session',
            inChat: true,
            // Its worker went mid-turn: the row still says so.
            state: initialState,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
        agents.draftOf('away-talk').value = '';
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatScreen(chat: 'away-talk'));
      // Set once the screen is up, so the list's own reads stay off.
      final sent = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            if (request.method == 'GET' && readChat != null) {
              return http.Response(
                jsonEncode([
                  if (request.url.path == '/rest/v1/chats') readChat(),
                ]),
                200,
                request: request,
              );
            }
            if (request.url.path == '/rest/v1/chat_in') {
              final row = jsonDecode(request.body) as Map<String, dynamic>;
              if (row['kind'] == 'line') sent.add(row);
            }
            final code = request.method == 'POST' && answer != null
                ? await answer
                : status;
            return http.Response('', code, request: request);
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await client.dispose();
      });

      // Nobody is there to stop: the button is Send, not Stop.
      expect(find.byTooltip(s.chatInterrupt), findsNothing);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Still there?');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip(s.chatSendNow));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      if (answer == null) expect(sent.map((r) => r['data']), ['Still there?']);
      return feed;
    }

    for (final accepted in [true, false]) {
      testWidgets(
        'Send replaces Finished immediately and handles ${accepted ? 'a missed final broadcast' : 'a failed insert'}',
        (tester) async {
          final response = Completer<int>();
          final row = <String, Object?>{
            'id': 'away-talk',
            'agent': 'claude',
            'title': 'Left working',
            'worker_id': 'worker',
            'mode': 'chat',
            'session': 'opened-session',
            'state': 'finished',
          };
          final feed = await sendWhileAway(
            tester,
            answer: response.future,
            workerOnline: true,
            initialState: ChatState.finished,
            readChat: () => row,
          );
          final s = S.forCode('en');
          Finder status(String label) =>
              find.textContaining(label, findRichText: true);
          expect(status(s.chatFinished), findsNothing);
          expect(status('${s.chatRunning} · '), findsOneWidget);
          expect(find.byTooltip(s.chatInterrupt), findsOneWidget);
          expect(find.byIcon(Icons.schedule_rounded), findsNothing);
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            isEmpty,
          );

          await tester.runAsync(() async {
            response.complete(accepted ? 201 : 400);
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
          expect(status(s.chatSending), findsNothing);
          if (accepted) {
            expect(status(s.chatFinished), findsNothing);
            expect(status(s.chatMessageQueued), findsNothing);
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);
            // The live worker state arrives before the persistent chat row.
            feed.state.value = 'running';
            await tester.pump();
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(status(s.chatMessageQueued), findsNothing);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);

            final agents = Agents.instance;
            final before = agents.chat('away-talk')!.updatedAt;
            Future<void> refreshAt(DateTime at) async {
              row['updated_at'] = at.toUtc().toIso8601String();
              await tester.runAsync(agents.load);
              await tester.pump();
            }

            // A read of the same row must leave the live state in place.
            await refreshAt(before);
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);

            // Both the persisted Running row and Finished broadcast were
            // missed. The newer row reports the same state as at the tap.
            await refreshAt(before.add(const Duration(seconds: 1)));
            expect(status('${s.chatRunning} · '), findsNothing);
            expect(status(s.chatFinished), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsNothing);
            expect(find.byTooltip(s.chatSendNow), findsOneWidget);
          } else {
            expect(status(s.chatFinished), findsOneWidget);
            expect(status(s.chatSendFailed), findsOneWidget);
            expect(find.text('Still there?'), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets('sends to a chat whose worker is away', (tester) async {
      await sendWhileAway(tester);
      expect(
        find.textContaining('Desk has been offline since'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testWidgets('puts a message that could not be sent back in the field', (
      tester,
    ) async {
      await sendWhileAway(tester, status: 500);
      expect(find.text(S.forCode('en').chatSendFailed), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Still there?',
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('keeps a failed message ahead of what was typed since', (
      tester,
    ) async {
      final failure = Completer<int>();
      await sendWhileAway(tester, answer: failure.future);
      await tester.enterText(find.byType(TextField), 'Next one');
      await tester.runAsync(() async {
        failure.complete(500);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Still there?\nNext one',
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('keeps a failed message for a chat left before it failed', (
      tester,
    ) async {
      final failure = Completer<int>();
      await sendWhileAway(tester, answer: failure.future);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        failure.complete(500);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      expect(Agents.instance.draftOf('away-talk').value, 'Still there?');
    });

    test('words shown before the worker has them are pending, and can be '
        'taken back until it writes them', () {
      final feed = TalkFeed.held('c', const []);
      addTearDown(feed.dispose);
      feed.said('Hello', 'k1');
      expect(feed.items.single.id, 'uk1');
      expect(TalkFeed.pending(feed.items.single), isTrue);
      feed.unsaid('k1');
      expect(feed.items, isEmpty);

      feed
        ..said('Again', 'k2')
        ..hearItem({
          'id': 'uk2',
          'seq': 4,
          'kind': 'user',
          'body': {'text': 'Again'},
        })
        ..unsaid('k2');
      expect(feed.items.single.id, 'uk2');
      expect(TalkFeed.pending(feed.items.single), isFalse);
    });

    group('a line over a chat\'s channel', () {
      late List<http.Request> requests;
      late int insertStatus;
      late Completer<void>? firstInsert;
      late List<Map<String, dynamic>> queued;
      late SupabaseClient client;

      setUp(() {
        requests = [];
        insertStatus = 201;
        firstInsert = null;
        queued = [];
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          // No socket: broadcasts fall back to REST, where they are seen.
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            requests.add(request);
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              if ((jsonDecode(request.body) as Map)['data'] == 'First') {
                await firstInsert?.future;
              }
              return http.Response('', insertStatus, request: request);
            }
            if (path == '/rest/v1/chat_in') {
              return http.Response(jsonEncode(queued), 200, request: request);
            }
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        Agents.instance.clientForTest = client;
      });

      tearDown(() async {
        Agents.instance.clientForTest = null;
        await client.dispose();
      });

      bool broadcast(http.Request r) => r.url.path.endsWith('/api/broadcast');
      bool inserted(http.Request r) =>
          r.url.path == '/rest/v1/chat_in' && r.method == 'POST';

      test('is broadcast only after its row is kept', () async {
        final feed = Agents.instance.talk('c-ok');
        await Agents.instance.line('c-ok', 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final insert = requests.indexWhere(inserted);
        final cast = requests.indexWhere(broadcast);
        expect(insert, isNonNegative);
        expect(cast, greaterThan(insert));
        expect(TalkFeed.pending(feed.items.single), isTrue);
        feed.dispose();
      });

      test(
        'a second input waits for the first insert in the same chat',
        () async {
          final gate = firstInsert = Completer<void>();
          final first = Agents.instance.line('ordered', 'First');
          final second = Agents.instance.line('ordered', 'Second');
          await Future<void>.delayed(Duration.zero);
          expect(requests.where(inserted), hasLength(1));
          gate.complete();
          await Future.wait([first, second]);
          final rows = requests
              .where(inserted)
              .map((r) => jsonDecode(r.body) as Map)
              .toList();
          expect(rows.map((r) => r['data']), ['First', 'Second']);
          expect(rows.map((r) => r['key']).toSet(), hasLength(2));
        },
      );

      test('is never broadcast, and taken back, when its row fails', () async {
        insertStatus = 500;
        final feed = Agents.instance.talk('c-fail');
        await expectLater(
          Agents.instance.line('c-fail', 'Hi', over: feed),
          throwsA(anything),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(requests.where(broadcast), isEmpty);
        expect(feed.items, isEmpty);
        feed.dispose();
      });

      /// A line sent, its chat left and opened again (the queue read then,
      /// without it), and only then its row kept, or refused.
      Future<TalkFeed> reopenedWhileSending(String chat, int status) async {
        const session = {
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        };
        final answer = Completer<int>();
        final held = client;
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              return http.Response('', await answer.future, request: request);
            }
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        await held.dispose();
        await client.auth.recoverSession(jsonEncode(session));
        Agents.instance.clientForTest = client;

        final feed = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(feed.loaded, isTrue);
        final sending = Agents.instance.line(chat, 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(feed.items, hasLength(1));
        feed.dispose();
        final again = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        answer.complete(status);
        if (status < 300) {
          await sending;
        } else {
          await expectLater(sending, throwsA(anything));
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return again;
      }

      test(
        'one refused after its chat is left is not shown on reopening',
        () async {
          final again = await reopenedWhileSending('c-refused', 500);
          expect(again.items, isEmpty);
          again.dispose();
          // Nor once that feed is left and the chat opened once more.
          final more = Agents.instance.talk('c-refused');
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(more.items, isEmpty);
          more.dispose();
        },
      );

      test(
        'one kept after its chat is left shows in the chat reopened',
        () async {
          final again = await reopenedWhileSending('c-kept', 201);
          expect(again.items.single.text, 'Hi');
          expect(TalkFeed.pending(again.items.single), isTrue);
          again.dispose();
        },
      );
      test('one kept after its chat is left shows when opened later, its row '
          'taken by its worker meanwhile', () async {
        const chat = 'c-taken';
        final answer = Completer<int>();
        final held = client;
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              return http.Response('', await answer.future, request: request);
            }
            // The queue read on opening: its row is gone already.
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        await held.dispose();
        await client.auth.recoverSession(
          jsonEncode({
            'access_token': 'token',
            'token_type': 'bearer',
            'user': {'id': 'me'},
          }),
        );
        Agents.instance.clientForTest = client;

        final feed = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final sending = Agents.instance.line(chat, 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final key = feed.items.single.id.substring(1);
        // Left before its row was kept: nothing of it to keep.
        feed.dispose();
        answer.complete(201);
        await sending;

        final again = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(again.items.single.id, 'u$key');
        expect(TalkFeed.pending(again.items.single), isTrue);
        // Written back: once only, and not on its way any more.
        again.hearItem({
          'id': 'u$key',
          'seq': 3,
          'kind': 'user',
          'body': {'text': 'Hi'},
        });
        again.dispose();
        final more = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(more.items.single.id, 'u$key');
        expect(TalkFeed.pending(more.items.single), isFalse);
        more.dispose();
      });

      test('still waiting is shown again when the chat is reopened', () async {
        final feed = Agents.instance.talk('c-away');
        await Agents.instance.line('c-away', 'Hi', over: feed);
        final key = feed.items.single.id.substring(1);
        feed.dispose();
        // The row the worker has not taken yet.
        queued = [
          {
            'id': 1,
            'chat_id': 'c-away',
            'kind': 'line',
            'data': 'Hi',
            'key': key,
            'created_at': '2026-12-07T10:00:00Z',
          },
        ];
        final again = Agents.instance.talk('c-away');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(again.items.single.text, 'Hi');
        expect(again.items.single.id, 'u$key');
        expect(TalkFeed.pending(again.items.single), isTrue);
        again.dispose();
      });
    });

    Future<void> checkDraftPhoto(
      WidgetTester tester, {
      required bool expanded,
    }) async {
      const photo = Attachment(
        file: 'picked/photo.png',
        name: 'photo.png',
        mime: 'image/png',
      );
      final dir = Directory.systemTemp.createTempSync('caldo_chat_photo');
      final attachments = Attachments.instance;
      final previousDir = attachments.dir;
      attachments.dir = dir.path;
      addTearDown(() {
        attachments.dir = previousDir;
        dir.deleteSync(recursive: true);
      });
      attachments.fileOf(photo)!
        ..createSync(recursive: true)
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
            'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
          ),
        );
      const picker = MethodChannel('caldo/attachments');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(picker, (call) async {
        if (call.method == 'galleryPage') {
          return {'access': 'none', 'photos': [], 'more': false};
        }
        expect(call.method, 'pick');
        expect(call.arguments, {'from': 'files'});
        return {
          'attached': [photo.toJson()],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

      const id = 'draft-photo-chat';
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'shell', label: 'Shell', files: true)],
          ),
        ]
        ..chats = [
          Chat(
            id: id,
            workerId: 'worker',
            agent: 'shell',
            title: 'Draft photo',
            state: ChatState.running,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
        agents.draftOf(id).value = '';
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatScreen(chat: id));
      // A terminal resize can follow the chip appearing. It is the only
      // network call allowed while previewing an attachment.
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            expect(request.url.path, '/rest/v1/chat_in');
            expect(jsonDecode(request.body)['kind'], 'size');
            return http.Response('', 201, request: request);
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await client.dispose();
      });
      await tester.tap(find.byTooltip(s.chatAttachFiles));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachFile));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      const draft = 'My draft\nSecond line\nThird line';
      await tester.enterText(field, draft);
      await tester.pump();
      if (expanded) {
        await tester.tap(find.byTooltip(s.chatExpandComposer));
        await tester.pumpAndSettle();
      }
      expect(tester.widget<TextField>(field).expands, expanded);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);

      expect(find.text(photo.name), findsAtLeastNWidgets(1));
      expect(find.byType(Image), findsNothing);
      expect(find.byType(InteractiveViewer), findsNothing);

      await tester.tap(find.byTooltip(s.delete).last);
      await tester.pumpAndSettle();
      expect(find.text(photo.name), findsNothing);
      expect(find.text(draft), findsOneWidget);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }

    for (final expanded in [false, true]) {
      testWidgets(
        'shows a draft photo as a removable filename in the ${expanded ? 'expanded' : 'compact'} composer',
        (tester) => checkDraftPhoto(tester, expanded: expanded),
      );
    }

    testWidgets('shows a task chat as its task until it starts', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'task-chat';
      Chat chat(ChatState state) => Chat(
        id: id,
        agent: 'claude',
        inChat: true,
        title: 'Queued task',
        taskUuid: 'task',
        state: state,
        preface: 'Original instructions',
        prompt: 'Original instructions\n\nTask from Caldo: Queued task',
        updatedAt: DateTime.now(),
      );
      agents.chats = [chat(ChatState.waiting)];
      addTearDown(() => agents.chats = const []);
      await pump(tester, 'en', const ChatScreen(chat: id));
      final s = S.forCode('en');
      // No Edit button: the card itself is tapped to edit.
      expect(find.text(s.chatEditTask), findsNothing);
      final edit = find.byKey(const ValueKey('heldTask'));
      expect(edit, findsOneWidget);
      expect(find.text('Original instructions'), findsOneWidget);
      expect(find.text(s.chatStartNow), findsOneWidget);

      await tester.tap(edit);
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(
        tester.widget<TextField>(fields.first).controller!.text,
        'Queued task',
      );
      expect(
        tester.widget<TextField>(fields.last).controller!.text,
        'Original instructions',
      );
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();

      // Queued for its worker: still editable, no longer to be started.
      agents.chats = [chat(ChatState.asked)];
      await agents.load();
      await tester.pump();
      expect(edit, findsOneWidget);
      expect(find.text(s.chatStartNow), findsNothing);

      agents.chats = [chat(ChatState.running)];
      await agents.load();
      await tester.pump();
      expect(edit, findsNothing);
    });

    testWidgets('a held chat queues messages until explicitly started', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'held-chat';
      final row = {
        'id': id,
        'title': 'Held chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'waiting',
        'prompt': 'Held chat',
        'updated_at': DateTime.now().toIso8601String(),
      };
      // What reached the server, in order: input left for the worker and
      // changes to the chat's row.
      final sent = <String>[];
      final secondSaved = Completer<void>();
      final startSaved = Completer<void>();
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (request.method == 'POST' && table == 'chat_in') {
              final fields = jsonDecode(request.body) as Map<String, dynamic>;
              expect(fields['chat_id'], id);
              sent.add('${fields['kind']} ${fields['data']}');
              if (fields['data'] == 'Two more') await secondSaved.future;
              return http.Response('', 201, request: request);
            }
            if (request.method == 'PATCH') {
              expect(table, 'chats');
              expect(request.url.queryParameters['id'], 'eq.$id');
              final fields = jsonDecode(request.body) as Map<String, dynamic>;
              if (fields.containsKey('state')) {
                expect(request.url.queryParameters['state'], 'eq.waiting');
                sent.add('state ${fields['state']}');
                await startSaved.future;
              } else {
                expect(
                  request.url.queryParameters['state'],
                  'in.("waiting","new")',
                );
                expect(fields.keys, ['prompt']);
                if (row['state'] == 'running') {
                  return http.Response('[]', 200, request: request);
                }
              }
              row.addAll(fields.cast<String, String>());
            }
            return http.Response(
              jsonEncode(table == 'chats' ? [row] : []),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }

      await pump(tester, 'en', const ChatScreen(chat: id));
      await settle();
      final s = S.forCode('en');
      Finder said(String text) =>
          find.descendant(of: find.byType(TalkView), matching: find.text(text));
      // Told its title, that is the message it stands as having been sent.
      expect(find.byKey(const ValueKey('heldTask')), findsNothing);
      expect(said('Held chat'), findsOneWidget);
      expect(find.byKey(const ValueKey('heldStart')), findsOneWidget);

      // A tap on it edits it as the task it was made as.
      final todo = find.byType(TextField).last;
      final save = find.text(s.save);
      await tester.tap(said('Held chat'));
      await tester.pumpAndSettle();
      expect(find.text(s.chatEditTask), findsOneWidget);
      expect(tester.widget<TextField>(todo).controller!.text, '');
      await tester.enterText(todo, '  Original message  ');
      await tester.tap(save);
      await settle();
      expect(row['state'], 'waiting');
      expect(row['prompt'], 'Original message');
      expect(said('Original message'), findsOneWidget);
      expect(said('Held chat'), findsNothing);

      // Emptied again, it is told its title once more.
      await tester.tap(said('Original message'));
      await tester.pumpAndSettle();
      await tester.enterText(todo, '');
      await tester.tap(save);
      await settle();
      expect(row['prompt'], 'Held chat');
      expect(said('Held chat'), findsOneWidget);

      await tester.tap(said('Held chat'));
      await tester.pumpAndSettle();
      await tester.enterText(todo, 'Too late');
      row['state'] = 'running';
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(row['prompt'], 'Held chat');
      expect(find.text(s.chatFirstMessageClosed), findsOneWidget);
      expect(tester.widget<TextField>(todo).controller!.text, 'Too late');
      Navigator.of(tester.element(todo)).pop();
      ScaffoldMessenger.of(tester.element(todo)).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      row['state'] = 'waiting';

      // Sending clears the composer and leaves the chat waiting.
      final field = find.byType(TextField);
      final start = find.byKey(const ValueKey('heldStart'));
      final stopStart = find.byTooltip(s.chatStop);
      await tester.enterText(field, 'One more');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await settle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(said('One more'), findsOneWidget);
      expect(
        tester.getTopLeft(said('Held chat')).dy,
        lessThan(tester.getTopLeft(said('One more')).dy),
      );
      expect(sent, ['line One more']);
      expect(stopStart, findsNothing);
      expect(start, findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(said('One more'), findsOneWidget);
      await tester.enterText(field, 'Two more');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump();
      expect(said('Two more'), findsOneWidget);
      expect(sent, ['line One more', 'line Two more']);
      expect(agents.chat(id)?.state, ChatState.waiting);

      // Explicit Start waits for messages already being saved.
      await tester.tap(start);
      await tester.pump();
      expect(stopStart, findsOneWidget);
      expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
      expect(sent, ['line One more', 'line Two more']);
      expect(agents.chat(id)?.state, ChatState.waiting);
      secondSaved.complete();
      await tester.pump();
      expect(sent, ['line One more', 'line Two more', 'state new']);
      startSaved.complete();
      await settle();
      expect(agents.chat(id)?.state, ChatState.asked);
      expect(find.byKey(const ValueKey('heldStart')), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      final status = find.textContaining('Starting… ·', findRichText: true);
      expect(status, findsOneWidget);
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        s.chatStartRequested,
      );
      expect(stopStart, findsOneWidget);

      // The opening can still be stopped while the worker has yet to claim it.
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(status, findsOneWidget);
      expect(stopStart, findsOneWidget);
      expect(find.byKey(const ValueKey('heldStart')), findsNothing);
      expect(sent, hasLength(3));

      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(stopStart, findsOneWidget);
      await tester.enterText(field, 'While queued');
      await tester.pump();
      expect(status, findsOneWidget);
      await tester.tap(find.byTooltip(s.chatSendNow));
      await settle();
      expect(sent, hasLength(4));
      expect(sent.last, 'line While queued');
      expect(stopStart, findsOneWidget);

      row['state'] = 'running';
      row['session'] = 'opened-session';
      await tester.runAsync(agents.load);
      await tester.pump();
      expect(agents.chat(id)?.state, ChatState.running);
      expect(stopStart, findsNothing);
      expect(status, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final claimed in [false, true]) {
      testWidgets(
        'Stop during Start reaches the worker before the start response (claimed: $claimed)',
        (tester) async {
          final id = 'stop-starting-$claimed';
          final s = S.forCode('en');
          final agents = Agents.instance;
          final row = {
            'id': id,
            'agent': 'codex',
            'mode': 'chat',
            'state': 'waiting',
            'prompt': 'Held chat',
            'updated_at': DateTime.now().toIso8601String(),
          };
          final startSaved = Completer<void>();
          final writes = <String>[];
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                final table = request.url.pathSegments.last;
                if (request.method == 'PATCH' && table == 'chats') {
                  final state = jsonDecode(request.body)['state'] as String;
                  writes.add(state);
                  expect(request.url.queryParameters['id'], 'eq.$id');
                  if (state == 'new') {
                    expect(request.url.queryParameters['state'], 'eq.waiting');
                    await startSaved.future;
                    row['state'] = 'new';
                    return http.Response(
                      jsonEncode([row]),
                      200,
                      request: request,
                    );
                  }
                  expect(state, 'ended');
                  expect(request.url.queryParameters['state'], 'eq.new');
                  if (claimed) {
                    row['state'] = 'running';
                    return http.Response('[]', 200, request: request);
                  }
                  row['state'] = 'ended';
                  return http.Response(
                    jsonEncode([row]),
                    200,
                    request: request,
                  );
                }
                if (request.method == 'POST' && table == 'chat_in') {
                  final body = jsonDecode(request.body) as Map;
                  expect(body['chat_id'], id);
                  expect(body['data'], 'startup');
                  writes.add(body['kind'] as String);
                  return http.Response('', 201, request: request);
                }
                return http.Response(
                  jsonEncode(table == 'chats' ? [row] : []),
                  200,
                  request: request,
                );
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..chats = [Chat.fromJson(row)];
          addTearDown(() async {
            agents
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });

          await pump(tester, 'en', ChatScreen(chat: id));
          await tester.tap(find.byTooltip(s.chatStartNow));
          await tester.pump();
          await tester.tap(find.byTooltip(s.chatStop));
          await tester.pump();
          expect(writes, ['new', 'stop']);
          expect(find.byTooltip(s.chatStopping), findsOneWidget);

          startSaved.complete();
          await tester.pumpAndSettle();
          expect(writes, ['new', 'stop', 'ended']);
          if (claimed) {
            expect(find.byTooltip(s.chatStopping), findsOneWidget);
          } else {
            expect(agents.chat(id)?.state, ChatState.ended);
            expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
            expect(
              find.textContaining('Starting…', findRichText: true),
              findsNothing,
            );
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final (caseName, errorCode, column) in [
      ('current schema', null, null),
      ('legacy schema cache', 'PGRST204', 'delivery_issue'),
      ('legacy database schema', '42703', 'delivery_issue'),
      ('another missing column', 'PGRST204', 'key'),
    ]) {
      testWidgets('Stop targets a delayed restart on $caseName', (
        tester,
      ) async {
        final id = 'cancel-delayed-restart-$caseName';
        final s = S.forCode('en');
        final feed = TalkFeed.held(id, const []);
        final agents = Agents.instance
          ..talksForTest = ((_) => feed)
          ..chats = [
            Chat(
              id: id,
              agent: 'codex',
              inChat: true,
              state: ChatState.ended,
              updatedAt: DateTime.now(),
            ),
          ];
        await pump(tester, 'en', ChatScreen(chat: id));
        final startSaved = Completer<void>();
        final commands = <Map<String, dynamic>>[];
        final retired = <String>[];
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: MockClient((request) async {
              expect(request.url.path, '/rest/v1/chat_in');
              if (request.method == 'DELETE') {
                retired.add(request.url.queryParameters['key']!);
                return http.Response('', 204, request: request);
              }
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              commands.add(body);
              if (body['kind'] == 'start') await startSaved.future;
              if (body.containsKey('delivery_issue') && errorCode != null) {
                return http.Response(
                  jsonEncode({
                    'code': errorCode,
                    'message': "Column '$column' of 'chat_in' does not exist",
                  }),
                  400,
                  request: request,
                );
              }
              return http.Response('', 201, request: request);
            }),
          ),
        ))!;
        agents.clientForTest = client;
        addTearDown(() async {
          agents
            ..talksForTest = null
            ..clientForTest = null
            ..chats = const [];
          await client.dispose();
        });

        expect(find.byType(TextField), findsOneWidget);
        await tester.tap(find.byTooltip(s.chatStartNow));
        await tester.pump();
        expect(commands.single['kind'], 'start');
        await tester.tap(find.byTooltip(s.chatStop));
        await tester.pump();
        final unsupported = column == 'delivery_issue';
        final failed = errorCode != null && !unsupported;
        expect(
          find.byTooltip(s.chatStopping),
          failed ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(s.chatStopRequestFailed),
          failed ? findsOneWidget : findsNothing,
        );
        expect(commands, hasLength(2));
        final opening = commands.first['key'];
        final cancellation = commands.last;
        expect(cancellation['kind'], 'stop');
        expect(cancellation['data'], 'startup/$opening');
        expect(cancellation['delivery_issue'], 'startup');

        startSaved.complete();
        await tester.pumpAndSettle();
        if (failed) {
          expect(commands, hasLength(2));
        } else {
          expect(commands, hasLength(3));
          expect(commands.last['kind'], 'stop');
          expect(commands.last['data'], cancellation['data']);
          expect(commands.last, isNot(contains('delivery_issue')));
        }
        expect(retired, [if (errorCode == null) 'eq.${cancellation['key']}']);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    for (final outcome in ['finished', 'waiting', 'rejected']) {
      testWidgets(
        'Stop acknowledges the tap when the request outcome is $outcome',
        (tester) async {
          const id = 'stop-feedback';
          final accepted = outcome != 'rejected';
          final s = S.forCode('en');
          final feed = TalkFeed.held(id, const []);
          final agents = Agents.instance
            ..talksForTest = ((_) => feed)
            ..chats = [
              Chat(
                id: id,
                agent: 'codex',
                inChat: true,
                session: 'opened-session',
                state: ChatState.running,
                updatedAt: DateTime.now(),
              ),
            ];
          await pump(tester, 'en', const ChatScreen(chat: id));
          final saved = Completer<void>();
          final commands = <String>[];
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              httpClient: MockClient((request) async {
                expect(request.url.path, '/rest/v1/chat_in');
                commands.add(jsonDecode(request.body)['kind'] as String);
                await saved.future;
                return http.Response(
                  '',
                  accepted ? 201 : 400,
                  request: request,
                );
              }),
            ),
          ))!;
          agents.clientForTest = client;
          addTearDown(() async {
            agents
              ..talksForTest = null
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });

          final stop = find.byTooltip(s.chatInterrupt);
          await tester.tap(stop);
          await tester.pump();
          final pending = find.byTooltip(s.chatStopping);
          expect(stop, findsNothing);
          expect(pending, findsOneWidget);
          await tester.tap(pending, warnIfMissed: false);
          expect(commands, ['interrupt']);

          saved.complete();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          if (accepted) {
            expect(pending, findsOneWidget);
            expect(find.byType(SnackBar), findsOneWidget);
            expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
            expect(find.byIcon(Icons.schedule_rounded), findsNothing);
            expect(stop, findsNothing);
            await tester.enterText(find.byType(TextField), 'Next message');
            await tester.pump();
            expect(find.byTooltip(s.chatSendNow), findsOneWidget);
            await tester.enterText(find.byType(TextField), '');
            if (outcome == 'finished') {
              feed.state.value = 'your_turn';
              await tester.pump();
              expect(find.byTooltip(s.chatStopping), findsNothing);
              expect(find.byTooltip(s.chatSendNow), findsOneWidget);
            } else {
              await tester.pump(const Duration(seconds: 10));
              expect(find.byTooltip(s.chatStopping), findsNothing);
              expect(stop, findsOneWidget);
            }
          } else {
            expect(find.text(s.chatStopRequestFailed), findsOneWidget);
            expect(stop, findsOneWidget);
          }
          expect(commands, ['interrupt']);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    Future<void> openBegun(
      WidgetTester tester, {
      List<Map<String, dynamic>> items = const [],
      String id = 'begun-chat',
      List<String>? sent,
      FutureOr<bool> Function()? refuseSend,
      List<Attachment> files = const [],
      FutureOr<http.Response?> Function(http.Request)? respond,
      bool wide = false,
      bool acceptsFiles = false,
    }) async {
      final agents = Agents.instance;
      final now = DateTime.now().toIso8601String();
      final worker = {
        'id': 'w',
        'name': 'Desk',
        'seen_at': now,
        'agents': [
          {'id': 'codex', 'label': 'Codex', 'files': true, 'talks': true},
        ],
      };
      final row = {
        'id': id,
        'title': 'Begun chat',
        'agent': 'codex',
        if (acceptsFiles) 'worker_id': 'w',
        'mode': 'chat',
        // Taken by its worker, which has not said it back yet.
        'state': 'running',
        'prompt': 'Do it',
        'created_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      };
      final client = (await tester.runAsync(() async {
        final client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            if (respond != null) {
              final response = await respond(request);
              if (response != null) return response;
            }
            final table = request.url.pathSegments.last;
            if (table == 'chat_in' && request.method == 'POST') {
              sent?.add(jsonDecode(request.body)['data'] as String);
              if (await refuseSend?.call() == true) {
                return http.Response(
                  '{"message":"Unavailable"}',
                  503,
                  request: request,
                );
              }
            }
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [row],
                'chat_items' => items,
                'workers' when acceptsFiles => [worker],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        );
        if (files.isNotEmpty || acceptsFiles) {
          await client.auth.recoverSession(
            jsonEncode({
              'access_token': 'token',
              'token_type': 'bearer',
              'user': {'id': 'me'},
            }),
          );
        }
        return client;
      }))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      if (acceptsFiles) agents.workers = [AgentWorker.fromJson(worker)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });
      await pump(
        tester,
        'en',
        ChatScreen(chat: id, files: files),
        wide: wide,
      );
      // Running, it shows a spinner that never settles.
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Finder saidInTalk(String text) =>
        find.descendant(of: find.byType(TalkView), matching: find.text(text));

    final draftField = find.byType(TextField);

    TextEditingController draftOf(WidgetTester tester) =>
        tester.widget<TextField>(draftField).controller!;

    Future<void> formatSelection(
      WidgetTester tester,
      String words,
      String action,
    ) async {
      final draft = draftOf(tester);
      final start = draft.text.indexOf(words);
      draft.selection = TextSelection(
        baseOffset: start,
        extentOffset: start + words.length,
      );
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      editable.showToolbar();
      await tester.pump();
      final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      toolbar.buttonItems!
          .singleWhere((item) => item.label == action)
          .onPressed!();
      await tester.pump();
    }

    Future<void> sendDraft(WidgetTester tester) async {
      await tester.tap(find.byTooltip(S.forCode('en').chatSendNow));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a left swipe quotes the message and keeps the draft', (
      tester,
    ) async {
      const id = 'swipe-to-reply';
      const incoming = 'Which option should I use?';
      const outgoing = 'Show me the options';
      const draft = 'Use the second option.';
      final sent = <String>[];
      await openBegun(
        tester,
        id: id,
        sent: sent,
        items: [
          {
            'id': 'u1',
            'seq': 1,
            'kind': 'user',
            'body': {'text': outgoing},
          },
          {
            'id': 'a1',
            'seq': 2,
            'kind': 'text',
            'body': {'text': incoming},
          },
          {
            'id': 'a2',
            'seq': 3,
            'kind': 'text',
            'body': {'text': '```\n${'long line ' * 20}\n```'},
          },
        ],
      );
      final quote = Agents.instance.replyDraftOf(id);
      final agent = saidInTalk(incoming);
      final center = tester.getCenter(agent);
      final code = find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      );
      final codeScroll = tester.state<ScrollableState>(
        find.descendant(of: code, matching: find.byType(Scrollable)),
      );
      await tester.drag(code, const Offset(-100, 0));
      await tester.pump();
      expect(codeScroll.position.pixels, greaterThan(0));
      expect(quote.value, isNull);

      await tester.drag(agent, const Offset(-32, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(quote.value, isNull);

      final cancelled = await tester.startGesture(center);
      await cancelled.moveBy(const Offset(-80, 0));
      await tester.pump();
      expect(tester.getCenter(agent).dx, lessThan(center.dx));
      expect(quote.value, isNull);
      await cancelled.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(quote.value, isNull);
      expect(tester.getCenter(agent).dx, center.dx);

      await tester.enterText(draftField, draft);
      await tester.drag(saidInTalk(outgoing), const Offset(-80, 0));
      await tester.pump();
      expect(quote.value, outgoing);
      expect(draftOf(tester).text, draft);

      tester.widget<TextField>(draftField).focusNode!.unfocus();
      await tester.pump();
      await tester.drag(agent, const Offset(-80, 0));
      await tester.pump();
      expect(quote.value, incoming);
      expect(draftOf(tester).text, draft);
      expect(tester.widget<TextField>(draftField).focusNode!.hasFocus, isTrue);
      await sendDraft(tester);
      expect(sent, ['> $incoming\n\n$draft']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'a legacy agent bubble can be quoted, canceled and sent again',
      (tester) async {
        final s = S.forCode('en');
        final sent = <String>[];
        var refuseSend = true;
        final at = DateTime.now().toIso8601String();
        const question = 'Which option should I use?';
        const response = 'Use the second option.';
        await openBegun(
          tester,
          id: 'reply-to-agent',
          sent: sent,
          refuseSend: () => refuseSend,
          items: [
            {
              'id': 'u1',
              'seq': 1,
              'kind': 'user',
              'at': at,
              'body': {'text': 'Show me the options'},
            },
            {
              'id': 'a1',
              'seq': 2,
              'kind': 'text',
              'at': at,
              'body': {'text': '$question\nI found three.'},
            },
          ],
        );
        final agent = saidInTalk('$question\nI found three.');
        final outgoing = saidInTalk('Show me the options');
        final incomingBubble = find.ancestor(
          of: agent,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SurfaceBox && widget.surface == Surface.chatCards,
          ),
        );
        final outgoingBubble = find.ancestor(
          of: outgoing,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SurfaceBox && widget.surface == Surface.bubble,
          ),
        );
        expect(incomingBubble, findsOneWidget);
        expect(outgoingBubble, findsOneWidget);
        expect(
          tester.getRect(incomingBubble).left,
          lessThan(tester.getRect(outgoingBubble).left),
        );

        Future<void> reply() async {
          await tester.tap(agent);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text(s.chatCopy), findsOneWidget);
          await tester.tap(find.text(s.chatReply));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text(question), findsOneWidget);
          expect(
            tester.widget<TextField>(draftField).focusNode!.hasFocus,
            isTrue,
          );
        }

        await tester.enterText(draftField, response);
        await reply();
        expect(draftOf(tester).text, response);
        final cancel = MaterialLocalizations.of(
          tester.element(draftField),
        ).cancelButtonLabel;
        await tester.tap(find.byTooltip(cancel));
        await tester.pump();
        expect(find.text(question), findsNothing);
        expect(draftOf(tester).text, response);

        await reply();
        const delivery = '> $question\n> I found three.\n\n$response';
        await sendDraft(tester);
        expect(sent, [delivery]);
        expect(find.text(s.chatSendFailed), findsOneWidget);
        expect(find.text(question), findsOneWidget);
        expect(draftOf(tester).text, response);
        ScaffoldMessenger.of(tester.element(draftField)).hideCurrentSnackBar();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        refuseSend = false;
        await sendDraft(tester);
        expect(sent, [delivery, delivery]);
        expect(draftOf(tester).text, isEmpty);
        expect(find.text(s.chatReply), findsNothing);
        expect(saidInTalk(response), findsOneWidget);
        expect(saidInTalk('$question\nI found three.'), findsNWidgets(2));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('a delayed reply failure keeps the newer quote and draft', (
      tester,
    ) async {
      final s = S.forCode('en');
      final failure = Completer<bool>();
      final sent = <String>[];
      var firstSend = true;
      const a = 'Question about the first file';
      const b = 'Question about the second file';
      const answerA = 'Use the old version.';
      const answerB = 'Use the new version.';
      await openBegun(
        tester,
        id: 'delayed-reply-failure',
        sent: sent,
        refuseSend: () {
          if (!firstSend) return false;
          firstSend = false;
          return failure.future;
        },
        items: [
          for (final (i, question) in [a, b].indexed)
            {
              'id': 'question-$i',
              'seq': i + 1,
              'kind': 'text',
              'body': {'text': question},
            },
        ],
      );

      Future<void> replyTo(String question, String answer) async {
        await tester.tap(saidInTalk(question));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text(s.chatReply));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.enterText(draftField, answer);
        await tester.pump();
      }

      await replyTo(a, answerA);
      await sendDraft(tester);
      const first = '> $a\n\n$answerA';
      const second = '> $b\n\n$answerB';
      expect(sent, [first]);

      await replyTo(b, answerB);
      await tester.runAsync(() async {
        failure.complete(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(draftOf(tester).text, answerB);
      expect(Agents.instance.replyDraftOf('delayed-reply-failure').value, b);
      expect(find.text(answerA), findsOneWidget);
      expect(find.text(s.chatSendFailed), findsOneWidget);

      ScaffoldMessenger.of(tester.element(draftField)).hideCurrentSnackBar();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip(s.chatRetrySend));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(sent, [first, first]);
      expect(find.byTooltip(s.chatRetrySend), findsNothing);
      expect(draftOf(tester).text, answerB);
      expect(Agents.instance.replyDraftOf('delayed-reply-failure').value, b);

      await sendDraft(tester);
      expect(sent, [first, first, second]);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Send clears attachments and restores a failed draft', (
      tester,
    ) async {
      final s = S.forCode('en');
      const id = 'delayed-attachment-reply';
      const a = 'Attach the first file';
      const b = 'Attach the second file';
      const caption = 'Here is the first file.';
      const attachment = Attachment(
        file: 'picked/example.txt',
        name: 'example.txt',
        mime: 'text/plain',
        size: 7,
      );
      final files = Attachments.instance;
      final originalDir = files.dir;
      final temp = Directory.systemTemp.createTempSync('caldo_reply_upload');
      files.dir = temp.path;
      final copy = files.fileOf(attachment)!
        ..createSync(recursive: true)
        ..writeAsStringSync('example');
      addTearDown(() {
        files.dir = originalDir;
        if (copy.existsSync()) copy.deleteSync();
        if (copy.parent.existsSync()) copy.parent.deleteSync();
        temp.deleteSync();
      });

      final uploads = [Completer<http.Response>(), Completer<http.Response>()];
      final started = [Completer<void>(), Completer<void>()];
      final deliveries = <Map<String, dynamic>>[];
      var attempts = 0;
      const storagePath = '/storage/v1/object/chat-files/me/$id/picked';
      await openBegun(
        tester,
        id: id,
        files: const [attachment],
        items: [
          for (final (i, question) in [a, b].indexed)
            {
              'id': 'message-$i',
              'seq': i + 1,
              'kind': 'text',
              'body': {'text': question},
            },
        ],
        respond: (request) {
          if (request.method == 'POST' && request.url.path == storagePath) {
            final i = attempts++;
            started[i].complete();
            return uploads[i].future;
          }
          if (request.method == 'POST' &&
              request.url.path == '/rest/v1/chat_in') {
            deliveries.add(jsonDecode(request.body) as Map<String, dynamic>);
          }
          return null;
        },
      );

      Future<void> openMenu(String message) async {
        await tester.tap(saidInTalk(message));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      await openMenu(a);
      await tester.tap(find.text(s.chatReply));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(draftField, caption);
      await tester.pump();
      final cancel = find.byTooltip(
        MaterialLocalizations.of(tester.element(draftField)).cancelButtonLabel,
      );
      final cancelButton = find.ancestor(
        of: cancel,
        matching: find.byType(IconButton),
      );

      await sendDraft(tester);
      await tester.runAsync(
        () => started[0].future.timeout(const Duration(seconds: 5)),
      );
      expect(deliveries, isEmpty);
      expect(cancelButton, findsNothing);
      expect(
        find.descendant(
          of: find.byType(ChatComposer),
          matching: find.text(attachment.name),
        ),
        findsNothing,
      );
      expect(draftOf(tester).text, isEmpty);
      expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
      expect(find.byIcon(Icons.schedule_rounded), findsNothing);
      await openMenu(b);
      expect(find.text(s.chatCopy), findsOneWidget);
      // A new quote cannot replace the one being sent.
      expect(find.widgetWithText(ListTile, s.chatReply), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.drag(saidInTalk(b), const Offset(-80, 0));
      await tester.pump();
      expect(Agents.instance.replyDraftOf(id).value, isNull);

      await tester.runAsync(() async {
        uploads[0].complete(http.Response('{"message":"Unavailable"}', 500));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(find.text(s.chatFilesFailed), findsOneWidget);
      expect(deliveries, isEmpty);
      expect(copy.existsSync(), isTrue);
      expect(find.text(attachment.name), findsOneWidget);
      expect(draftOf(tester).text, caption);
      expect(Agents.instance.replyDraftOf(id).value, a);
      expect(tester.widget<IconButton>(cancelButton).onPressed, isNotNull);
      ScaffoldMessenger.of(tester.element(draftField)).hideCurrentSnackBar();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await sendDraft(tester);
      await tester.runAsync(
        () => started[1].future.timeout(const Duration(seconds: 5)),
      );
      await tester.runAsync(() async {
        uploads[1].complete(http.Response('{"Key":"me/$id/picked"}', 200));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(deliveries.single['data'], '> $a\n\n$caption');
      expect(deliveries.single['files'], [
        {
          'key': '$id/picked',
          'name': attachment.name,
          'mime': attachment.mime,
          'size': attachment.size,
        },
      ]);
      expect(find.byTooltip(s.delete), findsNothing);
      expect(draftOf(tester).text, isEmpty);
      expect(Agents.instance.replyDraftOf(id).value, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Linux clipboard images stage for Send and text still pastes normally',
      (tester) async {
        const id = 'linux-clipboard-chat';
        const channel = MethodChannel('caldo/attachments');
        const name = 'clipboard.png';
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
          'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
        );
        final temp = Directory.systemTemp.createTempSync('caldo_clipboard');
        final attachments = Attachments.instance;
        final previousDir = attachments.dir;
        attachments.dir = temp.path;
        File? copy;
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
          attachments.dir = previousDir;
          if (copy?.existsSync() == true) copy!.deleteSync();
          if (copy?.parent.existsSync() == true) copy!.parent.deleteSync();
          temp.deleteSync();
        });

        Map<String, Object>? clipboard = {'mime': 'image/png', 'bytes': png};
        var imageReads = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'readClipboardImage');
          expect(call.arguments, Agents.largestFile);
          imageReads++;
          return clipboard;
        });
        var textReads = 0;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method != 'Clipboard.getData') return null;
          textReads++;
          return {'text': ' plus text'};
        });

        final inbox = <Map<String, dynamic>>[];
        await openBegun(
          tester,
          id: id,
          wide: true,
          acceptsFiles: true,
          respond: (request) {
            if (request.method != 'POST') return null;
            final path = request.url.path;
            if (path.startsWith('/storage/v1/object/chat-files/me/$id/')) {
              return http.Response('{"Key":"me/$id/upload"}', 200);
            }
            if (path == '/rest/v1/chat_in') {
              inbox.add(jsonDecode(request.body) as Map<String, dynamic>);
            }
            return null;
          },
        );

        Future<void> paste() async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }

        final draft = Agents.instance.attachmentDraftOf(id);
        await tester.enterText(draftField, 'Caption');
        await tester.pump();
        await paste();
        expect(imageReads, 1);
        // The channel is mocked, while the staged copy uses real file I/O.
        for (var i = 0; i < 50 && draft.value.files.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(draft.value.files, hasLength(1));
        copy = attachments.fileOf(draft.value.files.single)!;
        expect(copy.readAsBytesSync(), png);
        final preview = find.widgetWithText(ChatAttachmentChip, name);
        expect(
          tester.widget<ChatAttachmentChip>(preview).image,
          isA<FileImage>(),
        );
        expect(draftOf(tester).text, 'Caption');
        expect(textReads, 0);
        expect(
          tester.widget<TextField>(draftField).focusNode!.hasFocus,
          isTrue,
        );
        expect(inbox, isEmpty);

        clipboard = null;
        await paste();
        await tester.pump();
        expect(draftOf(tester).text, 'Caption plus text');
        expect(textReads, 1);

        clipboard = {'mime': 'image/png', 'tooBig': true};
        await paste();
        await tester.pump();
        expect(find.text(S.forCode('en').chatFileTooBig(name)), findsOneWidget);
        expect(draft.value.files, hasLength(1));
        expect(textReads, 1);

        await sendDraft(tester);
        expect(draft.value.files, isEmpty);
        expect(inbox.single['data'], 'Caption plus text');
        expect(
          (inbox.single['files'] as List).single,
          containsPair('name', name),
        );
        expect(
          (inbox.single['files'] as List).single,
          containsPair('mime', 'image/png'),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    for (final reducedMotion in [false, true]) {
      testWidgets(
        'sending moves the draft into its bubble with reduced motion $reducedMotion',
        (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: reducedMotion);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await openBegun(tester, id: 'lift-message-$reducedMotion');
          tester.view.viewInsets = FakeViewPadding(
            bottom: 180 * tester.view.devicePixelRatio,
          );
          const words = 'Lift this draft';
          await tester.enterText(draftField, words);
          await tester.pump();
          final draft = tester.getTopLeft(draftField);
          await tester.tap(find.byTooltip(S.forCode('en').chatSendNow));
          await tester.pump();

          final message = saidInTalk(words);
          expect(message, findsOneWidget);
          expect(draftOf(tester).text, isEmpty);
          final start = tester.getTopLeft(message);
          await tester.pump(const Duration(milliseconds: 60));
          final midway = tester.getTopLeft(message);
          await tester.pump(const Duration(milliseconds: 150));
          final rest = tester.getTopLeft(message);
          if (reducedMotion) {
            expect(start, rest);
            expect(midway, rest);
          } else {
            expect(start.dx, closeTo(draft.dx + 16, 1));
            expect(start.dy, closeTo(draft.dy + 14, 1));
            expect(midway.dx, greaterThan(start.dx));
            expect(midway.dx, lessThan(rest.dx));
            expect(midway.dy, lessThan(start.dy));
            expect(midway.dy, greaterThan(rest.dy));
          }
          expect(rest.dy, lessThan(tester.getTopLeft(draftField).dy));
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets(
      'wide Linux chat floats its composer and Enter sends',
      (tester) async {
        const ground = Color(0xFF1B2433);
        const messageBar = Color(0x80542871);
        final previousLook = Look.current;
        Look.current = Look.defaults
            .withColour(Surface.ground, Brightness.dark, ground)
            .withColour(Surface.messageBar, Brightness.dark, messageBar)
            .withEffects(Surface.messageBar, const []);
        addTearDown(() => Look.current = previousLook);
        final sent = <String>[];
        await openBegun(tester, id: 'linux-composer', sent: sent, wide: true);

        final talk = find.byType(TalkView);
        final view = find.descendant(
          of: talk,
          matching: find.byType(CustomScrollView),
        );
        final screen = tester.getRect(find.byType(ChatScreen));
        final fade = find.byWidgetPredicate(
          (w) => w is EdgeFade && w.surface == Surface.messageBar,
        );
        expect(tester.widget<TalkView>(talk).bottomOverlap, greaterThan(0));
        expect(tester.getRect(view).bottom, closeTo(screen.bottom, 1));
        expect(tester.getRect(fade).bottom, screen.bottom);
        expect(
          tester.getRect(fade).top,
          lessThan(tester.getRect(draftField).top),
        );
        final paint = find.descendant(
          of: fade,
          matching: find.byType(DecoratedBox),
        );
        final decoration =
            tester.widget<DecoratedBox>(paint).decoration as BoxDecoration;
        final tint = Color.alphaBlend(messageBar, ground);
        expect((decoration.gradient! as LinearGradient).colors, [
          tint.withValues(alpha: 0),
          tint.withValues(alpha: 0.8),
        ]);
        expect(paint.hitTestable(), findsNothing);
        expect(find.byType(Island), findsNWidgets(3));
        expect(
          tester
              .widgetList<Island>(find.byType(Island))
              .every((i) => i.onGround),
          isTrue,
        );

        await tester.enterText(draftField, 'From Linux');
        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        });
        await tester.pump();
        expect(sent, ['From Linux']);
        expect(draftOf(tester).text, isEmpty);
        expect(saidInTalk('From Linux'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('formats a selected chat draft and sends its Markdown', (
      tester,
    ) async {
      final sent = <String>[];
      await openBegun(tester, id: 'formatted-draft', sent: sent);
      await tester.enterText(draftField, 'Please review this');
      await formatSelection(tester, 'review', S.forCode('en').chatBold);
      final controller = draftOf(tester);
      expect(controller.text, 'Please **review** this');
      expect(controller.selection.textInside(controller.text), 'review');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(controller.text, 'Please ***review*** this');

      await sendDraft(tester);
      expect(sent, ['Please ***review*** this']);
      expect(controller.text, isEmpty);
      final words = tester.widget<Text>(saidInTalk('Please review this'));
      final emphasis = textRuns(
        words.textSpan,
      ).singleWhere((run) => run.$1 == 'review').$2;
      expect(emphasis.fontWeight, FontWeight.w700);
      expect(emphasis.fontStyle, FontStyle.italic);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final (label, original, source) in [
      ('an interior backtick', 'a`b', '``a`b``'),
      ('backticks at the edges', '`a``', '``` `a`` ```'),
      ('backticks across lines', 'a`b\n``c', '``a`b``\n``` ``c ```'),
    ]) {
      testWidgets('renders code with $label after composing and sending', (
        tester,
      ) async {
        final sent = <String>[];
        await openBegun(tester, id: 'code-$label', sent: sent);
        await tester.enterText(draftField, original);
        await formatSelection(tester, original, S.forCode('en').chatCode);
        expect(draftOf(tester).text, source);
        await sendDraft(tester);
        expect(sent, [source]);
        final bubble = tester.widget<Text>(saidInTalk(original));
        expect([
          for (final (text, style) in textRuns(bubble.textSpan))
            if (style.fontFamily == MarkdownText.mono) text,
        ], original.split('\n'));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    for (final (label, bold, selected, following, source, styled) in [
      (
        'a leading tilde',
        false,
        '~5 minutes',
        '\nStill here',
        '~~\\~5 minutes~~\nStill here',
        '~5 minutes',
      ),
      ('an asterisk on its own line', true, '*', '', r'**\***', '*'),
      (
        'tildes across lines',
        false,
        '~first\nlast~',
        '',
        '~~\\~first~~\n~~last\\~~~',
        '~first\nlast~',
      ),
      (
        'an escaped asterisk',
        true,
        r'already \*',
        '',
        r'**already \***',
        'already *',
      ),
      ('a trailing backslash', true, r'path\', '', r'**path\\**', r'path\'),
    ]) {
      testWidgets('formats $label without hiding it', (tester) async {
        final sent = <String>[];
        final s = S.forCode('en');
        final original = '$selected$following';
        await openBegun(tester, id: 'literal-delimiter', sent: sent);
        await tester.enterText(draftField, original);
        await formatSelection(
          tester,
          selected,
          bold ? s.chatBold : s.chatStrike,
        );
        await sendDraft(tester);

        final visible = '$styled$following';
        final bubble = tester.widget<Text>(saidInTalk(visible));
        final runs = textRuns(bubble.textSpan).toList();
        expect([
          for (final (words, style) in runs)
            if (bold
                ? style.fontWeight == FontWeight.w700
                : style.decoration == TextDecoration.lineThrough)
              words,
        ], styled.split('\n'));
        expect(sent, [source]);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('formatting toggles keep nested styles and literal escapes', (
      tester,
    ) async {
      final s = S.forCode('en');
      await openBegun(tester, id: 'formatting-toggles');
      await tester.enterText(draftField, '*one*');
      await formatSelection(tester, '*one*', s.chatBold);
      expect(draftOf(tester).text, '***one***');
      await formatSelection(tester, 'one', s.chatBold);
      expect(draftOf(tester).text, '*one*');
      await formatSelection(tester, '*one*', s.chatItalic);
      expect(draftOf(tester).text, 'one');

      await tester.enterText(draftField, '~5 minutes');
      await formatSelection(tester, '~5 minutes', s.chatStrike);
      final draft = draftOf(tester);
      expect(draft.selection.textInside(draft.text), r'\~5 minutes');
      await formatSelection(tester, r'\~5 minutes', s.chatStrike);
      expect(draft.text, r'\~5 minutes');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final outerBold in [true, false]) {
      final (outer, inner) = outerBold
          ? ('bold', 'italic')
          : ('italic', 'bold');
      testWidgets('renders $inner inside $outer after composing and sending', (
        tester,
      ) async {
        final sent = <String>[];
        final s = S.forCode('en');
        await openBegun(tester, id: 'nested-$outer', sent: sent);
        await tester.enterText(draftField, 'one two');
        await formatSelection(
          tester,
          'one two',
          outerBold ? s.chatBold : s.chatItalic,
        );
        await formatSelection(
          tester,
          'two',
          outerBold ? s.chatItalic : s.chatBold,
        );
        final source = outerBold ? '**one *two***' : '*one **two***';
        expect(draftOf(tester).text, source);
        await sendDraft(tester);
        expect(sent, [source]);
        final bubble = tester.widget<Text>(saidInTalk('one two'));
        final runs = textRuns(bubble.textSpan).toList();
        expect(runs.map((run) => run.$1), ['one ', 'two']);
        expect(runs.first.$2.fontWeight, outerBold ? FontWeight.w700 : null);
        expect(runs.first.$2.fontStyle, outerBold ? null : FontStyle.italic);
        expect(runs.last.$2.fontWeight, FontWeight.w700);
        expect(runs.last.$2.fontStyle, FontStyle.italic);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('uses the custom send colour with or without a draft', (
      tester,
    ) async {
      Finder button() => find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.sendButton,
      );
      Color? accentOf() => tester
          .widget<Material>(
            find.descendant(of: button(), matching: find.byType(Material)),
          )
          .color;

      // As built, the raised grey it always was.
      await openBegun(tester, id: 'send-button');
      expect(button(), findsOneWidget);
      final context = tester.element(button());
      expect(
        SurfaceBox.drawnOf(context, Surface.sendButton).colour,
        AppTheme.of(context).panelHi,
      );
      final field = find.byType(TextField).last;
      await tester.enterText(field, 'Go on');
      await tester.pump();
      expect(accentOf(), Theme.of(context).colorScheme.primary);
      await tester.pumpWidget(const SizedBox.shrink());

      // Its own colour and effects, set apart from the menus'.
      const colour = Color(0xFFFFFFC0);
      final noise = Effect(EffectKind.noise);
      Look.current = Look.defaults
          .withColour(Surface.sendButton, Brightness.dark, colour)
          .withEffects(Surface.sendButton, [noise]);
      addTearDown(() => Look.current = Look.defaults);
      await openBegun(tester, id: 'send-button');
      SurfaceDrawn drawn() =>
          SurfaceBox.drawnOf(tester.element(button()), Surface.sendButton);
      expect(drawn().colour, colour);
      expect(drawn().effects, [noise]);
      expect(
        SurfaceBox.drawnOf(tester.element(button()), Surface.menus).colour,
        isNot(colour),
      );
      expect(accentOf(), Colors.transparent);

      await tester.enterText(field, 'Go on');
      await tester.pump();
      expect(accentOf(), Colors.transparent);
      expect(drawn().colour, colour);
      expect(drawn().effects, [noise]);
      expect(
        IconTheme.of(
          tester.element(find.byIcon(Icons.arrow_upward_rounded)),
        ).color,
        const Color(0xFF111112),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets("shows a begun chat's first message until its worker says it", (
      tester,
    ) async {
      await openBegun(tester);
      expect(saidInTalk('Do it'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('shows no first message on its way for a chat that has said '
        'the user\'s words', (tester) async {
      await openBegun(
        tester,
        items: [
          {
            'id': 'u1',
            'seq': 0,
            'kind': 'user',
            'body': {'text': 'Something else'},
          },
        ],
      );
      expect(saidInTalk('Something else'), findsOneWidget);
      expect(saidInTalk('Do it'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the message popup shows the stamp and opens copy and edit', (
      tester,
    ) async {
      final now = DateTime.now();
      final at = DateTime(now.year, now.month, now.day, 9, 17);
      await openBegun(
        tester,
        items: [
          {
            'id': 'u1',
            'seq': 0,
            'kind': 'user',
            'body': {'text': 'Original message'},
            'at': at.toIso8601String(),
          },
        ],
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final message = saidInTalk('Original message');
      final stamp = Dates.time(
        at,
        h24: MediaQuery.alwaysUse24HourFormatOf(tester.element(message)),
      );
      await tester.tap(message);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final menu = find.byWidgetPredicate(
        (widget) => widget is SurfaceBox && widget.surface == Surface.menus,
      );
      expect(
        find.descendant(of: menu, matching: find.text(stamp)),
        findsOneWidget,
      );
      final copy = find.descendant(
        of: menu,
        matching: find.text(S.forCode('en').chatCopy),
      );
      await tester.tap(copy);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(copied, ['Original message']);
      expect(copy, findsNothing);

      ScaffoldMessenger.of(tester.element(message)).removeCurrentSnackBar();
      await tester.tap(message);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final s = S.forCode('en');
      await tester.tap(find.text(s.chatEdit));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text(s.chatEditing), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Original message',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a held chat has no start button in the list', (tester) async {
      final agents = Agents.instance;
      final now = DateTime.now().toIso8601String();
      final held = {
        'id': 'held',
        'title': 'Held chat',
        'agent': 'claude',
        'mode': 'chat',
        'state': 'waiting',
        'prompt': 'Held chat',
        'updated_at': now,
      };
      final ended = {...held, 'id': 'ended', 'title': 'Ended chat'}
        ..['state'] = 'ended';
      final worker = {
        'id': 'worker',
        'name': 'Desk',
        'seen_at': now,
        'agents': [
          {'id': 'claude', 'label': 'Claude'},
        ],
      };
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [held, ended],
                'workers' => [worker],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..signedInForTest = true
        ..chats = [Chat.fromJson(held), Chat.fromJson(ended)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
        await client.dispose();
      });

      await pump(tester, 'en', const AgentsScreen());
      // Started from its own field, not from its card.
      expect(find.text('Held chat'), findsOneWidget);
      expect(find.byTooltip(S.forCode('en').chatStartNow), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('restores each chat draft after leaving the chat', (
      tester,
    ) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      const ids = ['draft-chat-a', 'draft-chat-b'];
      agents.chats = [
        for (final id in ids)
          Chat(
            id: id,
            title: id,
            agent: 'shell',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
          ),
      ];
      addTearDown(() {
        agents.chats = previous;
        for (final id in ids) {
          agents.draftOf(id).value = '';
        }
      });
      final field = find.byType(TextField);
      String input() => tester.widget<TextField>(field).controller!.text;

      Future<void> open(String id) => pump(tester, 'en', ChatScreen(chat: id));

      Future<void> leave() async {
        await tester.pumpWidget(const SizedBox.shrink());
        expect(field, findsNothing);
      }

      await open(ids.first);
      // Frosted as built, by a frost that reads nothing of the screen.
      expect(
        find.ancestor(of: field, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      await tester.enterText(field, 'first line\nsecond line  ');
      await leave();
      await open(ids.last);
      expect(input(), isEmpty);
      await tester.enterText(field, 'another chat');
      await leave();

      await open(ids.first);
      expect(input(), 'first line\nsecond line  ');
      await tester.enterText(field, '');
      await leave();
      await open(ids.first);
      expect(input(), isEmpty);
      await leave();
      await open(ids.last);
      expect(input(), 'another chat');
      await leave();
    });

    testWidgets('the message bar has its own colour and frost', (tester) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      const id = 'solid-composer';
      agents.chats = [
        Chat(
          id: id,
          title: id,
          agent: 'shell',
          state: ChatState.idle,
          updatedAt: DateTime.now(),
        ),
      ];
      addTearDown(() {
        agents.chats = previous;
        Look.current = Look.defaults;
      });
      final frosted = find.ancestor(
        of: find.byType(TextField),
        matching: find.byType(BackdropFilter),
      );

      const fieldColour = Color(0xFF556015);
      const messageColour = Color(0xFF25405C);
      final fields = Look.defaults
          .withColour(Surface.field, Brightness.dark, fieldColour)
          .withEffects(Surface.field, const []);
      Look.current = fields;
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(frosted, findsNothing);
      final composer = find
          .ancestor(
            of: find.byType(TextField),
            matching: find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.messageBar,
            ),
          )
          .first;
      SurfaceDrawn drawn() =>
          SurfaceBox.drawnOf(tester.element(composer), Surface.messageBar);
      expect(drawn().glass, isFalse);
      expect(drawn().effects, Surface.messageBar.stock);
      expect(drawn().colour, isNot(fieldColour));
      await tester.pumpWidget(const SizedBox.shrink());

      final picked = fields
          .withColour(Surface.messageBar, Brightness.dark, messageColour)
          .withEffects(Surface.messageBar, const []);
      Look.current = Look.fromStorage(picked.toStorage());
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(drawn().colour, messageColour);
      expect(drawn().effects, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());

      // Kept before a glass was one by its blur: Solid picked, or the
      // fields' grain alone, kept the chat's field solid, and still does.
      for (final kept in [
        '{"v":4,"glass":{"field":false}}',
        '{"v":4,"effects":{"field":[{"kind":"grain"}]}}',
      ]) {
        Look.current = Look.fromStorage(kept);
        await pump(tester, 'en', const ChatScreen(chat: id));
        expect(frosted, findsNothing, reason: kept);
        expect(drawn().effects, isEmpty, reason: kept);
        await tester.pumpWidget(const SizedBox.shrink());
      }

      // Unswitched, on a pipeline of a blur, it was frosted, and still is,
      // by a frost that reads nothing.
      Look.current = Look.fromStorage(
        '{"v":4,"pipelines":[{"id":1,"name":"Frost","effects":'
        '[{"kind":"blur","radius":12}]}],"uses":{"field":1}}',
      );
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(frosted, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('expands the message editor and keeps the same draft', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'expanded-composer';
      const title = 'Composer test chat';
      final previous = agents.chats;
      final row = {
        'id': id,
        'title': title,
        'agent': 'codex',
        'mode': 'chat',
        'state': 'idle',
        'updated_at': DateTime.now().toIso8601String(),
      };
      final sent = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_in' && request.method == 'POST') {
              sent.add(jsonDecode(request.body) as Map<String, dynamic>);
            }
            return http.Response(
              jsonEncode(table == 'chats' ? [row] : []),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = previous;
        agents.draftOf(id).value = '';
        tester.view.resetViewInsets();
        await client.dispose();
      });

      await pump(tester, 'en', const ChatScreen(chat: id));
      final s = S.forCode('en');
      final field = find.byType(TextField);
      final expand = find.byTooltip(s.chatExpandComposer);
      final collapse = find.byTooltip(s.chatCollapseComposer);
      final send = find.byTooltip(s.chatSendNow);
      TextField input() => tester.widget<TextField>(field);

      expect(expand, findsNothing);
      await tester.enterText(field, List.filled(18, 'wrapped').join(' '));
      await tester.pump();
      expect(expand, findsOneWidget);
      await tester.enterText(field, 'First line\nSecond line');
      await tester.pump();
      expect(expand, findsNothing);
      await tester.enterText(field, 'First line\nSecond line\n');
      await tester.pump();
      expect(expand, findsOneWidget);

      const initialDraft = 'First line\nSecond line\nThird line';
      const editedDraft = '$initialDraft\nFourth line';
      await tester.enterText(field, initialDraft);
      await tester.pump(const Duration(milliseconds: 600));
      expect(expand, findsOneWidget);
      expect(tester.getCenter(expand).dx, tester.getCenter(send).dx);
      expect(
        tester.getBottomLeft(expand).dy,
        lessThanOrEqualTo(tester.getTopLeft(send).dy),
      );
      final controller = input().controller!;
      controller.selection = const TextSelection.collapsed(offset: 5);
      final compactHeight = tester.getSize(field).height;
      await tester.tap(expand);
      await tester.pump();
      final startX = tester.getTopLeft(field).dx;
      await tester.pump(const Duration(milliseconds: 60));
      final midX = tester.getTopLeft(field).dx;
      await tester.pumpAndSettle();
      expect(midX, inExclusiveRange(tester.getTopLeft(field).dx, startX));

      expect(find.text(title), findsNothing);
      expect(input().expands, isTrue);
      expect(input().focusNode!.hasFocus, isTrue);
      expect(input().controller, same(controller));
      expect(controller.selection.baseOffset, 5);
      expect(tester.getSize(field).height, greaterThan(compactHeight));

      final sendBottom = tester.getBottomLeft(send).dy;
      tester.view.viewInsets = FakeViewPadding(
        bottom: 240 * tester.view.devicePixelRatio,
      );
      await tester.pump();
      expect(tester.getBottomLeft(send).dy, closeTo(sendBottom - 240, 1));

      await tester.enterText(field, editedDraft);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byTooltip(s.chatUndo));
      await tester.pump();
      expect(controller.text, initialDraft);
      await tester.tap(find.byTooltip(s.chatRedo));
      await tester.pump();
      expect(controller.text, editedDraft);

      await tester.tap(collapse);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(input().expands, isFalse);
      expect(input().focusNode!.hasFocus, isTrue);
      expect(controller.text, editedDraft);

      await tester.tap(expand);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(input().expands, isFalse);
      expect(controller.text, editedDraft);

      await tester.tap(expand);
      await tester.pumpAndSettle();
      final origin = tester.getTopLeft(field);
      await tester.tap(send);
      await tester.pump();
      final bubble = find.descendant(
        of: find.byType(TalkView),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.bubble,
        ),
      );
      final start = tester.getTopLeft(bubble);
      expect(start.dx, closeTo(origin.dx + 2, 1));
      expect(start.dy, closeTo(origin.dy + 5, 1));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(bubble).dy, greaterThan(start.dy));
      expect(input().expands, isFalse);
      expect(controller.text, isEmpty);
      expect(sent.single['data'], editedDraft);
      expect(expand, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('searches Codex models by ID and allows a custom model', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [
            AgentKind.fromJson({
              'id': 'codex',
              'label': 'Codex',
              'models': ['codex-fast', 'codex-deep'],
              'default_model': 'codex-fast',
              'model_labels': {
                'codex-fast': 'Fast model',
                'codex-deep': 'Deep model',
              },
            }),
          ],
        ),
      ];
      final s = S.forCode('en');
      await pump(tester, 'en', const NewChatScreen());
      final defaultTile = find.widgetWithText(ListTile, 'Fast model');
      expect(find.text('Fast model'), findsOneWidget);
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      final defaultChoice = tester.widget<ListTile>(defaultTile.last);
      expect(defaultChoice.selected, isTrue);
      expect((defaultChoice.subtitle as Text).data, s.chatDefault);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ListTile &&
              widget.title is Text &&
              (widget.title as Text).data == s.chatDefault,
        ),
        findsNothing,
      );
      await tester.enterText(
        find.widgetWithText(TextField, s.search),
        'codex-deep',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<ListTile>(defaultTile).any((tile) => tile.selected),
        isFalse,
      );
      await tester.tap(find.text('Deep model'));
      await tester.pumpAndSettle();

      expect(find.text('Deep model'), findsOneWidget);
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.chatOther));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        'custom-model',
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text(s.save)),
      );
      await tester.pumpAndSettle();
      expect(find.text('custom-model'), findsOneWidget);
    });

    testWidgets('a written-in model is typed on the fields as set', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [
            AgentKind.fromJson({
              'id': 'codex',
              'label': 'Codex',
              'models': ['codex-fast'],
              'default_model': 'codex-fast',
            }),
          ],
        ),
      ];
      const red = Color(0xFFB03030);
      Look.current = Look.defaults.withColour(
        Surface.field,
        Brightness.dark,
        red,
      );
      addTearDown(() => Look.current = Look.defaults);
      final s = S.forCode('en');
      await pump(tester, 'en', const NewChatScreen());
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      // The search over the models is one of the fields.
      expect(
        find.ancestor(
          of: find.widgetWithText(TextField, s.search),
          matching: find.byType(FieldSurface),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(s.chatOther));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(FieldSurface),
      );
      expect(field, findsOneWidget);
      final fills = tester
          .widgetList<DecoratedBox>(
            find.descendant(of: field, matching: find.byType(DecoratedBox)),
          )
          .map((box) => (box.decoration as BoxDecoration?)?.color);
      expect(fills, contains(red));
    });

    testWidgets('a blurred field leaves its floating label whole', (
      tester,
    ) async {
      // The outlined field's label sits on its top edge, half above it:
      // a glass laid round the field clipped it in two. A field's blur is
      // a frost now, reading nothing of the screen.
      Look.current = Look.defaults.withEffects(Surface.field, [
        Effect(EffectKind.blur, const {'radius': 12.0}),
      ]);
      addTearDown(() => Look.current = Look.defaults);
      final s = S.forCode('en');
      final provider = TaskProvider();
      addTearDown(provider.dispose);
      await pump(
        tester,
        'en',
        ChangeNotifierProvider.value(
          value: provider,
          child: const NewChatScreen(
            tasks: [Task(id: 1, listId: 1, title: 'Review', createdAt: 0)],
          ),
        ),
      );
      final instructions = find.widgetWithText(TextField, s.chatForEach);
      expect(instructions, findsOneWidget);
      expect(
        find.ancestor(of: instructions, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      expect(
        find.ancestor(of: instructions, matching: find.byType(ClipRRect)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.ancestor(
            of: instructions,
            matching: find.byType(FieldSurface),
          ),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
    });

    for (final hasDraft in [false, true]) {
      testWidgets(
        hasDraft
            ? 'Save preserves a recording and its draft alongside a role opening'
            : 'the first send names a new chat before the server accepts it',
        (tester) async {
          final agents = Agents.instance;
          final now = DateTime.now().toUtc().toIso8601String();
          final worker = {
            'id': 'w',
            'name': 'Desk',
            'seen_at': now,
            'agents': [
              {
                'id': 'claude',
                'label': 'Claude',
                'held': true,
                'talks': true,
                'rules': true,
                'files': true,
              },
              {
                'id': 'shell',
                'label': 'Shell',
                'prompt': 'type',
                'held': true,
                'files': true,
              },
              {'id': 'legacy', 'label': 'Legacy'},
              {
                'id': 'viewer',
                'label': 'Viewer',
                'prompt': 'none',
                'files': true,
              },
            ],
          };
          const opening = 'Follow the review checklist.';
          if (hasDraft) {
            SharedPreferences.setMockInitialValues({
              'agents_last': jsonEncode({
                'worker': 'w',
                'agent': 'shell',
                'roles': ['review'],
              }),
            });
          }
          final rows = <Map<String, dynamic>>[];
          final messages = <Map<String, dynamic>>[];
          final acceptMessage = Completer<void>();
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                http.Response reply(Object data, [int status = 200]) =>
                    http.Response(jsonEncode(data), status, request: request);
                switch (request.url.pathSegments.last) {
                  case 'workers':
                    return reply([worker]);
                  case 'chats':
                    if (request.method == 'POST') {
                      final row =
                          jsonDecode(request.body) as Map<String, dynamic>;
                      rows.add({...row, 'updated_at': now});
                      return reply(rows.last, 201);
                    }
                    return reply(rows);
                  case 'chat_in' when request.method == 'POST':
                    messages.add(
                      jsonDecode(request.body) as Map<String, dynamic>,
                    );
                    await acceptMessage.future;
                    return reply({}, 201);
                  case 'agent_rules':
                    return reply([
                      {'id': 'check', 'name': 'Checklist', 'opening': opening},
                    ]);
                  case 'agent_roles':
                    return reply([
                      {
                        'id': 'review',
                        'name': 'Review',
                        'rules': ['check'],
                      },
                    ]);
                  default:
                    return reply([]);
                }
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..workers = [AgentWorker.fromJson(worker)]
            ..chats = const [];
          addTearDown(() async {
            agents
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });
          const file = Attachment(
            file: 'recording/video.mp4',
            name: 'video.mp4',
            mime: 'video/mp4',
          );
          File? copy;
          if (hasDraft) {
            final directory = Directory.systemTemp.createTempSync(
              'caldo-recording-setup',
            );
            final attachments = Attachments.instance;
            final previousDir = attachments.dir;
            attachments.dir = directory.path;
            final savedFile = attachments.fileOf(file)!
              ..createSync(recursive: true)
              ..writeAsStringSync('Recording contents');
            copy = savedFile;
            addTearDown(() {
              attachments.dir = previousDir;
              if (savedFile.existsSync()) savedFile.deleteSync();
              if (savedFile.parent.existsSync()) savedFile.parent.deleteSync();
              directory.deleteSync();
            });
          }
          final draft = hasDraft ? 'Review this recording.' : '';
          final s = S.forCode('en');
          await pump(
            tester,
            'en',
            NewChatScreen(draft: draft, files: [if (hasDraft) file]),
          );
          expect(find.byType(TextField), findsNothing);
          expect(find.byKey(const ValueKey('firstFilesAttach')), findsNothing);
          final save = find.text(s.save);
          if (copy != null) {
            final agent = find.text(s.chatAgent);
            Future<void> chooseAgent(String label) async {
              await tester.tap(agent);
              await tester.pumpAndSettle();
              await tester.tap(find.text(label).last);
              await tester.pumpAndSettle();
            }

            expect(find.text('Shell'), findsOneWidget);
            for (final label in ['Shell', 'Legacy', 'Viewer']) {
              if (label != 'Shell') await chooseAgent(label);
              expect(find.text(s.chatFileDestination), findsOneWidget);
              await tester.tap(save);
              await tester.pumpAndSettle();
              expect(find.byType(NewChatScreen), findsOneWidget);
              expect(rows, isEmpty);
              expect(copy.readAsStringSync(), 'Recording contents');
            }
            await chooseAgent('Claude');
            expect(find.text(s.chatFileDestination), findsNothing);
          }
          await tester.tap(save);
          await tester.pumpAndSettle();
          expect(rows.single['title'], '');
          expect(rows.single['prompt'], hasDraft ? opening : '');
          expect(rows.single['state'], 'waiting');
          expect(rows.single, isNot(contains('files')));
          expect(messages, isEmpty);

          final chat = find.byType(ChatScreen);
          final composer = find.descendant(
            of: chat,
            matching: find.byType(TextField),
          );
          expect(tester.widget<TextField>(composer).controller!.text, draft);
          expect(tester.widget<ChatScreen>(chat).files, [if (hasDraft) file]);
          if (hasDraft) {
            expect(
              find.descendant(
                of: find.byType(TalkView),
                matching: find.text(opening),
              ),
              findsOneWidget,
            );
            expect(find.text(file.name), findsOneWidget);
            expect(copy!.readAsStringSync(), 'Recording contents');
          } else {
            final id = rows.single['id'] as String;
            const text = 'My first message\nhas seven words here';
            const title = 'My first message has seven words';
            expect(agents.chat(id)!.name, isEmpty);
            await tester.enterText(composer, text);
            await tester.pump();
            await tester.tap(find.byTooltip(s.chatSendNow));
            await tester.pumpAndSettle();
            expect(find.text(title), findsOneWidget);
            expect(
              agents.chats.singleWhere((chat) => chat.id == id).name,
              title,
            );
            expect(messages.single['data'], text);
            acceptMessage.complete();
            await tester.pumpAndSettle();
            expect(find.text(title), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final subchat in [true, false]) {
      testWidgets(
        subchat
            ? 'Save waits for a subchat’s inherited policy'
            : 'Save retries a failed catalog before using a remembered role',
        (tester) async {
          final agents = Agents.instance;
          final now = DateTime.now().toUtc().toIso8601String();
          final worker = {
            'id': 'w',
            'name': 'Desk',
            'seen_at': now,
            'agents': [
              {
                'id': 'claude',
                'label': 'Claude',
                'held': true,
                'rules': true,
                'subchats': true,
              },
            ],
          };
          final parent = {
            'id': 'p',
            'worker_id': 'w',
            'agent': 'claude',
            'state': 'finished',
            'title': 'Parent',
            'updated_at': now,
            'roles': ['review'],
            'allow_sets': ['safe'],
            'rules': [
              {'name': 'Manual rule', 'body': 'Old text'},
            ],
          };
          final catalogs = Completer<void>();
          final inserted = <Map<String, dynamic>>[];
          var failRoleRead = !subchat;
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                http.Response reply(Object data, [int status = 200]) =>
                    http.Response(jsonEncode(data), status, request: request);
                switch (request.url.pathSegments.last) {
                  case 'workers':
                    return reply([worker]);
                  case 'chats':
                    if (request.method == 'POST') {
                      final row =
                          jsonDecode(request.body) as Map<String, dynamic>;
                      inserted.add(row);
                      return reply({...row, 'updated_at': now}, 201);
                    }
                    return reply([if (subchat) parent]);
                  case 'agent_rules':
                    await catalogs.future;
                    return reply([
                      {
                        'id': 'manual',
                        'name': 'Manual rule',
                        'body': 'Current text',
                      },
                      {
                        'id': 'opening',
                        'name': 'Role rule',
                        'opening': 'Review the work.',
                      },
                    ]);
                  case 'agent_allow_sets':
                    await catalogs.future;
                    return reply([
                      {'id': 'safe', 'name': 'Safe commands'},
                    ]);
                  case 'agent_roles':
                    await catalogs.future;
                    if (failRoleRead) {
                      failRoleRead = false;
                      return reply({
                        'message': 'Role catalog unavailable',
                      }, 400);
                    }
                    return reply([
                      {
                        'id': 'review',
                        'name': 'Review',
                        'rules': ['opening'],
                      },
                    ]);
                  default:
                    return reply([]);
                }
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..workers = [AgentWorker.fromJson(worker)]
            ..chats = [if (subchat) Chat.fromJson(parent)]
            ..rules = const []
            ..allowSets = const []
            ..roles = const [];
          addTearDown(() async {
            if (!catalogs.isCompleted) catalogs.complete();
            agents
              ..clientForTest = null
              ..chats = const []
              ..allowSets = const []
              ..roles = const [];
            await client.dispose();
          });
          if (!subchat) {
            SharedPreferences.setMockInitialValues({
              'agents_last': jsonEncode({
                'worker': 'w',
                'agent': 'claude',
                'roles': ['review'],
              }),
            });
          }
          final strings = S.forCode('en');
          await pump(tester, 'en', NewChatScreen(parent: subchat ? 'p' : null));
          await tester.tap(find.text(strings.save));
          await tester.pumpAndSettle();

          expect(inserted, isEmpty);
          expect(agents.chats.map((chat) => chat.id), [if (subchat) 'p']);
          catalogs.complete();
          await tester.pumpAndSettle();
          if (!subchat) {
            expect(inserted, isEmpty);
            expect(find.text(strings.chatSendFailed), findsOneWidget);
            await tester.pump(const Duration(seconds: 5));
            await tester.pumpAndSettle();
            await tester.tap(find.text(strings.save));
            await tester.pumpAndSettle();
          }

          final sent = inserted.single;
          expect(sent['title'], '');
          expect(sent['roles'], ['review']);
          expect(sent['prompt'], 'Review the work.');
          if (subchat) {
            expect(sent['parent_id'], 'p');
            expect(sent['allow_sets'], ['safe']);
            expect(sent['rules'], [
              {'name': 'Manual rule', 'body': 'Current text'},
            ]);
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    for (final (label, remembered, useDefault) in [
      ('a cold-loaded subchat saves with its inherited account', false, false),
      (
        'a remembered account survives a failed discovery and retry',
        true,
        false,
      ),
      (
        'a late account reply respects an explicit default account',
        false,
        true,
      ),
    ]) {
      testWidgets(label, (tester) async {
        final agents = Agents.instance;
        final wasLoaded = agents.loaded;
        final now = DateTime.now().toUtc().toIso8601String();
        final parent = {
          'id': 'account-parent',
          'title': 'Account parent',
          'worker_id': 'w',
          'agent': 'claude',
          'account': 'extra',
          'state': 'finished',
          'updated_at': now,
        };
        Map<String, Object> account(
          String id,
          String name, {
          bool main = false,
        }) => {
          'id': id,
          'worker_id': 'w',
          'agent': 'claude',
          'state': 'ready',
          'name': name,
          'main': main,
        };
        final main = account('main', 'Worker account', main: true);
        final extra = account('extra', 'Inherited account');
        final accountsHeld = Completer<void>();
        final inserted = <Map<String, dynamic>>[];
        var accountRequests = 0;
        var failOnce = remembered;
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            realtimeClientOptions: RealtimeClientOptions(
              transport: (_, _) => throw StateError('Realtime unavailable'),
              disconnectOnEmptyChannelsAfter: Duration.zero,
            ),
            httpClient: MockClient((request) async {
              http.Response reply(Object data, [int status = 200]) =>
                  http.Response(jsonEncode(data), status, request: request);
              switch (request.url.pathSegments.last) {
                case 'workers':
                  return reply([
                    {
                      'id': 'w',
                      'name': 'Desk',
                      'seen_at': now,
                      'agents': [
                        {
                          'id': 'claude',
                          'label': 'Claude',
                          'accounts': true,
                          'held': true,
                          'subchats': true,
                        },
                      ],
                    },
                  ]);
                case 'chats':
                  if (request.method == 'POST') {
                    final row =
                        jsonDecode(request.body) as Map<String, dynamic>;
                    inserted.add(row);
                    return reply({...row, 'updated_at': now}, 201);
                  }
                  return reply([parent]);
                case 'agent_accounts':
                  accountRequests++;
                  await accountsHeld.future;
                  if (failOnce) {
                    failOnce = false;
                    return reply({'message': 'Accounts unavailable'}, 400);
                  }
                  return reply([main, extra]);
                default:
                  return reply([]);
              }
            }),
          ),
        ))!;
        agents
          ..clientForTest = client
          ..loaded = false
          ..chats = const []
          ..workers = const []
          ..accounts = [if (useDefault) AgentAccount.fromJson(main)];
        addTearDown(() async {
          if (!accountsHeld.isCompleted) accountsHeld.complete();
          agents
            ..clientForTest = null
            ..loaded = wasLoaded
            ..chats = const []
            ..accounts = const [];
          await client.dispose();
        });
        if (remembered) {
          SharedPreferences.setMockInitialValues({
            'agents_last': jsonEncode({
              'worker': 'w',
              'agent': 'claude',
              'account': 'extra',
            }),
          });
        }

        final strings = S.forCode('en');
        await pump(tester, 'en', const AgentsScreen());
        await tester.pumpAndSettle();
        expect(find.text('Account parent'), findsOneWidget);
        expect(agents.account('extra'), isNull);
        expect(accountRequests, 1);

        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  NewChatScreen(parent: remembered ? null : 'account-parent'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (useDefault) {
          await tester.ensureVisible(find.text(strings.chatAccount));
          await tester.pumpAndSettle();
          await tester.tap(find.text(strings.chatAccount));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Worker account').last);
          await tester.pumpAndSettle();
          accountsHeld.complete();
          await tester.pumpAndSettle();
        }

        await tester.tap(find.text(strings.save));
        await tester.pumpAndSettle();
        if (!useDefault) {
          expect(inserted, isEmpty);
          expect(accountRequests, 1, reason: 'Save joins the in-flight read');
          accountsHeld.complete();
          await tester.pumpAndSettle();
        }
        if (remembered) {
          expect(inserted, isEmpty);
          expect(find.text(strings.chatSendFailed), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          await tester.tap(find.text(strings.save));
          await tester.pumpAndSettle();
          expect(accountRequests, 2);
        }

        expect(
          inserted.single['parent_id'],
          remembered ? null : 'account-parent',
        );
        expect(inserted.single['account'], useDefault ? null : 'extra');
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('keeps each agent\'s own permission across chats', (
      tester,
    ) async {
      // The last chat was Claude's; Codex was last begun with full access.
      SharedPreferences.setMockInitialValues({
        'agents_last': jsonEncode({
          'worker': 'worker',
          'agent': 'claude',
          'permission': 'auto',
          'agents': {
            'codex': {
              'model': null,
              'effort': null,
              'permission': 'full-access',
            },
          },
        }),
      });
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(
              id: 'claude',
              label: 'Claude',
              permissions: ['auto', 'manual', 'plan'],
            ),
            AgentKind(
              id: 'codex',
              label: 'Codex',
              permissions: ['on-request', 'never', 'full-access'],
            ),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      final s = S.forCode('en');
      Future<void> pick(String row, String value) async {
        await tester.tap(find.text(row));
        await tester.pumpAndSettle();
        await tester.tap(find.text(value).last);
        await tester.pumpAndSettle();
      }

      expect(find.text('auto'), findsOneWidget);
      await pick(s.chatAgent, 'Codex');
      expect(find.text('full-access'), findsOneWidget);

      // Picked again, the chosen agent keeps what was picked on the form.
      await pick(s.chatPermission, 'never');
      await pick(s.chatAgent, 'Codex');
      expect(find.text('never'), findsOneWidget);

      // Away and back, each keeps its own.
      await pick(s.chatAgent, 'Claude');
      expect(find.text('auto'), findsOneWidget);
      await pick(s.chatAgent, 'Codex');
      expect(find.text('never'), findsOneWidget);
    });

    testWidgets("offers Caldo's own modes, the same for every agent", (
      tester,
    ) async {
      // Last begun under Claude's auto, before Caldo had its own.
      SharedPreferences.setMockInitialValues({
        'agents_last': jsonEncode({
          'worker': 'worker',
          'agent': 'claude',
          'permission': 'auto',
        }),
      });
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(id: 'claude', label: 'Claude', permissions: Reach.ids),
            AgentKind(id: 'codex', label: 'Codex', permissions: Reach.ids),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      final s = S.forCode('en');
      expect(find.text(s.reachWorktree), findsOneWidget);
      expect(find.text('auto'), findsNothing);
      expect(find.byType(Divider), findsNothing);

      await tester.tap(find.text(s.chatPermission));
      await tester.pumpAndSettle();
      for (final detail in [
        s.reachReadDetail,
        s.reachAskDetail,
        s.reachWorktreeDetail,
        s.reachFullDetail,
      ]) {
        expect(find.text(detail), findsOneWidget);
      }
      await tester.tap(find.text(s.reachFull));
      await tester.pumpAndSettle();
      expect(find.text(s.reachFull), findsOneWidget);
    });

    testWidgets('shows the saved auto-resume time on re-opening the chat', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'auto-resume';
      final now = DateTime.now();
      final resets = now.add(const Duration(hours: 2));
      final savedAt = resets.add(const Duration(minutes: 5));
      final chat = {
        'id': id,
        'title': 'Auto-resume test chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'limited',
        'worker_id': 'w',
        'updated_at': now.toIso8601String(),
      };
      final allowSave = Completer<void>();
      Map<String, dynamic>? scheduled;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            http.Response response(Object? data, [int status = 200]) =>
                http.Response(jsonEncode(data), status, request: request);
            switch (request.url.pathSegments.last) {
              case 'chat_later':
                if (request.method == 'POST') {
                  await allowSave.future;
                  scheduled = {
                    ...jsonDecode(request.body) as Map<String, dynamic>,
                    'id': 1,
                    'send_at': savedAt.toUtc().toIso8601String(),
                  };
                  return response(scheduled, 201);
                }
                if (request.method == 'DELETE') {
                  scheduled = null;
                  return response([
                    {'id': 1},
                  ]);
                }
                return response([?scheduled]);
              case 'chats':
                return response([chat]);
              case 'workers':
                return response([
                  {
                    'id': 'w',
                    'name': 'Desk',
                    'seen_at': now.toIso8601String(),
                    'agents': [
                      {'id': 'codex', 'label': 'Codex', 'later': true},
                    ],
                  },
                ]);
              case 'chat_items':
                return response([
                  {
                    'id': 'limit',
                    'seq': 1,
                    'kind': 'note',
                    'body': {
                      'limit': true,
                      'resets': resets.millisecondsSinceEpoch,
                    },
                  },
                ]);
              default:
                return response([]);
            }
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      final status = find.text(
        s.chatCarryOnScheduled(LaterList.whenOf(savedAt, h24: false)),
      );
      await pump(tester, 'en', const ChatScreen(chat: id));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.chatCarryOnReset));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(status, findsNothing);

      allowSave.complete();
      await tester.pumpAndSettle();
      expect(scheduled?['key'], startsWith(CarryOn.key));
      expect(status, findsOneWidget);
      expect(find.byType(LaterList), findsNothing);

      await pump(tester, 'en', const SizedBox());
      await pump(tester, 'en', const ChatScreen(chat: id));
      await tester.pumpAndSettle();
      expect(status, findsOneWidget);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(scheduled, isNull);
      expect(status, findsNothing);
      expect(find.text(s.chatCarryOnReset), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows Codex\'s on-request chosen when none was', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(
              id: 'codex',
              label: 'Codex',
              permissions: ['on-request', 'never', 'full-access'],
            ),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      expect(find.text('on-request'), findsOneWidget);
    });

    testWidgets('the chat list marks chats that opened a pull request', (
      tester,
    ) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      final previousWorkers = agents.workers;
      final now = DateTime.now().toIso8601String();
      final row = {
        'worker_id': 'pr-worker',
        'agent': 'claude',
        'state': 'finished',
        'updated_at': now,
      };
      var opened = false;
      Uri? listQuery;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            final listing = table == 'chats';
            if (listing) listQuery = request.url;
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [
                  {
                    ...row,
                    'id': 'opened-pr',
                    'title': 'First chat',
                    'chat_pulls': [
                      if (opened) {'chat_id': 'opened-pr'},
                    ],
                  },
                  {
                    ...row,
                    'id': 'without-pr',
                    'title': 'Second chat',
                    'chat_pulls': [],
                  },
                ],
                'workers' => [
                  {'id': 'pr-worker', 'name': 'Desk', 'seen_at': now},
                ],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..workers = previousWorkers
          ..chats = previous;
        await client.dispose();
      });

      await pump(
        tester,
        'en',
        const AgentsScreen(shown: AlwaysStoppedAnimation(false)),
      );
      await tester.runAsync(agents.load);
      await tester.pump();
      expect(find.text('First chat'), findsOneWidget);
      expect(find.text('Second chat'), findsOneWidget);
      expect(find.text('PR'), findsNothing);
      expect(
        listQuery?.queryParameters['select'],
        contains('chat_pulls(chat_id)'),
      );
      expect(listQuery?.queryParameters['chat_pulls.limit'], '1');

      opened = true;
      await tester.runAsync(agents.load);
      await tester.pump();
      final mark = find.text('PR');
      expect(mark, findsOneWidget);
      expect(
        tester.getCenter(mark).dy,
        closeTo(tester.getCenter(find.text('First chat')).dy, 1),
      );
      expect(find.byType(ChatScreen), findsNothing);
    });

    testWidgets('a chat profile opens its pull request in the browser', (
      tester,
    ) async {
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient(
            (request) async => http.Response(
              request.url.path.endsWith('/chat_pulls')
                  ? '[{"repo":"owner/project","number":42,"url":null}]'
                  : '[]',
              200,
              request: request,
            ),
          ),
        ),
      ))!;
      final agents = Agents.instance;
      agents
        ..clientForTest = client
        ..chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Pull request chat',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
          ),
        ];
      const browser = MethodChannel('caldo/updates');
      final messenger = tester.binding.defaultBinaryMessenger;
      final opened = <MethodCall>[];
      final copied = <String>[];
      var canOpen = true;
      messenger.setMockMethodCallHandler(browser, (call) async {
        opened.add(call);
        return canOpen;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(browser, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatProfileScreen(chat: 'c'));
      final pulls = find.text('${s.chatPulls} 1');
      await tester.scrollUntilVisible(
        pulls,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(pulls);
      await tester.pumpAndSettle();
      final pull = find.text('#42 · owner/project');
      await tester.ensureVisible(pull);
      await tester.tap(pull);
      await tester.pump();
      expect(opened.single.method, 'open');
      expect(opened.single.arguments, {
        'url': 'https://github.com/owner/project/pull/42',
      });
      expect(copied, isEmpty);
      expect(find.text(s.chatLinkCopied), findsNothing);

      canOpen = false;
      await tester.tap(pull);
      await tester.pumpAndSettle();
      expect(opened, hasLength(2));
      expect(copied, ['https://github.com/owner/project/pull/42']);
      expect(find.text(s.chatLinkCopied), findsOneWidget);
      ScaffoldMessenger.of(tester.element(pull)).removeCurrentSnackBar();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    for (final code in S.names.keys) {
      testWidgets('fits in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        // Not signed in, as in a test: the tab says how to be.
        await pump(tester, code, const AgentsScreen());
        expect(find.text(s.agentsSignIn), findsOneWidget);

        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'a-rather-long-computer-name',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone', '/home/someone/dev/src/Caldo'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['fable', 'opus', 'sonnet', 'haiku'],
                efforts: ['low', 'medium', 'high', 'xhigh', 'max'],
                permissions: ['auto', 'manual', 'acceptEdits', 'plan'],
                plugins: ['clangd-lsp@claude-plugins-official'],
                skills: ['clean-code'],
                rules: true,
              ),
              AgentKind(id: 'shell', label: 'Shell', prompt: 'type'),
            ],
          ),
        ];
        const rule = AgentRule(
          id: 'r',
          name: 'Run the whole test suite before saying anything is done',
          body: 'Run `flutter test` and say what failed.',
        );
        Agents.instance.rules = const [rule];
        const kept = KeptSubscription(
          id: 'k',
          name: 'Every new pull request in the repository',
          events: ['opened', 'pushed'],
          note: 'Review it.',
        );
        const role = AgentRole(
          id: 'o',
          name: 'Reviewer of every pull request opened by the other chats',
          rules: ['r'],
          subscriptions: ['k'],
        );
        Agents.instance
          ..roles = const [role]
          ..subscriptions = const [kept];
        const caldo = AgentProject(
          id: 'p',
          name: 'Caldo, the calendar and to-do app',
          colour: 'teal',
          context: 'A calendar app in Flutter.',
          sources: ['~/dev/src/Caldo'],
        );
        const sync = AgentProject(
          id: 'q',
          name: 'Sync with the server',
          context: 'Supabase.',
          sources: ['~/notes/sync'],
        );
        Agents.instance.projects = const [caldo, sync];
        await pump(tester, code, const NewChatScreen());
        expect(find.byType(TextField), findsNothing);
        expect(find.text(s.save), findsOneWidget);
        await tester.tap(find.text(s.chatModel));
        await tester.pumpAndSettle();
        expect(find.text('opus'), findsOneWidget);
        await tester.tap(find.text('opus'));
        await tester.pumpAndSettle();
        expect(find.text('opus'), findsOneWidget);
        // The form's list, not a field's own scroll inside it.
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatOwnFolderHint),
          300,
          scrollable: list,
        );
        await tester.tap(find.text(s.chatProject));
        await tester.pumpAndSettle();
        expect(find.text(sync.name), findsOneWidget);
        await tester.tap(find.text(sync.name));
        await tester.pumpAndSettle();
        expect(find.text(sync.name), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(s.agentRoles),
          300,
          scrollable: list,
        );
        await tester.tap(find.text(s.agentRoles));
        await tester.pumpAndSettle();
        expect(find.text(role.name), findsOneWidget);
        expect(find.text(s.editRoles), findsOneWidget);
        // Rules are the roles' now, not the chat's.
        expect(find.text(s.editRules), findsNothing);
        await tester.tap(find.text(role.name));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.text(role.name), findsOneWidget);

        await pump(tester, code, const RolesScreen());
        expect(find.text(role.name), findsOneWidget);
        expect(find.textContaining(kept.name), findsOneWidget);
        await pump(tester, code, const RoleScreen(role: role));
        expect(find.text(s.keptSubscriptions.toUpperCase()), findsOneWidget);
        expect(find.text(rule.name), findsOneWidget);
        await pump(tester, code, const KeptSubscriptionsScreen());
        expect(find.text(kept.name), findsOneWidget);
        await pump(tester, code, const SubscriptionScreen.kept(kept: kept));
        expect(find.text(s.keptSubscriptionHint), findsOneWidget);
        Agents.instance
          ..roles = const []
          ..subscriptions = const [];
        await pump(tester, code, const RolesScreen());
        expect(find.text(s.noRoles), findsOneWidget);

        await pump(tester, code, const RulesScreen());
        expect(find.text(rule.name), findsOneWidget);
        await pump(tester, code, const RuleScreen(rule: rule));
        expect(find.text(s.ruleBody.toUpperCase()), findsOneWidget);
        Agents.instance.rules = const [];
        await pump(tester, code, const RulesScreen());
        expect(find.text(s.noRules), findsOneWidget);

        await pump(tester, code, const ProjectsScreen());
        expect(find.text(sync.name), findsOneWidget);
        await pump(tester, code, const ProjectScreen(project: sync));
        expect(find.text(s.contextInstructions.toUpperCase()), findsOneWidget);
        final form = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(sync.context),
          200,
          scrollable: form,
        );
        expect(find.text(s.contextProject.toUpperCase()), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('~/notes/sync'),
          200,
          scrollable: form,
        );
        expect(find.text('~/notes/sync'), findsWidgets);
        await pump(tester, code, const ProjectScreen());
        expect(find.text(s.newProject), findsWidgets);
        Agents.instance.projects = const [];
        await pump(tester, code, const ProjectsScreen());
        expect(find.text(s.noProjects), findsOneWidget);
      });

      testWidgets("shows a project's history in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        const caldo = AgentProject(id: 'p', name: 'Caldo', context: 'Now.');
        final at = DateTime(2026, 11, 26, 12, 30);
        Agents.instance.chats = [
          Chat(
            id: 'c1aa0000',
            agent: 'claude',
            state: ChatState.idle,
            updatedAt: at,
            title: 'Release',
          ),
        ];
        addTearDown(() => Agents.instance.chats = const []);
        await pump(
          tester,
          code,
          ProjectHistoryScreen(
            project: caldo,
            versions: [
              ProjectVersion(
                id: 4,
                version: 3,
                context: 'Mine, not merged.',
                by: 'computer:desk',
                unmerged: true,
                at: at,
              ),
              ProjectVersion(
                id: 3,
                version: 3,
                context: 'Now.',
                by: 'chat:c1aa0000',
                at: at,
              ),
              ProjectVersion(
                id: 2,
                version: 2,
                context: 'Before.',
                by: 'restore',
                at: at,
              ),
              ProjectVersion(
                id: 1,
                version: 1,
                context: 'First.',
                by: 'app',
                at: at,
              ),
            ],
          ),
        );
        expect(
          find.textContaining(s.historyByComputer('desk')),
          findsOneWidget,
        );
        expect(find.textContaining(s.historyByChat('Release')), findsOneWidget);
        expect(find.textContaining(s.historyRestored), findsOneWidget);
        expect(find.textContaining(s.historyByApp), findsOneWidget);
        expect(find.textContaining(s.historyUnmerged), findsOneWidget);
        // The info now is the latest saved, not the edit kept aside.
        expect(find.textContaining(s.historyNow), findsOneWidget);
        await tester.tap(find.textContaining('Before.'));
        await tester.pumpAndSettle();
        expect(find.text('Before.'), findsOneWidget);
        expect(find.text(s.historyRestore), findsOneWidget);
        Navigator.of(tester.element(find.text('Before.'))).pop();
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Now.'));
        await tester.pumpAndSettle();
        expect(find.text(s.historyRestore), findsNothing);
      });

      testWidgets("shows a chat's context in ${S.names[code]}", (tester) async {
        final s = S.forCode(code);
        const caldo = AgentProject(
          id: 'p',
          name: 'Caldo',
          colour: 'teal',
          context: 'A calendar app in Flutter.',
          instructions: 'Ask before a release.',
          sources: ['~/dev/src/Caldo'],
        );
        final at = DateTime(2026, 11, 26);
        final top = Chat(
          id: 'a',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: at,
          title: 'Release 2.33',
          projectId: 'p',
          context: 'Ship on Fridays only.',
        );
        final sub = Chat(
          id: 'b',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: at,
          title: 'Fix the widget',
          projectId: 'p',
          parentId: 'a',
          context: 'Only the widget.',
          notes: 'The tick is half done.',
        );
        Agents.instance
          ..projects = const [caldo]
          ..chats = [top, sub];
        addTearDown(() {
          Agents.instance
            ..projects = const []
            ..chats = const [];
        });
        // The app tells the same context the worker does.
        final told = Agents.instance.startContextOf(sub)!;
        for (final words in [
          caldo.instructions,
          caldo.context,
          top.context,
          sub.context,
          sub.notes,
        ]) {
          expect(told, contains(words));
        }
        await pump(tester, code, ChatContextScreen(chat: sub));
        expect(find.text(s.chatContext), findsOneWidget);
        expect(
          find.text(s.contextSize('≈${roughTokens(told)}')),
          findsOneWidget,
        );
        // Small: nothing suggested.
        expect(find.text(s.contextBig), findsNothing);
        expect(find.text(s.contextParents.toUpperCase()), findsOneWidget);
        expect(find.text(top.context), findsOneWidget);
        expect(find.text(caldo.instructions), findsOneWidget);
        expect(find.text(s.contextInstructionsHint('Caldo')), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(caldo.context),
          200,
          scrollable: list,
        );
        expect(find.text(s.contextInfoHint('Caldo')), findsOneWidget);
        // No computer on: nothing to take a CLAUDE.md from.
        expect(find.text(s.contextImport), findsNothing);
        await tester.scrollUntilVisible(
          find.text(sub.context),
          200,
          scrollable: list,
        );
        expect(find.text(sub.context), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(sub.notes),
          200,
          scrollable: list,
        );
        expect(find.text(s.contextNotesHint), findsOneWidget);
        // The parent's is changed in the parent: a tap goes there.
        await tester.scrollUntilVisible(
          find.text(top.context),
          -200,
          scrollable: list,
        );
        await tester.ensureVisible(find.text(top.context));
        await tester.pumpAndSettle();
        await tester.tap(find.text(top.context));
        await tester.pumpAndSettle();
        expect(find.text(s.contextParents.toUpperCase()), findsNothing);
        await tester.scrollUntilVisible(
          find.text(top.context),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        // To the end of the list, so the tile is whole on screen.
        await tester.drag(find.byType(ListView).last, const Offset(0, -800));
        await tester.pumpAndSettle();
        await tester.tap(find.text(top.context));
        await tester.pumpAndSettle();
        expect(find.text(s.contextOwnHint), findsWidgets);
        expect(find.byType(TextField), findsOneWidget);
        tester
            .state<NavigatorState>(find.byType(Navigator).first)
            .popUntil((r) => r.isFirst);
        await tester.pumpAndSettle();

        Agents.instance.projects = const [];
        await pump(tester, code, ChatContextScreen(chat: top));
        expect(find.text(s.contextNoProject), findsOneWidget);
      });

      testWidgets('suggests shortening a big context in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final big = AgentProject(
          id: 'p',
          name: 'Caldo',
          context: 'One more decision kept. ' * 1600,
        );
        final chat = Chat(
          id: 'a',
          workerId: 'w',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: DateTime(2026, 11, 29),
          title: 'Release',
          projectId: 'p',
        );
        Agents.instance
          ..projects = [big]
          ..chats = [chat];
        addTearDown(() {
          Agents.instance
            ..projects = const []
            ..chats = const [];
        });
        expect(
          roughTokens(Agents.instance.startContextOf(chat)!),
          greaterThan(bigContext),
        );
        await pump(tester, code, ChatContextScreen(chat: chat));
        expect(find.text(s.contextBig), findsOneWidget);
        expect(find.text(s.contextShorten), findsOneWidget);
      });

      testWidgets("suggests briefing long project info in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        final long = AgentProject(
          id: 'p',
          name: 'Caldo',
          context: List.filled(300, 'One decision, one line.').join('\n'),
        );
        const short = AgentProject(id: 'q', name: 'Notes', context: 'Brief.');
        Agents.instance.projects = [long, short];
        addTearDown(() => Agents.instance.projects = const []);
        await pump(tester, code, const ProjectsScreen());
        final tokens = NumberFormat.compact().format(
          InfoSize.of(long.context).tokens,
        );
        expect(find.text(s.infoSize('300', tokens)), findsOneWidget);
        expect(find.text(s.infoSize('1', '2')), findsOneWidget);
        // Only the long one is said to be long, and offered a brief.
        expect(find.text(s.infoLong), findsOneWidget);
        expect(find.text(s.infoBrief), findsOneWidget);
        await tester.tap(find.text(s.infoBrief));
        await tester.pumpAndSettle();
        expect(find.byType(NewChatScreen), findsOneWidget);
        final form = tester.widget<NewChatScreen>(find.byType(NewChatScreen));
        expect(form.project, 'p');
        expect(form.draft, briefMessage(long));
        expect(form.draft, contains('300 lines'));
      });

      testWidgets('sends tasks on in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['opus', 'sonnet'],
                efforts: ['low', 'high'],
              ),
              // It would run a task's words as commands.
              AgentKind(id: 'shell', label: 'Shell', prompt: 'type'),
              // Told nothing first, so no use for a task.
              AgentKind(id: 'repl', label: 'Repl', prompt: 'none'),
            ],
          ),
        ];
        final provider = TaskProvider();
        addTearDown(provider.dispose);
        await pump(
          tester,
          code,
          ChangeNotifierProvider.value(
            value: provider,
            child: const NewChatScreen(
              tasks: [
                Task(
                  id: 1,
                  listId: 1,
                  title: 'Tidy the downloads',
                  createdAt: 0,
                ),
                Task(id: 2, listId: 1, title: 'Read the logs', createdAt: 0),
              ],
            ),
          ),
        );
        expect(find.text(s.sendToAgents), findsOneWidget);
        expect(find.text('Tidy the downloads'), findsOneWidget);
        expect(find.text('Read the logs'), findsOneWidget);
        expect(find.text('Claude'), findsOneWidget);
        expect(find.text('Shell'), findsNothing);
        expect(find.text('Repl'), findsNothing);
        // Each chat is titled by its task.
        expect(find.text(s.chatTitle.toUpperCase()), findsNothing);
        expect(find.text(s.chatForEach), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatStartEach(2)),
          300,
          scrollable: list,
        );
        // Both due already: nothing to wait for.
        expect(find.text(s.chatStartsWhenDue), findsNothing);
      });

      testWidgets('offers to start when due in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        AgentWorker worker({required bool tasks}) => AgentWorker(
          id: 'w',
          name: 'desk',
          home: '/home/someone',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [AgentKind(id: 'claude', label: 'Claude', tasks: tasks)],
        );
        final provider = TaskProvider();
        addTearDown(provider.dispose);
        final tomorrow = DateTime.now().add(const Duration(days: 1));
        Future<void> open() => pump(
          tester,
          code,
          ChangeNotifierProvider.value(
            value: provider,
            child: NewChatScreen(
              tasks: [
                Task(
                  id: 1,
                  listId: 1,
                  title: 'Renew the domain',
                  dueAt: tomorrow.millisecondsSinceEpoch,
                  createdAt: 0,
                ),
              ],
            ),
          ),
        );
        // A worker from before could never start a chat left waiting.
        Agents.instance.workers = [worker(tasks: false)];
        await open();
        expect(find.text(s.chatStartsWhenDue), findsNothing);

        Agents.instance.workers = [worker(tasks: true)];
        await open();
        expect(find.text(s.chatStartsWhenDueHint), findsOneWidget);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
        await tester.tap(find.text(s.chatStartsWhenDue));
        await tester.pump();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      });

      testWidgets('only saves a chat of its own in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const [],
            agents: const [
              AgentKind(id: 'claude', label: 'Claude', held: true),
            ],
          ),
        ];
        await pump(tester, code, const NewChatScreen());
        // Never begun from the form: started from its own screen.
        expect(find.text(s.save), findsOneWidget);
        expect(find.text(s.chatStartNow), findsNothing);
        expect(find.byType(TextField), findsNothing);
      });

      testWidgets('tells a chat left for later in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = [
            Chat(
              id: 'a',
              workerId: 'w',
              agent: 'claude',
              title: 'Alpha',
              state: ChatState.waiting,
              updatedAt: now,
            ),
            Chat(
              id: 'b',
              workerId: 'w',
              agent: 'claude',
              title: 'Bravo',
              state: ChatState.waiting,
              taskUuid: 't',
              updatedAt: now,
            ),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        expect(find.textContaining('${s.chatHeld} · '), findsOneWidget);
        expect(find.textContaining('${s.chatWaiting} · '), findsOneWidget);
      });

      testWidgets('moves a chat to another agent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['opus', 'sonnet'],
                talks: true,
                settings: true,
                switches: true,
              ),
              AgentKind(
                id: 'codex',
                label: 'Codex',
                models: ['gpt-5.5'],
                talks: true,
                settings: true,
                switches: true,
              ),
              // Not spoken to in messages: no home for a chat.
              AgentKind(id: 'llama', label: 'Llama', switches: true),
            ],
          ),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Tidy the repo',
            model: 'opus',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
            inChat: true,
          ),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const []
            ..workers = const [];
        });
        await pump(tester, code, const ChatProfileScreen(chat: 'c'));
        expect(find.text(s.chatAgent), findsOneWidget);
        Future<void> pick(String agent) async {
          await tester.ensureVisible(find.text(s.chatAgent));
          await tester.tap(find.text(s.chatAgent));
          await tester.pumpAndSettle();
          await tester.tap(find.text(agent).last);
          await tester.pumpAndSettle();
        }

        await tester.ensureVisible(find.text(s.chatAgent));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.chatAgent));
        await tester.pumpAndSettle();
        expect(find.text('Codex'), findsOneWidget);
        expect(find.text('Llama'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // Asked first, as it begins afresh: let be, nothing changes.
        await pick('Codex');
        expect(find.text(s.chatSwitchHint('Claude', 'Codex')), findsOneWidget);
        await tester.tap(find.text(s.cancel));
        await tester.pumpAndSettle();
        expect(saved, isEmpty);
        expect(find.text('opus'), findsOneWidget);
        await pick('Codex');
        await tester.tap(find.text(s.chatSwitch));
        await tester.pumpAndSettle();
        // Saved at once; the old agent's model goes with it.
        expect(saved.single, containsPair('agent', 'codex'));
        expect(saved.single, containsPair('model', null));
        expect(find.text('opus'), findsNothing);
        expect(find.text(s.save), findsNothing);
      });

      testWidgets("shows a chat's profile in ${S.names[code]}", (tester) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                talks: true,
                settings: true,
                compacts: true,
                subchats: true,
              ),
            ],
          ),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Fix sync on resume',
            state: ChatState.idle,
            updatedAt: now,
            createdAt: now,
            inChat: true,
          ),
          Chat(
            id: 'd',
            workerId: 'w',
            agent: 'claude',
            title: 'Write the resume test',
            state: ChatState.running,
            updatedAt: now,
            inChat: true,
            parentId: 'c',
          ),
        ];
        final feed = TalkFeed.held('c', [
          ChatItem(
            id: '1',
            seq: 1,
            kind: 'user',
            body: const {
              'text': 'The log',
              'files': [
                {'key': 'c/k', 'name': 'sync.log', 'mime': 'text/plain'},
              ],
            },
            at: now,
          ),
          ChatItem(
            id: '2',
            seq: 2,
            kind: 'text',
            body: const {
              'text':
                  'See https://example.com/a. and https://example.com/a again',
            },
            at: now,
          ),
          const ChatItem(
            id: '3',
            seq: 3,
            kind: 'tool',
            body: {'text': 'https://example.com/tool'},
          ),
        ]);
        addTearDown(() {
          feed.dispose();
          Agents.instance
            ..chats = const []
            ..workers = const [];
        });
        await pump(tester, code, ChatProfileScreen(chat: 'c', feed: feed));
        await tester.pumpAndSettle();
        // Large: its name, when it began and where it runs; what is done
        // to it as tiles.
        expect(
          find.widgetWithText(TextField, 'Fix sync on resume'),
          findsOneWidget,
        );
        expect(
          find.text('${s.chatBegun(Dates.time(now))} · desk · ~'),
          findsOneWidget,
        );
        for (final tile in [s.chatStop, s.chatMute, s.chatCompact]) {
          expect(find.text(tile), findsOneWidget);
        }
        expect(find.text(s.chatSubchat), findsOneWidget);
        // Its subchats first, as the list has them, then what was said.
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.newSubchat),
          200,
          scrollable: list,
        );
        expect(find.text('Write the resume test'), findsOneWidget);
        expect(find.text('${s.subchats} 1'), findsOneWidget);
        final files = find.text('${s.chatFiles} 1', skipOffstage: false);
        await tester.ensureVisible(files);
        await tester.pumpAndSettle();
        await tester.tap(files);
        await tester.pumpAndSettle();
        expect(find.text('sync.log'), findsOneWidget);
        expect(find.text('${s.chatYou} · ${Dates.time(now)}'), findsOneWidget);
        // Each link once, its stop left off; a tool's output isn't said.
        // The tabs scroll sideways when they don't fit.
        final links = find.text('${s.chatLinks} 1', skipOffstage: false);
        await tester.ensureVisible(links);
        await tester.pumpAndSettle();
        await tester.tap(links);
        await tester.pumpAndSettle();
        expect(find.text('example.com/a'), findsOneWidget);
        expect(find.text('example.com/tool'), findsNothing);
        const browser = MethodChannel('caldo/updates');
        final messenger = tester.binding.defaultBinaryMessenger;
        final opened = <MethodCall>[];
        messenger.setMockMethodCallHandler(browser, (call) async {
          opened.add(call);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(browser, null));
        await tester.tap(find.text('example.com/a'));
        await tester.pump();
        expect(opened.single.method, 'open');
        expect(opened.single.arguments, {'url': 'https://example.com/a'});
        expect(find.text(s.chatLinkCopied), findsNothing);
        // No pull requests without a server: no tab for them.
        expect(find.textContaining(s.chatPulls), findsNothing);
      });

      testWidgets("chooses a chat's permission sets in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                permissions: ['auto', 'default'],
                talks: true,
                settings: true,
              ),
            ],
          ),
        ];
        Agents.instance.allowSets = const [
          AllowSet(id: 'f', name: 'Flutter', rules: ['Bash(flutter test *)']),
          AllowSet(id: 'g', name: 'GitHub', rules: ['Bash(gh pr *)']),
        ];
        Agents.instance.chats = [
          Chat.fromJson({
            'id': 'c',
            'worker_id': 'w',
            'agent': 'claude',
            'state': 'idle',
            'mode': 'chat',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
            'allow_sets': ['f'],
          }),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const []
            ..workers = const []
            ..allowSets = const [];
        });
        expect(Agents.instance.chats.single.allowSets, ['f']);
        await pump(tester, code, const ChatProfileScreen(chat: 'c'));
        // Under More, among what is changed seldom.
        await tester.scrollUntilVisible(
          find.text(s.permissionSets),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Flutter'), findsOneWidget);
        await tester.tap(find.text(s.permissionSets));
        await tester.pumpAndSettle();
        await tester.tap(find.text('GitHub'));
        await tester.pumpAndSettle();
        // Saved as the sheet is left, not on each tick.
        expect(saved, isEmpty);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(saved.single, {
          'allow_sets': ['f', 'g'],
        });
        await tester.tap(find.text(s.permissionSets));
        await tester.pumpAndSettle();
        // The sets, and one opened as it is written.
        await tester.tap(find.text(s.editPermissionSets));
        await tester.pumpAndSettle();
        expect(find.text(s.permissionSets), findsOneWidget);
        await tester.tap(find.text('Flutter'));
        await tester.pumpAndSettle();
        expect(find.text(s.editPermissionSet), findsOneWidget);
        expect(find.text('Bash(flutter test *)'), findsOneWidget);
      });

      testWidgets("shows a chat's settings in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        AgentWorker worker({required bool settings}) => AgentWorker(
          id: 'w',
          name: 'a-rather-long-computer-name',
          home: '/home/someone',
          seenAt: DateTime.now(),
          dirs: const ['/home/someone'],
          agents: [
            AgentKind(
              id: 'claude',
              label: 'Claude',
              models: const ['fable', 'opus', 'sonnet', 'haiku'],
              efforts: const ['low', 'medium', 'high', 'xhigh', 'max'],
              permissions: const ['auto', 'manual', 'acceptEdits', 'plan'],
              plugins: const ['clangd-lsp@claude-plugins-official'],
              skills: const ['clean-code'],
              rules: true,
              settings: settings,
            ),
          ],
        );
        Agents.instance.workers = [worker(settings: true)];
        Agents.instance.rules = const [
          AgentRule(id: 'r', name: 'Brief', body: 'Be brief, as now.'),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Tidy the repo',
            model: 'my-own-model',
            effort: 'high',
            dir: '/home/someone/dev/src/Caldo',
            permission: 'plan',
            skills: const ['gone-skill'],
            rules: const [
              (name: 'Brief', body: 'Be brief.'),
              (name: 'Old rule', body: 'Since deleted.'),
            ],
            state: ChatState.idle,
            updatedAt: DateTime.now(),
            inChat: true,
          ),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const [];
        });
        // Opened over the chat, as its menu does.
        await pump(
          tester,
          code,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ChatProfileScreen(chat: 'c'),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        // Its profile, its name large, changed where it stands.
        expect(find.byType(ChatProfileScreen), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Tidy the repo'), findsOneWidget);
        // A model written in shows as its own choice.
        expect(find.text('my-own-model'), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatSettingsHint('Claude')),
          100,
          scrollable: list,
        );
        // Kept, and a skill the worker no longer offers, so it can go.
        await tester.scrollUntilVisible(
          find.text('Brief, Old rule'),
          100,
          scrollable: list,
        );
        expect(find.text('gone-skill'), findsOneWidget);
        await tester.tap(find.text(s.agentRules));
        await tester.pumpAndSettle();
        expect(find.text('Old rule'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // Where it runs, a line under the title: it can't change.
        final title = find.byType(TextField);
        await tester.scrollUntilVisible(title, -300, scrollable: list);
        expect(
          find.text('a-rather-long-computer-name · ~/dev/src/Caldo'),
          findsOneWidget,
        );
        expect(find.text(s.save), findsNothing);
        expect(find.text(s.cancel), findsNothing);
        expect(saved, isEmpty);
        // Carrying on after every limit, off as it began, saved as it is
        // turned.
        final carry = find.text(s.chatCarryOnAlways);
        final carrySwitch = find.byType(Switch);
        await tester.scrollUntilVisible(carry, 100, scrollable: list);
        await tester.ensureVisible(carry);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(carrySwitch).value, isFalse);
        await tester.tap(carry);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(carrySwitch).value, isTrue);
        expect(saved.single, {'carry_on': true});
        // The title, saved as the page is left.
        await tester.scrollUntilVisible(title, -300, scrollable: list);
        await tester.enterText(title, 'New chat title');
        await tester.pumpAndSettle();
        expect(find.text(s.save), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ChatProfileScreen), findsNothing);
        expect(saved.last, containsPair('title', 'New chat title'));

        // A worker from before can't take them: said, not offered.
        Agents.instance.workers = [worker(settings: false)];
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(
          find.text(s.chatSettingsOld('a-rather-long-computer-name')),
          findsOneWidget,
        );
      });

      testWidgets("shows a chat's usage in ${S.names[code]}", (tester) async {
        final soon =
            DateTime.now()
                .add(const Duration(hours: 2))
                .millisecondsSinceEpoch /
            1000;
        final usage = ChatUsage.of({
          'model': 'claude-opus-5-5[1m]',
          'context': 812345,
          'window': 1000000,
          'input': 1234,
          'output': 98765,
          'cacheRead': 12345678,
          'cacheWrite': 234567,
          'cost': 12.3456,
          'turns': 42,
          'working': 3723000,
          'limits': [
            limitRow('five_hour', 0.91, resets: soon),
            limitRow('seven_day', 0.14, resets: soon + 86400),
            limitRow('seven_day_opus', 0.5),
          ],
          'limited': 'allowed_warning',
          'limitsAt': DateTime.now().millisecondsSinceEpoch,
        })!;
        final changes = ValueNotifier(0);
        addTearDown(changes.dispose);
        await pump(
          tester,
          code,
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  ChatUsageStrip(
                    usage: usage,
                    onTap: () => showChatUsage(
                      context,
                      changes: changes,
                      read: () => usage,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final s = S.forCode(code);
        expect(find.byType(ChatUsageStrip), findsOneWidget);
        await tester.tap(find.byType(ChatUsageStrip));
        await tester.pumpAndSettle();
        expect(find.text(s.usageTitle), findsOneWidget);
        expect(find.text('81%'), findsOneWidget);
        expect(find.text('91%'), findsOneWidget);
        expect(find.text(s.usageLimitNear), findsOneWidget);
        expect(find.textContaining('Opus'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text(r'$12.35'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('42'), findsOneWidget);
      });

      testWidgets("lists a chat's usage in ${S.names[code]}", (tester) async {
        final usage = ChatUsage.of({
          'context': 812345,
          'window': 1000000,
          'cost': 12.3456,
          'turns': 42,
          'limits': [limitRow('five_hour', 0.91)],
        })!;
        await pump(
          tester,
          code,
          Scaffold(
            body: Center(
              child: SizedBox(width: 240, child: ChatUsageBrief(usage: usage)),
            ),
          ),
        );
        final s = S.forCode(code);
        final line = tester.widget<Text>(
          find.descendant(
            of: find.byType(ChatUsageBrief),
            matching: find.byType(Text),
          ),
        );
        expect(line.data, contains(s.usageContextShort('81%')));
        expect(line.data, contains(r'$12.35'));
        expect(line.data, contains(s.usageTurns(42)));
        // The account's limits are the strip's, not a chat's.
        expect(line.data, isNot(contains('91%')));
      });

      testWidgets('lists accounts in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        final ahead =
            DateTime.now()
                .add(const Duration(hours: 3))
                .millisecondsSinceEpoch /
            1000;
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'a-rather-long-computer-name',
            seenAt: DateTime.now(),
            dirs: const [],
            agents: const [
              AgentKind(id: 'claude', label: 'Claude', accounts: true),
              AgentKind(id: 'codex', label: 'Codex', accounts: true),
            ],
          ),
        ];
        AgentAccount account(
          String id,
          String agent,
          AccountState state, {
          bool main = false,
          String? url,
          String? hint,
          ChatUsage? usage,
          String? note,
        }) => AgentAccount(
          id: id,
          workerId: 'w',
          agent: agent,
          state: state,
          created: DateTime.now(),
          main: main,
          email: main ? 'someone.with.a.long.address@example.com' : null,
          plan: main ? 'max' : null,
          loginUrl: url,
          loginHint: hint,
          usage: usage,
          note: note,
        );
        Agents.instance.accounts = [
          account(
            'a',
            'claude',
            AccountState.ready,
            main: true,
            usage: ChatUsage.of({
              'limits': [
                limitRow('five_hour', 0.65, resets: ahead),
                limitRow('seven_day', 0.06, resets: ahead + 86400 * 5),
                // Its window started again since: read as nothing used.
                limitRow('seven_day_opus', 0.97, resets: 1),
              ],
              'limitsAt': DateTime.now().millisecondsSinceEpoch,
            }),
          ),
          account(
            'b',
            'claude',
            AccountState.signingIn,
            url: 'https://claude.com/cai/oauth/authorize?code=true',
          ),
          account(
            'c',
            'codex',
            AccountState.signingIn,
            url: 'https://auth.openai.com/codex/device',
            hint: 'AB12-CD3EF',
          ),
          account(
            'd',
            'codex',
            AccountState.failed,
            note: 'The sign-in was not finished within 20 minutes.',
          ),
        ];
        await pump(tester, code, const WorkersScreen());
        expect(
          find.text('someone.with.a.long.address@example.com'),
          findsOneWidget,
        );
        Finder accountIcon(String agent) => find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is AssetImage &&
              (widget.image as AssetImage).assetName ==
                  'assets/icon/$agent.png',
        );
        expect(find.text('Claude · max'), findsOneWidget);
        expect(accountIcon('claude'), findsWidgets);
        expect(find.text('65%'), findsOneWidget);
        expect(find.text('0%'), findsOneWidget);
        expect(find.text(s.usageResetSince), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.accountSend),
          100,
          scrollable: list,
        );
        expect(find.text(s.accountOpenPage), findsWidgets);
        await tester.scrollUntilVisible(
          find.text('AB12-CD3EF'),
          100,
          scrollable: list,
        );
        expect(accountIcon('codex'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text(s.accountSignIn),
          100,
          scrollable: list,
        );
        expect(find.text(s.accountSignIn), findsOneWidget);

        // Chosen on a new chat's form, its limits beside its name.
        await pump(tester, code, const NewChatScreen());
        await tester.tap(find.text(s.chatAccount));
        await tester.pumpAndSettle();
        // Its limits beside its name in the sheet, the row above it too.
        expect(
          find.textContaining('someone.with.a.long.address@example.com'),
          findsNWidgets(2),
        );
        expect(find.text(s.addAccount), findsOneWidget);

        await pump(tester, code, const NewAccountScreen());
        expect(find.text('Codex'), findsOneWidget);
        expect(
          find.text(s.accountAddHint('a-rather-long-computer-name')),
          findsOneWidget,
        );
      });

      testWidgets('asks questions in ${S.names[code]}', (tester) async {
        final feed = TalkFeed.held('c', [
          const ChatItem(
            id: 'ask:r1',
            seq: 0,
            kind: 'ask',
            body: {
              'tool': 'AskUserQuestion',
              'line': 'Which colour should the badge be?',
              'choices': ['answer', 'deny'],
              'questions': [
                {
                  'question': 'Which colour should the badge be?',
                  'header': 'Colour',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'Red, like the Sunday numbers',
                      'description':
                          'The one signal colour the calendar already has',
                    },
                    {'label': 'Grey', 'description': ''},
                  ],
                },
                {
                  'question': 'Where should it show?',
                  'header': 'Places',
                  'multiSelect': true,
                  'options': [
                    {'label': 'Schedule', 'description': ''},
                    {'label': 'Calendar', 'description': ''},
                    {'label': 'Widget', 'description': ''},
                  ],
                },
              ],
            },
          ),
        ]);
        addTearDown(feed.dispose);
        final said = <(String, String, Map<String, String>)>[];
        await pump(
          tester,
          code,
          Scaffold(
            body: TalkView(
              feed: feed,
              working: false,
              onAnswer: (item, choice, answers) =>
                  said.add((item, choice, answers)),
            ),
          ),
        );
        final s = S.forCode(code);
        Finder answer() => find.widgetWithText(FilledButton, s.chatAnswer);
        // Not until every question has an answer.
        expect(tester.widget<FilledButton>(answer()).onPressed, isNull);
        await tester.tap(find.text('Grey'));
        await tester.tap(find.text('Red, like the Sunday numbers'));
        await tester.tap(find.text('Widget'));
        await tester.tap(find.text('Schedule'));
        await tester.pump();
        expect(tester.widget<FilledButton>(answer()).onPressed, isNotNull);
        // Words of one's own, after the options picked.
        await tester.tap(find.text(s.chatOther).last);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Board too');
        await tester.tap(find.text(s.save));
        await tester.pumpAndSettle();
        await tester.tap(answer());
        expect(said, hasLength(1));
        expect((said.single.$1, said.single.$2), ('ask:r1', 'answer'));
        expect(said.single.$3, {
          'Which colour should the badge be?': 'Red, like the Sunday numbers',
          'Where should it show?': 'Schedule, Widget, Board too',
        });
      });

      testWidgets('draws a chat in ${S.names[code]}', (tester) async {
        final feed = TalkFeed.held('c', [
          const ChatItem(
            id: 'u',
            seq: 0,
            kind: 'user',
            body: {
              'text': 'How many files are there?',
              'files': [
                {
                  'name': 'a photo with a rather long name of its own.jpg',
                  'mime': 'image/jpeg',
                  'size': 2202010,
                },
                {'name': 'notes.txt', 'mime': 'text/plain', 'size': 12},
              ],
            },
          ),
          const ChatItem(
            id: 't',
            seq: 1,
            kind: 'tool',
            body: {
              'name': 'Bash',
              'line': 'ls -A | wc -l; ls -la --color=never /a/rather/long/path',
              'output': '3',
              'done': true,
            },
          ),
          const ChatItem(
            id: 'k',
            seq: 2,
            kind: 'thinking',
            body: {'text': 'Counting.'},
          ),
          const ChatItem(
            id: 'a',
            seq: 3,
            kind: 'text',
            body: {
              'text':
                  '## Files\n\nThere are **3**: `a`, `b` and `c`.\n\n'
                  '- one\n- two\n  carried on\n1. first\n\n'
                  '> quoted\n\n'
                  '| name | size |\n|---|---|\n| a | 0 |\n\n'
                  '```sh\nls -la --color=never /a/rather/long/path/to/look/in\n```',
            },
          ),
          const ChatItem(
            id: 'q',
            seq: 4,
            kind: 'ask',
            body: {
              'tool': 'Write',
              'line': '/home/someone/dev/src/Caldo/lib/a_long_file_name.dart',
              'detail': 'hi',
              'choices': ['allow', 'always', 'deny'],
            },
          ),
          const ChatItem(
            id: 'n',
            seq: 5,
            kind: 'note',
            body: {'text': 'Context compacted.'},
          ),
          const ChatItem(
            id: 'm',
            seq: 6,
            kind: 'user',
            body: {
              'text': 'Do the tests pass?',
              'sender': {
                'chat': 'abcd1234-ffff',
                'title': 'Planning the release of the next version, at length',
                'waits': true,
              },
            },
          ),
        ]);
        addTearDown(feed.dispose);
        await pump(
          tester,
          code,
          Scaffold(
            body: TalkView(feed: feed, working: true, onAnswer: (_, _, _) {}),
          ),
        );
        final s = S.forCode(code);
        // Another chat's message says whose it is, cut to a line.
        expect(
          find.text(
            s.chatFrom('Planning the release of the next version, at length'),
          ),
          findsOneWidget,
        );
        expect(find.text(s.chatAllow), findsOneWidget);
        expect(find.text(s.chatWorking), findsOneWidget);
        // Opened at the foot: the tool is above, scrolled to.
        await tester.scrollUntilVisible(
          find.text('Bash'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Bash'));
        await tester.pump();
        expect(find.text('3'), findsWidgets);
        // The files sent with the first message, by name, over its words.
        await tester.scrollUntilVisible(
          find.text('notes.txt'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          tester.getTopLeft(find.text('notes.txt')).dy,
          lessThan(
            tester.getTopLeft(find.text('How many files are there?')).dy,
          ),
        );
      });

      testWidgets(
        'offers to carry on after the usage limit in ${S.names[code]}',
        (tester) async {
          const colour = Color(0xFF5C4024);
          final previous = Look.current;
          Look.current = previous.withColour(
            Surface.usageLimit,
            Brightness.dark,
            colour,
          );
          addTearDown(() => Look.current = previous);
          final resets = DateTime.now().add(const Duration(hours: 2));
          final said = [
            const ChatItem(
              id: 'u',
              seq: 0,
              kind: 'user',
              body: {'text': 'Go on.'},
            ),
            ChatItem(
              id: 'l1',
              seq: 1,
              kind: 'note',
              body: {
                'text': 'Stopped at the usage limit.',
                'limit': true,
                'resets': resets.millisecondsSinceEpoch,
              },
            ),
          ];
          final asked = <String>[];
          Future<void> show(
            List<ChatItem> items, {
            DateTime? carryOnAt,
            bool savingCarryOn = false,
          }) async {
            final feed = TalkFeed.held('c', items);
            addTearDown(feed.dispose);
            await pump(
              tester,
              code,
              Scaffold(
                body: TalkView(
                  feed: feed,
                  working: false,
                  onAnswer: (_, _, _) {},
                  onCarry: (item) => asked.add(item.id),
                  carryOnAt: carryOnAt,
                  savingCarryOn: savingCarryOn,
                  usage: ChatUsage(
                    limits: [
                      UsageLimit(name: 'five_hour', used: 1, resets: resets),
                    ],
                  ),
                ),
              ),
            );
          }

          await show(said);
          final s = S.forCode(code);
          // Which limit, and when it resets.
          expect(find.text(s.chatLimitTitle), findsOneWidget);
          expect(find.textContaining(s.usageFiveHours), findsOneWidget);
          final card = find.ancestor(
            of: find.text(s.chatLimitTitle),
            matching: find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.usageLimit,
            ),
          );
          expect(
            SurfaceBox.drawnOf(tester.element(card), Surface.usageLimit).colour,
            colour,
          );
          // Not asked for until switched on.
          final row = find.text(s.chatCarryOnReset);
          expect(row, findsOneWidget);
          expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
          expect(asked, isEmpty);
          await tester.tap(find.byType(Switch));
          expect(asked, ['l1']);

          await show(said, savingCarryOn: true);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          await tester.tap(row);
          expect(asked, ['l1']);

          final at = CarryOn.at(resets, DateTime.now());
          final scheduled = find.text(
            s.chatCarryOnScheduled(LaterList.whenOf(at, h24: false)),
          );
          await show(said, carryOnAt: at);
          expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
          expect(scheduled, findsOneWidget);
          await tester.tap(find.byType(Switch));
          expect(asked, ['l1', 'l1']);

          await show(said);
          expect(scheduled, findsNothing);
          await show(
            said,
            carryOnAt: DateTime.now().subtract(const Duration(minutes: 1)),
          );
          expect(find.text(s.chatCarryOnWaiting), findsOneWidget);

          // Once it carried on, or the user wrote again, it is only said;
          // the words it was told to carry on with aren't drawn as theirs.
          await show([
            ...said,
            const ChatItem(
              id: 'u2',
              seq: 2,
              kind: 'user',
              body: {'text': CarryOn.words},
            ),
          ]);
          expect(
            find.byIcon(Icons.pause_circle_outline_rounded),
            findsOneWidget,
          );
          expect(find.text(s.chatAtLimit), findsOneWidget);
          expect(find.text(s.chatCarriedOn), findsOneWidget);
          expect(find.text(CarryOn.words), findsNothing);
          expect(row, findsNothing);
          expect(find.byType(Switch), findsNothing);

          // Nor those it is told after its program was cut off.
          await show([
            ...said,
            const ChatItem(
              id: 'u3',
              seq: 2,
              kind: 'user',
              body: {'text': CutOff.words},
            ),
          ]);
          expect(find.text(s.chatCarriedOnCut), findsOneWidget);
          expect(find.text(CutOff.words), findsNothing);
        },
      );

      testWidgets('lists what is left for later in ${S.names[code]}', (
        tester,
      ) async {
        final now = DateTime.now();
        final soon = LaterLine(
          id: 1,
          text: 'Carry on with the migration and run every test after it\nok',
          at: now.add(const Duration(minutes: 30)),
        );
        final later = LaterLine(
          id: 2,
          text: 'Go on.',
          at: DateTime(now.year, now.month, now.day + 3, 9),
        );
        LaterLine? tapped, deleted;
        await pump(
          tester,
          code,
          Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: LaterList(
                lines: [soon, later],
                onTap: (l) => tapped = l,
                onDelete: (l) => deleted = l,
              ),
            ),
          ),
        );
        // Only its first line, and a day named when it is not today.
        expect(find.textContaining('every test'), findsOneWidget);
        expect(find.textContaining('\nok'), findsNothing);
        expect(
          find.text(LaterList.whenOf(later.at, h24: false)),
          findsOneWidget,
        );
        await tester.tap(find.text('Go on.'));
        expect(tapped, later);
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        expect(deleted, soon);
      });

      testWidgets('tells ready chats from finished ones in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Chat chat(String id, String title, ChatState state) => Chat(
          id: id,
          workerId: 'w',
          agent: 'claude',
          title: title,
          state: state,
          note: state == ChatState.finished ? 'Finished the work.' : null,
          updatedAt: now,
        );
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = [
            chat('a', 'Alpha', ChatState.idle),
            chat('b', 'Bravo', ChatState.running),
            chat('c', 'Charlie', ChatState.asking),
            chat('d', 'Delta', ChatState.finished),
            chat('e', 'Echo', ChatState.yourTurn),
            chat('f', 'Foxtrot', ChatState.limited),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        for (final word in [
          s.chatIdle,
          s.chatRunning,
          s.chatFinished,
          s.chatLimited,
        ]) {
          expect(find.textContaining('$word · '), findsOneWidget);
        }
        // A turn ended asking the user something waits for them, as a
        // question asked does.
        expect(find.textContaining('${s.chatAsking} · '), findsNWidgets(2));
        for (final (title, mark) in [
          ('Delta', find.byIcon(Icons.done_all_rounded)),
          ('Foxtrot', find.byType(LimitRing)),
        ]) {
          final card = find.ancestor(
            of: find.text(title),
            matching: find.byType(InkWell),
          );
          final found = find.descendant(of: card, matching: mark);
          expect(found, findsOneWidget);
          // In the corner of its agent's logo, as a messenger marks who
          // is online.
          final logo = tester.getRect(
            find.descendant(of: card, matching: find.byType(Image)),
          );
          final at = tester.getCenter(found);
          expect(at.dx, greaterThan(logo.center.dx));
          expect(at.dy, greaterThan(logo.center.dy));
        }
        // Finished, it still takes a message: its program runs.
        expect(chat('d', 'Delta', ChatState.finished).live, isTrue);
        expect(chat('e', 'Echo', ChatState.yourTurn).live, isTrue);
      });

      testWidgets('picks out chats in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = Chat.listOrder([
            Chat(
              id: 'a',
              workerId: 'w',
              agent: 'claude',
              title: 'Alpha',
              state: ChatState.idle,
              updatedAt: now,
            ),
            Chat(
              id: 'b',
              workerId: 'w',
              agent: 'claude',
              title: 'Bravo',
              state: ChatState.ended,
              updatedAt: now.subtract(const Duration(days: 2)),
              pinnedAt: now,
            ),
            Chat(
              id: 'c',
              workerId: 'w',
              agent: 'claude',
              title: 'Charlie',
              state: ChatState.ended,
              updatedAt: now.subtract(const Duration(days: 1)),
            ),
          ]);
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        // The pinned one on top, older though it is.
        expect([for (final c in Agents.instance.chats) c.id], ['b', 'a', 'c']);

        await pump(tester, code, const AgentsScreen());
        expect(
          tester.getTopLeft(find.text('Bravo')).dy,
          lessThan(tester.getTopLeft(find.text('Alpha')).dy),
        );
        expect(find.byIcon(Icons.push_pin), findsOneWidget);

        // No hairlines between the chats.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).shape != BoxShape.circle &&
                (w.decoration as BoxDecoration).border != null,
          ),
          findsNothing,
        );

        // A picked chat is marked as Telegram marks one: a tick on green
        // in its logo's corner, its row left uncoloured; the rest keep
        // their state marks.
        final ticks = find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == const Color(0xFF78BF55),
        );
        expect(ticks, findsNothing);
        await tester.longPress(find.text('Alpha'));
        await tester.pump();
        expect(find.text(s.selectedCount(1)), findsOneWidget);
        expect(Selection.anyActive, isTrue);
        expect(ticks, findsOneWidget);
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text('Alpha'),
              matching: find.byType(InkWell),
            ),
            matching: ticks,
          ),
          findsOneWidget,
        );
        expect(
          tester
              .element(find.text('Alpha'))
              .findAncestorWidgetOfExactType<Material>()!
              .color,
          Colors.transparent,
        );
        expect(find.byTooltip(s.chatPin), findsOneWidget);
        // Alpha's program runs: it can be stopped.
        expect(find.byTooltip(s.chatStop), findsOneWidget);
        expect(find.byTooltip(s.delete), findsOneWidget);

        // A tap picks now, rather than opening the chat.
        await tester.tap(find.text('Bravo'));
        await tester.pump();
        expect(find.text(s.selectedCount(2)), findsOneWidget);
        expect(find.byType(ChatScreen), findsNothing);
        expect(find.byTooltip(s.chatPin), findsOneWidget);

        await tester.tap(find.text('Alpha'));
        await tester.pump();
        // Only pinned ones left: they can be let go of; none to stop.
        expect(find.byTooltip(s.chatUnpin), findsOneWidget);
        expect(find.byTooltip(s.chatStop), findsNothing);

        await tester.tap(find.byTooltip(s.chatSelectAll));
        await tester.pump();
        expect(find.text(s.selectedCount(3)), findsOneWidget);
        expect(ticks, findsNWidgets(3));
        expect(find.byTooltip(s.chatSelectAll), findsNothing);

        // Back puts them down, and stays on the tab.
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.text(s.agents), findsOneWidget);
        expect(Selection.anyActive, isFalse);
        expect(find.byTooltip(s.delete), findsNothing);
      });

      testWidgets('begins a subchat as its parent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            for (final (id, name) in [('w', 'desk'), ('x', 'laptop')])
              AgentWorker(
                id: id,
                name: name,
                home: '/home/someone',
                seenAt: now,
                dirs: const [],
                agents: [
                  AgentKind.fromJson({
                    'id': 'claude',
                    'label': 'Claude',
                    'models': ['opus', 'sonnet'],
                    'efforts': ['low', 'high'],
                    'permissions': ['auto', 'plan'],
                    'rules': true,
                    'talks': true,
                    'subchats': true,
                  }),
                  AgentKind.fromJson({
                    'id': 'shell',
                    'label': 'Shell',
                    'prompt': 'type',
                  }),
                ],
              ),
          ]
          ..roles = const [
            AgentRole(id: 'r', name: 'PR'),
            AgentRole(id: 'q', name: 'Quiet'),
          ]
          ..chats = [
            Chat(
              id: 'p',
              workerId: 'x',
              agent: 'claude',
              title: 'Build the release',
              model: 'sonnet',
              effort: 'high',
              permission: 'plan',
              roles: const ['r'],
              state: ChatState.finished,
              updatedAt: now,
              inChat: true,
            ),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..roles = const []
            ..workers = const []
            ..chats = const [];
        });
        await pump(tester, code, const NewChatScreen(parent: 'p'));
        // Tall enough to build the whole form.
        tester.view.physicalSize = const Size(960, 9000);
        await tester.pump();
        expect(find.text(s.newSubchat), findsOneWidget);
        expect(find.text('Build the release'), findsOneWidget);
        expect(find.text(s.subchatHint), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        // On its parent's computer and in its folder: neither is chosen.
        expect(find.text(s.chatWorker), findsNothing);
        expect(find.text(s.chatProject), findsNothing);
        // Not the shell, which would run the words it is told.
        expect(find.text('Shell'), findsNothing);
        // Its parent's choices, each its row's value.
        expect(find.text('Claude'), findsOneWidget);
        expect(find.text('high'), findsOneWidget);
        expect(find.text('low'), findsNothing);
        expect(find.text('plan'), findsOneWidget);
        expect(find.text('auto'), findsNothing);
        expect(find.text('PR'), findsOneWidget);
        expect(find.text('Quiet'), findsNothing);
      });

      testWidgets('lists subchats under their parent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Chat chat(String id, String title, {String? parent, int ago = 0}) =>
            Chat(
              id: id,
              workerId: 'w',
              agent: 'claude',
              title: title,
              parentId: parent,
              usage: id == 'a'
                  ? const ChatUsage(
                      context: 800,
                      window: 1000,
                      limits: [UsageLimit(name: 'five_hour', used: 0.62)],
                    )
                  : null,
              // Ended: nothing to size or read on a server.
              state: ChatState.ended,
              updatedAt: now.subtract(Duration(minutes: ago)),
            );
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              seenAt: now,
              dirs: const [],
              agents: const [
                AgentKind(
                  id: 'claude',
                  label: 'Claude',
                  models: ['opus', 'sonnet'],
                  settings: true,
                  subchats: true,
                ),
              ],
            ),
          ]
          ..chats = Chat.listOrder([
            chat('a', 'Alpha', ago: 5),
            chat('b', 'Bravo', ago: 1),
            chat('a1', 'Alpha one', parent: 'a', ago: 3),
            chat('a11', 'Alpha grandchild', parent: 'a1', ago: 2),
          ]);
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..workers = const []
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        double top(String text) => tester.getTopLeft(find.text(text)).dy;
        double left(String text) => tester.getTopLeft(find.text(text)).dx;
        expect(top('Alpha one'), greaterThan(top('Alpha')));
        expect(left('Alpha one'), greaterThan(left('Alpha')));
        expect(left('Alpha grandchild'), greaterThan(left('Alpha one')));
        // Tied to its chat by a line, not an arrow.
        expect(
          find.byIcon(Icons.subdirectory_arrow_right_rounded),
          findsNothing,
        );
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.painter.runtimeType.toString() == '_FamilyPainter',
          ),
          // The parent, its child and its grandchild share the connector.
          findsNWidgets(3),
        );

        // Folded under its parent's logo, and unfolded again by the count.
        await tester.tap(find.byIcon(Icons.expand_less_rounded).first);
        await tester.pump();
        expect(find.text('Alpha one'), findsNothing);
        expect(find.text('Alpha grandchild'), findsNothing);
        await tester.tap(find.text('+2'));
        await tester.pump();
        expect(find.text('Alpha one'), findsOneWidget);
        expect(find.text('Alpha grandchild'), findsOneWidget);

        // Opened, a subchat names the chat it is part of, and that chat
        // its subchats.
        await pump(tester, code, const ChatScreen(chat: 'a1'));
        expect(find.text('Alpha'), findsOneWidget);
        await pump(tester, code, const ChatScreen(chat: 'a'));
        expect(find.text('Alpha one'), findsOneWidget);
        // Another begun beside them, not from the menu.
        expect(find.text(s.newSubchat), findsOneWidget);
        // Its head three islands: back, its name, its settings and ⋮.
        final settings = find.byTooltip(s.chatSettings);
        final gear = find.descendant(
          of: settings,
          matching: find.byType(SettingsGlyph),
        );
        expect(gear, findsOneWidget);
        expect(tester.widget<SettingsGlyph>(gear).selected, isFalse);
        expect(tester.getSize(gear), const Size.square(24));
        expect(
          find.ancestor(of: settings, matching: find.byType(Island)),
          findsOneWidget,
        );
        expect(
          find.ancestor(of: find.text('Alpha'), matching: find.byType(Island)),
          findsOneWidget,
        );

        Finder revealFor(Finder child) =>
            find.ancestor(of: child, matching: find.byType(ClipRRect)).first;
        Rect openingOf(Finder reveal) =>
            (tester.renderObject(reveal).debugLayer! as ClipRRectLayer)
                .clipRRect!
                .outerRect;

        final usage = find.byType(ChatUsageStrip);
        final usageIsland = tester.getRect(usage);
        await tester.tap(usage);
        await tester.pump();
        final details = find.text(s.usageTitle);
        final usageReveal = revealFor(details);
        expect(openingOf(usageReveal), usageIsland);
        await tester.pump(const Duration(milliseconds: 60));
        expect(openingOf(usageReveal).topLeft, usageIsland.topLeft);
        expect(openingOf(usageReveal).height, greaterThan(usageIsland.height));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(details).dy, lessThan(usageIsland.bottom));
        expect(find.text('80%'), findsOneWidget);
        expect(find.text('62%'), findsOneWidget);
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
        expect(details, findsNothing);

        final addSubchat = find.text(s.newSubchat);
        final subchatPill = find.ancestor(
          of: addSubchat,
          matching: find.byType(Island),
        );
        await tester.ensureVisible(subchatPill);
        await tester.pumpAndSettle();
        final subchatIsland = tester.getRect(subchatPill);
        await tester.tap(addSubchat);
        await tester.pump();
        await tester.pump();
        final form = find.byType(NewChatScreen);
        final formReveal = revealFor(form);
        expect(openingOf(formReveal), subchatIsland);
        await tester.pump(const Duration(milliseconds: 60));
        expect(openingOf(formReveal).height, greaterThan(subchatIsland.height));
        await tester.pumpAndSettle();
        expect(tester.widget<ClipRRect>(formReveal).clipBehavior, Clip.none);
        Navigator.of(tester.element(form)).pop();
        await tester.pumpAndSettle();
        expect(form, findsNothing);

        // Settings expands from the pill without resizing the page layout.
        final phoneSize = tester.view.physicalSize;
        tester.view.physicalSize = Size(2880, phoneSize.height);
        await tester.pumpAndSettle();
        final settingsIsland = find.ancestor(
          of: settings,
          matching: find.byType(Island),
        );
        final controls = tester.getRect(settingsIsland);
        await tester.tap(settings);
        await tester.pump();
        await tester.pump();
        final profile = find.byType(ChatProfileScreen);
        final reveal = revealFor(profile);
        Rect opening() => openingOf(reveal);

        expect(opening(), controls);
        await tester.pump(const Duration(milliseconds: 60));
        expect(opening().width, greaterThan(controls.width));
        expect(opening().height, lessThan(tester.getSize(profile).height));
        await tester.pumpAndSettle();
        expect(tester.widget<ClipRRect>(reveal).clipBehavior, Clip.none);
        // The covered chat lays out at the new width when it comes back.
        tester.view.physicalSize = phoneSize;
        await tester.pumpAndSettle();
        Navigator.of(tester.element(profile)).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final resizedControls = tester.getRect(settingsIsland);
        expect(resizedControls.right, lessThan(controls.left));
        expect(
          opening(),
          Rect.lerp(
            resizedControls,
            Offset.zero & tester.getSize(reveal),
            Curves.easeOutCubic.transform(0.5),
          ),
        );
        await tester.pumpAndSettle();
        expect(profile, findsNothing);

        // The popup starts as the island and expands without scaling its rows.
        final more = find.byTooltip(s.chatMore);
        final island = tester.getRect(
          find.ancestor(of: more, matching: find.byType(Island)),
        );
        await tester.tap(more);
        await tester.pump();
        final menuMaterial = find
            .ancestor(
              of: find.text(s.chatMute),
              matching: find.byType(Material),
            )
            .last;
        Path menuOutline() => tester
            .widget<Material>(menuMaterial)
            .shape!
            .getOuterPath(tester.getRect(menuMaterial));

        final pill = menuOutline();
        expect(pill.getBounds(), island);
        expect(pill.contains(island.center), isTrue);
        expect(pill.contains(island.topLeft + const Offset(5, 5)), isFalse);
        final rowSize = tester.getSize(find.text(s.chatMute));
        await tester.pump(const Duration(milliseconds: 50));
        final growing = menuOutline().getBounds();
        expect(growing.topRight, island.topRight);
        expect(growing.width, greaterThan(island.width));
        expect(growing.height, greaterThan(island.height));
        expect(tester.getSize(find.text(s.chatMute)), rowSize);
        await tester.pumpAndSettle();
        final menu = tester.getRect(menuMaterial);
        final open = menuOutline();
        expect(open.getBounds(), menu);
        expect(open.contains(menu.topLeft + const Offset(5, 5)), isFalse);
        expect(open.contains(menu.topLeft + const Offset(12, 12)), isTrue);
        expect(menu.topRight, island.topRight);
        expect(menu.height, greaterThan(growing.height));
        // Ended: started again from the menu, as from under the chat.
        expect(find.text(s.chatAgain), findsNWidgets(2));
        expect(find.text(s.chatMute), findsOneWidget);
        expect(find.textContaining(s.chatTextSize), findsOneWidget);
        expect(find.text(s.chatDelete), findsOneWidget);
        final screen = tester.getSize(find.byType(ChatScreen));
        final mute = tester.getRect(
          find.ancestor(
            of: find.text(s.chatMute),
            matching: find.byType(PopupMenuItem<VoidCallback>),
          ),
        );
        expect(mute.top, lessThan(screen.height / 3));
        expect(mute.right, greaterThan(screen.width - 24));
        // The text size steps there without closing it.
        final size = find.textContaining(s.chatTextSize);
        final was = tester.widget<Text>(size).data;
        // By its icon: in Ukrainian Bigger and More are one word.
        await tester.tap(find.widgetWithIcon(IconButton, Icons.add_rounded));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(size).data, isNot(was));
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // What it runs with, under its name, opens the three most changed.
        await tester.tap(find.byIcon(Icons.expand_more_rounded));
        await tester.pumpAndSettle();
        expect(find.text(s.chatModel), findsOneWidget);
        expect(find.text(s.chatDefault), findsOneWidget);
        expect(find.text(s.chatAllSettings), findsOneWidget);
      });
    }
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
