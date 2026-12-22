import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'agents.dart';
import 'asks_back.dart';
import 'talk_base.dart';
import 'tool_words.dart';
import 'usage.dart';

/// Claude Code with `--input-format stream-json --output-format
/// stream-json`: a user message a line in, its own messages and their
/// pieces out, and every question of permission asked of us
/// (`--permission-prompt-tool stdio`) as a `can_use_tool` request.
class ClaudeTalk extends Talk {
  /// Claude as this computer has it: its plugins, to say which are on.
  final AgentSpec spec;

  /// Where the files sent to it are kept, read without asking.
  final String? given;

  /// Where what goes after its system prompt is written ([claudeChoices]).
  final String? promptFile;

  ClaudeTalk(
    this.spec,
    super.ask,
    super.sink, {
    required super.dir,
    this.given,
    this.promptFile,
  });

  /// The command for [ask], taking up [resume] if given; the same choices
  /// as its terminal's (`launchOf`), less the hooks: this talk is told how
  /// it stands in the messages themselves.
  static List<String> argv(
    AgentSpec spec,
    ChatAsk ask, {
    String? resume,
    bool fork = false,
    String? given,
    String? promptFile,
  }) => [
    'claude',
    '-p',
    '--input-format',
    'stream-json',
    '--output-format',
    'stream-json',
    '--verbose',
    '--include-partial-messages',
    '--permission-prompt-tool',
    'stdio',
    ...claudeChoices(
      spec,
      ask,
      resume: resume,
      fork: fork,
      given: given,
      promptFile: promptFile,
      reportsTurnStatus: true,
    ),
  ];

  @override
  Future<void> start({
    required String files,
    String? resume,
    bool fork = false,
  }) async {
    await startProgram(
      files,
      argv(
        spec,
        ask,
        resume: resume,
        fork: fork,
        given: given,
        promptFile: promptFile,
      ),
    );
    forked = fork && resume != null;
    writeMessage({
      'type': 'control_request',
      'request_id': 'init',
      'request': {'subtype': 'initialize'},
    });
  }

  var _asked = 0;

  @override
  Future<void> say(
    String text, {
    String? id,
    List<Given> files = const [],
    Map? sender,
    String? before,
    Map<String, Object?>? shownAs,
    bool confirm = false,
  }) {
    sink.item(
      id ?? 'u${DateTime.now().microsecondsSinceEpoch}',
      'user',
      shownAs ?? saidBody(text, files, sender: sender),
    );
    sink.stands('running');
    return writeMessage({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': withBefore(
          before,
          withSender(withFiles(text, files), sender),
        ),
      },
      'parent_tool_use_id': null,
      'session_id': '',
    }, confirm: confirm);
  }

  final _asks = <String, Map>{};

  @override
  void replayInput(Map line) {
    final response = line['response'];
    if (line['type'] == 'control_response' && response is Map) {
      _asks.remove('ask:${response['request_id']}');
    }
  }

  @override
  Future<void> answer(
    String id,
    String choice, {
    Map<String, String> answers = const {},
    bool confirm = false,
  }) {
    final request = _asks.remove(id);
    if (request == null) return Future.value();
    final body = request['body'] as Map<String, Object?>;
    sink.item(id, 'ask', {
      ...body,
      'answer': choice,
      if (answers.isNotEmpty) 'answers': answers,
    });
    final sent = writeMessage({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': request['id'],
        'response': claudeVerdict(
          request['request'] as Map,
          choice,
          answers: answers,
        ),
      },
    }, confirm: confirm);
    sink.stands(_asks.isEmpty ? 'running' : 'asking');
    return sent;
  }

  @override
  Future<void> interrupt({bool confirm = false}) => writeMessage({
    'type': 'control_request',
    'request_id': 'stop${_asked++}',
    'request': {'subtype': 'interrupt'},
  }, confirm: confirm);

  /// Claude takes its own commands as words in `-p` too: it compacts and
  /// ends a turn of its own with no answer.
  @override
  Future<void> compact({bool confirm = false}) {
    sink.stands('running', note: 'Compacting context');
    return writeMessage({
      'type': 'user',
      'message': {'role': 'user', 'content': '/compact'},
      'parent_tool_use_id': null,
      'session_id': '',
    }, confirm: confirm);
  }

  @override
  Future<void> close() {
    _waited();
    return stopProgram();
  }

  /// The message the pieces and blocks are of, and how many text blocks
  /// of it have begun and been said: a text block's id is the message's
  /// and its count, which the pieces and the whole block agree on whether
  /// the whole comes a block at a time or all at once (a transcript).
  String _message = '';
  int _begun = 0;
  int _said = 0;
  String? _streaming;
  String _last = '';
  final _tools = <String, Map<String, Object?>>{};

  /// AskUserQuestion's calls: their question, with its answers, is their
  /// record in the chat, so no tool line says them again.
  final _asking = <String>{};

  void _onMessage(String id) {
    if (id == _message) return;
    _message = id;
    _begun = 0;
    _said = 0;
  }

  /// One line of Claude's output — or of a session's transcript, which
  /// holds the same messages, read after the chat was in its terminal.
  @override
  void take(Map line) {
    switch (line['type']) {
      case 'system':
        if (line['subtype'] == 'init' && line['session_id'] is String) {
          sink.inSession(line['session_id'] as String);
          if (line['model'] case final String model) {
            _model = model;
            sink.usage(set: {'model': model});
          }
        } else if (line['subtype'] == 'status' &&
            line['status'] == 'requesting') {
          // Carrying on by itself, if it waited: the note of what for goes
          // with the state said again.
          _waited();
          sink.stands(_asks.isEmpty ? 'running' : 'asking');
        } else if (line['subtype'] == 'compact_boundary') {
          // Asked for or by itself, as the context filled: how full it is
          // now is the summary's, until the next answer says.
          final meta = line['compact_metadata'] as Map? ?? const {};
          sink.item('${line['uuid'] ?? 'c${_asked++}'}', 'note', {
            'text': 'Context compacted.',
          });
          if (meta['post_tokens'] case final num after) {
            sink.usage(set: {'context': after.round()});
          }
        } else if (line['subtype'] == 'background_tasks_changed') {
          _background = [
            for (final task in line['tasks'] as List? ?? const [])
              if (task is Map) '${task['description'] ?? 'a task'}',
          ];
          if (_waiting && _background.isEmpty) {
            // Told its work ended, it begins a turn of its own at once; one
            // that doesn't (the work stopped unheard) is done after all.
            _lapse?.cancel();
            _lapse = Timer(const Duration(seconds: 30), () {
              _waited();
              sink.stands('finished');
            });
          }
        }
      case 'stream_event':
        final event = line['event'] as Map? ?? const {};
        if (line['parent_tool_use_id'] == null) _filled(event);
        _piece(event);
      case 'assistant':
        final message = line['message'] as Map? ?? const {};
        if (line['parent_tool_use_id'] == null) {
          _filled(message);
          // Claude's own message standing in for the answer the account's
          // limit refused ("You've hit your limit · resets 11pm").
          if (line['error'] == 'rate_limit') _refused = true;
        }
        _onMessage('${message['id']}');
        for (final block in message['content'] as List? ?? const []) {
          _block(block as Map, main: line['parent_tool_use_id'] == null);
        }
      // The summary a compacted session goes on from is Claude's own, not
      // the user's words.
      case 'user'
          when line['isMeta'] != true && line['isCompactSummary'] != true:
        final content = (line['message'] as Map?)?['content'];
        if (content is String) {
          if (!_isCommand(content)) {
            sink.item('${line['uuid']}', 'user', {'text': content});
          }
          return;
        }
        for (final block in content as List? ?? const []) {
          final b = block as Map;
          if (b['type'] == 'tool_result') {
            _toolDone(b);
          } else if (b['type'] == 'text' && !_isCommand('${b['text']}')) {
            sink.item('${line['uuid']}', 'user', {'text': b['text']});
          }
        }
      case 'control_request':
        _request(line);
      case 'rate_limit_event':
        _limits(line['rate_limit_info'] as Map? ?? const {});
      case 'result':
        _spent(line);
        final failed = line['is_error'] == true;
        final said = line['result'] is String ? line['result'] as String : '';
        final reply = said.isNotEmpty ? said : _last;
        _last = '';
        clearReplyPrefixes();
        if (failed && line['subtype'] != 'success') {
          final errors = (line['errors'] as List?)?.join('\n');
          sink.item('r${line['uuid'] ?? _asked++}', 'note', {
            'text': errors?.isNotEmpty == true
                ? errors
                : said.isNotEmpty
                ? turnReply(said).text
                : 'The turn ended in an error.',
            'error': true,
          });
        }
        final refused = _refused;
        _refused = false;
        // Ended with a command or helper still running in the background
        // ("I'll be told when the tests end"): not finished, but waiting
        // on it, and Claude goes on by itself once it ends.
        final goesOn = !failed && !refused && _background.isNotEmpty;
        sink.turnEnded(
          reply,
          failed: failed,
          limited: refused,
          resets: refused ? _lifted() ?? liftsFrom(said, DateTime.now()) : null,
          goesOn: goesOn,
        );
        if (goesOn) {
          _waiting = true;
          sink.stands('running', note: 'Waiting for ${_background.join(', ')}');
        } else {
          _waited();
          // Older Claude replies may have a denial even if they don't
          // spell out the blocker. An explicit outcome takes precedence.
          final denied = (line['permission_denials'] as List?)?.isNotEmpty;
          final needsInput = turnReply(reply).needsInput;
          sink.stands(
            denied == true && !failed && needsInput == null
                ? 'your_turn'
                : 'finished',
          );
        }
    }
  }

  /// What it has under way in the background, as Claude last listed it
  /// (`background_tasks_changed`): commands, helpers, watches.
  List<String> _background = const [];

  /// Whether its turn ended on [_background], to be carried on from.
  bool _waiting = false;
  Timer? _lapse;

  void _waited() {
    _waiting = false;
    _lapse?.cancel();
    _lapse = null;
  }

  /// The turn under way was refused for the account's limit.
  bool _refused = false;

  /// The limits as last heard, for when a refused turn may go again.
  Map _limited = const {};

  /// When the limit that refused a turn is lifted: the one Claude names
  /// as refusing, else the latest of the windows used up; null if neither
  /// was said.
  DateTime? _lifted() {
    num? at;
    if (_limited['status'] == 'rejected' && _limited['resetsAt'] is num) {
      at = _limited['resetsAt'] as num;
    } else if (_limited['unifiedWindows'] case final Map windows) {
      for (final window in windows.values) {
        if (window is Map &&
            window['utilization'] is num &&
            (window['utilization'] as num) >= 1 &&
            window['resetsAt'] is num) {
          at = max(at ?? 0, window['resetsAt'] as num);
        }
      }
    }
    return at == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((at * 1000).round());
  }

  /// The model as Claude names it, its cost so far and each model's
  /// tokens so far, as the last result said: a result says the program's
  /// totals, and the chat is told what each adds.
  String? _model;
  double _cost = 0;
  final _counted = <String, Map>{};

  /// How full the context is, from a request's usage: what it took in,
  /// read from the cache or wrote to it, and what it gave out. Said by the
  /// message as it starts, as it ends and whole; a helper's (a line with a
  /// `parent_tool_use_id`) is its own context, not the chat's.
  void _filled(Map event) {
    final usage =
        event['usage'] ?? (event['message'] as Map?)?['usage'] as Object?;
    if (usage is! Map) return;
    var sum = 0;
    for (final key in const [
      'input_tokens',
      'cache_creation_input_tokens',
      'cache_read_input_tokens',
      'output_tokens',
    ]) {
      if (usage[key] case final num n) sum += n.round();
    }
    if (sum > 0) sink.usage(set: {'context': sum});
  }

  /// The account's limits: each window's share used and when it starts
  /// again, as one comes after every request.
  void _limits(Map info) {
    _limited = info;
    final windows = info['unifiedWindows'];
    final limits = <Map<String, Object?>>[];
    if (windows is Map) {
      for (final MapEntry(:key, :value) in windows.entries) {
        if (value is Map && value['utilization'] is num) {
          limits.add(
            limitRow(
              '$key',
              value['utilization'] as num,
              resets: value['resetsAt'] as num?,
            ),
          );
        }
      }
    } else if (info['utilization'] is num && info['rateLimitType'] is String) {
      limits.add(
        limitRow(
          info['rateLimitType'] as String,
          info['utilization'] as num,
          resets: info['resetsAt'] as num?,
        ),
      );
    }
    sink.usage(
      set: {
        if (limits.isNotEmpty) 'limits': limits,
        if (limits.isNotEmpty)
          'limitsAt': DateTime.now().millisecondsSinceEpoch,
        'limited': info['status'],
      },
    );
  }

  /// A turn's figures: its time, and what its result's totals add to the
  /// last one's — helpers' models among them, as the cost counts them.
  void _spent(Map line) {
    final add = <String, num>{'turns': 1};
    if (line['duration_ms'] case final num ms) add['working'] = ms;
    if (line['total_cost_usd'] case final num total) {
      add['cost'] = max(0, total - _cost);
      _cost = total.toDouble();
    }
    num? window;
    final models = line['modelUsage'];
    if (models is Map) {
      for (final MapEntry(key: name, value: now) in models.entries) {
        if (now is! Map) continue;
        final had = _counted['$name'] ?? const {};
        for (final (theirs, ours) in const [
          ('inputTokens', 'input'),
          ('outputTokens', 'output'),
          ('cacheReadInputTokens', 'cacheRead'),
          ('cacheCreationInputTokens', 'cacheWrite'),
        ]) {
          if (now[theirs] case final num n) {
            final before = had[theirs] is num ? had[theirs] as num : 0;
            add[ours] = (add[ours] ?? 0) + max(0, n - before);
          }
        }
        _counted['$name'] = now;
        final model = _model;
        final ours =
            model != null &&
            ('$name'.startsWith(model) || model.startsWith('$name'));
        if (now['contextWindow'] case final num w when ours || window == null) {
          window = w;
        }
      }
    }
    sink.usage(set: {'window': window}, add: add);
  }

  /// Claude's own commands and its notes to itself, as a transcript keeps
  /// them: not things the user said.
  static bool _isCommand(String text) {
    final t = text.trimLeft();
    return t.startsWith('<command-') ||
        t.startsWith('<local-command') ||
        t.startsWith('<system-reminder') ||
        t.startsWith('Caveat:');
  }

  void _piece(Map event) {
    switch (event['type']) {
      case 'message_start':
        _onMessage('${(event['message'] as Map?)?['id']}');
      case 'content_block_start':
        final block = event['content_block'] as Map? ?? const {};
        _streaming = block['type'] == 'text' ? '$_message:${_begun++}' : null;
      case 'content_block_delta':
        final delta = event['delta'] as Map? ?? const {};
        final streaming = _streaming;
        if (streaming != null && delta['type'] == 'text_delta') {
          replyDelta(streaming, '${delta['text']}');
        }
    }
  }

  void _block(Map block, {required bool main}) {
    switch (block['type']) {
      case 'text':
        final text = '${block['text']}';
        if (main) _last = text;
        replyItem('$_message:${_said++}', text);
      case 'thinking':
        final text = '${block['thinking'] ?? ''}'.trim();
        if (text.isNotEmpty) {
          sink.item('$_message:k$_said', 'thinking', {'text': text});
        }
      case 'tool_use':
        final id = '${block['id']}';
        final name = '${block['name']}';
        final input = block['input'] as Map? ?? const {};
        if (questionsOf(name, input) != null) {
          _asking.add(id);
          return;
        }
        final body = _tools[id] = {
          'name': name,
          'line': toolLine(name, input),
          'detail': toolDetail(name, input),
          'done': false,
        };
        sink.item(id, 'tool', body);
    }
  }

  void _toolDone(Map block) {
    final id = '${block['tool_use_id']}';
    if (_asking.remove(id)) return;
    final body = {
      ...?_tools.remove(id),
      'output': clip(toolText(block['content'])),
      'failed': block['is_error'] == true,
      'done': true,
    };
    body['name'] ??= 'Tool';
    sink.item(id, 'tool', body);
  }

  void _request(Map line) {
    final request = line['request'] as Map? ?? const {};
    final rid = '${line['request_id']}';
    if (request['subtype'] != 'can_use_tool') {
      // Nothing else is set up to be asked of us (no hooks, no tools of
      // the app's own): said no to, so Claude does not wait on it.
      writeMessage({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': rid,
          'error': 'Not handled here.',
        },
      });
      return;
    }
    final name = '${request['tool_name']}';
    final input = request['input'] as Map? ?? const {};
    final suggestions = request['permission_suggestions'];
    final questions = questionsOf(name, input);
    final body = <String, Object?>{
      'tool': name,
      if (questions != null) ...{
        'line': questions.map((q) => q['question']).join(' · '),
        'questions': questions,
        'choices': const ['answer', 'deny'],
      } else ...{
        'line': toolLine(name, input),
        'detail': toolDetail(name, input),
        'choices': [
          'allow',
          if (suggestions is List && suggestions.isNotEmpty) 'always',
          'deny',
        ],
      },
    };
    final id = 'ask:$rid';
    _asks[id] = {'id': rid, 'request': request, 'body': body};
    sink.item(id, 'ask', body);
    sink.stands('asking', note: '$name: ${body['line']}');
  }
}

/// The questions Claude asks the user through AskUserQuestion, each
/// `question`, `header`, `options` (`label`, `description`) and
/// `multiSelect`; null for any other tool. It comes as a question of
/// permission like the rest, but what it waits for is the answers, not a
/// yes: allowed as it came, Claude is told nothing was chosen.
List<Map<String, Object?>>? questionsOf(String tool, Map input) {
  final asked = input['questions'];
  if (tool != 'AskUserQuestion' || asked is! List) return null;
  final questions = [
    for (final q in asked.whereType<Map>())
      if ('${q['question'] ?? ''}'.trim().isNotEmpty)
        {
          'question': '${q['question']}'.trim(),
          'header': '${q['header'] ?? ''}'.trim(),
          'multiSelect': q['multiSelect'] == true,
          'options': [
            for (final o in (q['options'] as List? ?? const []))
              if (o is Map && '${o['label'] ?? ''}'.trim().isNotEmpty)
                {
                  'label': '${o['label']}'.trim(),
                  'description': '${o['description'] ?? ''}'.trim(),
                },
          ],
        },
  ];
  return questions.isEmpty ? null : questions;
}

/// What Claude is told of its question of permission [request] given
/// [choice]: to AskUserQuestion, the [answers] by each question's words,
/// several choices of one joined with ", " (as Claude's own terminal does).
Map<String, Object?> claudeVerdict(
  Map request,
  String choice, {
  Map<String, String> answers = const {},
}) {
  final input = request['input'] as Map? ?? const {};
  if (questionsOf('${request['tool_name']}', input) != null) {
    if (choice == 'answer' && answers.isNotEmpty) {
      return {
        'behavior': 'allow',
        'updatedInput': {...input, 'answers': answers},
      };
    }
    return {
      'behavior': 'deny',
      'message': choice == 'deny'
          ? 'The user chose not to answer.'
          // An app from before questions were drawn has only Allow.
          : 'The user could not answer these questions here; ask them in '
                'plain words instead.',
    };
  }
  if (choice == 'deny') {
    return {'behavior': 'deny', 'message': 'The user said no.'};
  }
  return {
    'behavior': 'allow',
    'updatedInput': input,
    if (choice == 'always' && request['permission_suggestions'] is List)
      'updatedPermissions': request['permission_suggestions'],
  };
}

/// Where Claude keeps a session's transcript: under its projects, the
/// folder's path with everything but letters and digits made a dash.
String claudeTranscript(String home, String dir, String session) =>
    '$home/.claude/projects/'
    '${dir.replaceAll(RegExp(r'[^A-Za-z0-9]'), '-')}/$session.jsonl';

/// [session] if [spec] can take it up, else null to start afresh. Claude
/// names a session as soon as it starts but writes it down only with its
/// first turn; asked to resume one never spoken in, it says "No
/// conversation found" and exits, and would at every message after.
String? resumable(AgentSpec spec, String home, String dir, String? session) {
  if (session == null || !spec.isClaude) return session;
  return File(claudeTranscript(home, dir, session)).existsSync()
      ? session
      : null;
}
