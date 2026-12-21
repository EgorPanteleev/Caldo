import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'agents.dart';
import 'asks_back.dart';
import 'codex_rpc.dart';
import 'project_files.dart';
import 'kept.dart';
import 'usage.dart';

/// Where a [Talk] puts what its agent says, in one shape for every agent:
/// the app draws a chat from these and nothing else.
///
/// An item is said again whole whenever it changes (a tool's output come,
/// a question answered); [delta] carries an answer's words as they are
/// written, before the item that ends them.
abstract class TalkSink {
  /// [kind] is `user`, `text`, `thinking`, `tool`, `ask` or `note`.
  void item(String id, String kind, Map<String, Object?> body);
  void delta(String id, String text);

  /// `running`, `asking` or `idle`, with a line to say why.
  void stands(String state, {String? note});
  void inSession(String id);

  /// An input request finished, independently of any turn completion.
  void inputSettled(Talk source);

  /// What the chat has spent and where it stands (`ChatUsage.merged`):
  /// [set] as it is now, [add] what a turn or a request added.
  void usage({
    Map<String, Object?> set = const {},
    Map<String, num> add = const {},
  });

  /// A turn done: its raw final reply, including the status line if any. [limited]
  /// if the account's limit refused it, [resets] when the limit is lifted
  /// if that was said. [goesOn] if it ended with work of its own still
  /// under way in the background, which the agent carries on from by
  /// itself once that ends: these are not yet its answer.
  void turnEnded(
    String answer, {
    bool failed = false,
    bool limited = false,
    DateTime? resets,
    bool goesOn = false,
  });

  /// Its program ended, with [code] and [why]; [cut] if it went without
  /// leaving its status, and how.
  void exited(int code, String why, {Cut? cut});
}

/// A chat with an agent spoken to in messages, not keys: Claude's
/// `stream-json`, Codex's app server. Sooner and lighter than its terminal
/// — a few hundred bytes a step, not a screen redrawn five times a second —
/// and drawn by the app as a chat that scrolls like one.
abstract class Talk {
  final ChatAsk ask;
  final TalkSink _sink;

  /// The folder it works in.
  final String dir;

  Talk(this.ask, TalkSink sink, {required this.dir}) : _sink = sink;

  /// Where what it says goes: the worker — or nowhere, while what a worker
  /// before this one handed on is read again ([takeUp]).
  TalkSink get sink => _replay ?? _sink;
  _Replay? _replay;

  // Null means the prefix was already resolved and subsequent pieces go
  // straight through. The whole item replaces these pieces on completion.
  final _replyPrefixes = <String, String?>{};

  void _replyDelta(String id, String piece) {
    if (_replyPrefixes.containsKey(id) && _replyPrefixes[id] == null) {
      sink.delta(id, piece);
      return;
    }
    final prefix = (_replyPrefixes[id] ?? '') + piece;
    if (couldBeTurnStatus(prefix)) {
      _replyPrefixes[id] = prefix;
      return;
    }
    _replyPrefixes[id] = null;
    final text = turnReply(prefix).text;
    if (text.isNotEmpty) sink.delta(id, text);
  }

  void _replyItem(String id, String reply) {
    _replyPrefixes.remove(id);
    sink.item(id, 'text', {'text': turnReply(reply).text});
  }

  /// Starts its program, its files at [files]; with [resume], carrying on
  /// that session — or, with [fork], another chat's, from which a new one
  /// of its own is begun (a subchat's first start).
  Future<void> start({
    required String files,
    String? resume,
    bool fork = false,
  });

  /// Whether [start] began it from another chat's session, as asked: a
  /// subchat not forked is told its parent's words instead.
  bool forked = false;

  /// Input still queued or waiting on a reply independently of a turn.
  bool get hasPendingInput => false;

  /// One line of what its program says.
  void take(Map line);

  /// One line written to its program, read again in [takeUp]: what it
  /// shows that its output does not, such as a question answered.
  void _wrote(Map line) {}

  /// Its program as a worker before this one left it, running or ended
  /// meanwhile: what that worker handed on is read again unheard, with
  /// what it wrote, to know what is open (a question waiting, a tool under
  /// way), and the rest goes on as it comes. How the chat stands is the
  /// row's, which that worker kept: its output alone does not say a turn
  /// began, as a turn begins with what was written.
  void takeUp(Kept kept, {String? session}) {
    _replay = const _Replay();
    kept.before().forEach(_line);
    for (final line in kept.written()) {
      try {
        _wrote(jsonDecode(line) as Map);
      } on FormatException {
        // Cut short as it was written.
      }
    }
    _replay = null;
    _takenUp(session);
    _follow(kept);
  }

  /// What a program taken up needs beyond its output: [session], its own.
  void _takenUp(String? session) {}

  /// [text] said by the user, with [files] sent along; [id], the app's own
  /// for it, so the words it showed at once are these. [sender] if another
  /// chat's agent sent it, not the user (`withSender`). [before] is told
  /// the agent ahead of [text] but not shown in the chat: what a subchat
  /// is to know of its parent's. [shownAs] is its item's body in place
  /// of the words told: an edit's, shown as a note of it.
  Future<void> say(
    String text, {
    String? id,
    List<Given> files = const [],
    Map? sender,
    String? before,
    Map<String, Object?>? shownAs,
    bool confirm = false,
  });

  /// [choice] is `allow`, `always` or `deny`; or `answer` to questions
  /// asked of the user, [answers] by each question's words.
  Future<void> answer(
    String ask,
    String choice, {
    Map<String, String> answers = const {},
    bool confirm = false,
  });
  Future<void> interrupt({bool confirm = false});

  /// What was said summed up by its program, as Claude's `/compact` does:
  /// the session goes on from the summary. Asked between turns, it ends
  /// as a turn of its own.
  Future<void> compact({bool confirm = false});

  Future<void> close();

  /// The chat's settings changed in the app to [now] while its program
  /// runs on with what it began with, until its turn is done.
  void retuned(ChatAsk now) {}

  /// The talk for [spec], or null for one only run in a terminal; [given]
  /// is where the files sent to it are kept, [promptFile] where Claude's
  /// appended prompt is written.
  static Talk? of(
    AgentSpec spec,
    ChatAsk ask,
    TalkSink sink,
    String dir, {
    String? given,
    String? promptFile,
  }) => switch (spec.id) {
    'claude' => ClaudeTalk(
      spec,
      ask,
      sink,
      dir: dir,
      given: given,
      promptFile: promptFile,
    ),
    'codex' => CodexTalk(ask, sink, dir: dir),
    _ => null,
  };

  /// Its program, run apart from the worker so it outlives it.
  Kept? _kept;

  /// How far into its program's output has been handed on: kept by the
  /// worker, for one started again to read on from.
  int? get offset => _kept?.offset;

  /// The words its program is started after: the account it runs under
  /// (`AgentLogins.envOf`).
  List<String> env = const [];

  // The chat's id is in its program's environment, and so in that of
  // every MCP server it starts: Caldo's tells another chat who a message
  // is from (`ChatTools`).
  Future<void> _run(String files, List<String> argv) async => _follow(
    await Kept.start(
      files,
      boxedFor(ask, [...env, ...argv]),
      cwd: dir,
      environment: {chatEnv: ask.id, ...quietEnv},
    ),
  );

  void _follow(Kept kept) {
    _kept = kept;
    kept.listen(_line, (code, why, cut) {
      if (_kept == kept) {
        _kept = null;
        _disconnected();
      }
      Kept.clear(kept.base);
      _sink.exited(code, why.trim(), cut: cut);
    });
  }

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      take(jsonDecode(line) as Map);
    } on FormatException {
      // Not ours: a line some tool printed past the protocol.
    }
  }

  Future<void> _write(Map<String, Object?> message, {bool confirm = false}) =>
      _writeLine(jsonEncode(message), confirm: confirm);

  Future<void> _writeLine(String line, {bool confirm = false}) {
    // Read again, it was answered when it was said.
    if (_replay != null) return Future.value();
    final kept = _kept;
    if (kept == null) {
      return confirm
          ? Future.error(StateError('The program is disconnected.'))
          : Future.value();
    }
    final written = kept.write(line);
    return confirm ? written : written.then((_) {}, onError: (Object _) {});
  }

  void _disconnected() {}

  Future<void> _stop() async {
    final kept = _kept;
    _kept = null;
    _disconnected();
    await kept?.stop();
  }
}

/// Where a talk's words go while what was handed on before is read again:
/// nowhere.
class _Replay implements TalkSink {
  const _Replay();

  @override
  void stands(String state, {String? note}) {}
  @override
  void item(String id, String kind, Map<String, Object?> body) {}
  @override
  void delta(String id, String text) {}
  @override
  void inSession(String id) {}
  @override
  void inputSettled(Talk source) {}
  @override
  void usage({
    Map<String, Object?> set = const {},
    Map<String, num> add = const {},
  }) {}
  @override
  void turnEnded(
    String answer, {
    bool failed = false,
    bool limited = false,
    DateTime? resets,
    bool goesOn = false,
  }) {}
  @override
  void exited(int code, String why, {Cut? cut}) {}
}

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
    await _run(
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
    _write({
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
    return _write({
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
  void _wrote(Map line) {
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
    final sent = _write({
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
  Future<void> interrupt({bool confirm = false}) => _write({
    'type': 'control_request',
    'request_id': 'stop${_asked++}',
    'request': {'subtype': 'interrupt'},
  }, confirm: confirm);

  /// Claude takes its own commands as words in `-p` too: it compacts and
  /// ends a turn of its own with no answer.
  @override
  Future<void> compact({bool confirm = false}) {
    sink.stands('running', note: 'Compacting context');
    return _write({
      'type': 'user',
      'message': {'role': 'user', 'content': '/compact'},
      'parent_tool_use_id': null,
      'session_id': '',
    }, confirm: confirm);
  }

  @override
  Future<void> close() {
    _waited();
    return _stop();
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
        _replyPrefixes.clear();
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
          _replyDelta(streaming, '${delta['text']}');
        }
    }
  }

  void _block(Map block, {required bool main}) {
    switch (block['type']) {
      case 'text':
        final text = '${block['text']}';
        if (main) _last = text;
        _replyItem('$_message:${_said++}', text);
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
      'output': clip(_textOf(block['content'])),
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
      _write({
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

/// The words a tool's result is, out of Claude's blocks.
String _textOf(Object? content) {
  if (content is String) return content;
  if (content is List) {
    return [
      for (final part in content)
        if (part is Map && part['type'] == 'text') '${part['text']}',
    ].join('\n');
  }
  return content == null ? '' : '$content';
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

/// A tool's output is cut to this: the chat shows what it did, the agent
/// has the rest.
const clipAt = 4000;

String clip(String text, [int at = clipAt]) =>
    text.length <= at ? text : '${text.substring(0, at)}\n…';

/// One line for what a tool is asked to do: the command, the file, the
/// pattern.
String toolLine(String name, Map input) {
  String? of(String key) =>
      input[key] is String && (input[key] as String).trim().isNotEmpty
      ? (input[key] as String).trim().split('\n').first
      : null;
  final line = switch (name) {
    'Bash' => of('command'),
    'Read' ||
    'Write' ||
    'Edit' ||
    'NotebookEdit' => of('file_path') ?? of('notebook_path'),
    'Glob' || 'Grep' => of('pattern'),
    'WebFetch' => of('url'),
    'WebSearch' => of('query'),
    'Task' || 'Agent' => of('description'),
    'Skill' => of('skill'),
    // To another chat: what it was told, not the chat's id.
    'mcp__caldo__message_chat' => of('message'),
    'mcp__caldo__start_subchat' => of('title') ?? of('message'),
    _ => null,
  };
  return line ??
      input.values
          .whereType<String>()
          .map((s) => s.split('\n').first)
          .firstOrNull ??
      '';
}

/// What there is to see under that line, opened: the whole command, the
/// change, the questions.
String toolDetail(String name, Map input) {
  switch (name) {
    case 'Bash':
      final command = '${input['command'] ?? ''}';
      return command.contains('\n') ? command : '';
    case 'Edit':
      return clip(
        '- ${'${input['old_string'] ?? ''}'.replaceAll('\n', '\n- ')}\n'
        '+ ${'${input['new_string'] ?? ''}'.replaceAll('\n', '\n+ ')}',
        1500,
      );
    case 'Write':
      return clip('${input['content'] ?? ''}', 1500);
    case 'Read' || 'Glob' || 'Grep' || 'WebFetch' || 'WebSearch':
      return '';
  }
  final rest = {
    for (final MapEntry(:key, :value) in input.entries)
      if (value is! String || value.contains('\n') || value.length > 60)
        key: value,
  };
  return rest.isEmpty
      ? ''
      : clip(const JsonEncoder.withIndent('  ').convert(rest), 1500);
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

/// What Codex is told of its question [method] with [params], answered
/// [choice] (`allow`, `always` or `deny`). A command's question lists the
/// decisions it takes (`availableDecisions`), and lately one for the
/// session is seldom among them: told one not offered, Codex ran the
/// command once and asked again at the next. "Always" is then the rule
/// it proposes (`acceptWithExecpolicyAmendment`, commands that start
/// alike), and "deny" a cancel where a decline is not offered.
Map<String, Object?> codexVerdict(String method, Map params, String choice) {
  if (method == 'execCommandApproval' || method == 'applyPatchApproval') {
    return {
      'decision': switch (choice) {
        'allow' => 'approved',
        'always' => 'approved_for_session',
        _ => 'denied',
      },
    };
  }
  if (method == 'item/permissions/requestApproval') {
    final wanted = params['permissions'] as Map? ?? const {};
    return {
      'permissions': choice == 'deny'
          ? const <String, Object?>{}
          : {
              for (final key in const ['network', 'fileSystem'])
                if (wanted[key] != null) key: wanted[key],
            },
      'scope': choice == 'always' ? 'session' : 'turn',
    };
  }
  final offered = params['availableDecisions'] as List?;
  bool offers(String decision) => offered == null || offered.contains(decision);
  final rule = offered?.whereType<Map>().where(
    (d) => d.containsKey('acceptWithExecpolicyAmendment'),
  );
  return {
    'decision': switch (choice) {
      'allow' => 'accept',
      'always' when offers('acceptForSession') => 'acceptForSession',
      'always' => rule?.firstOrNull ?? 'accept',
      _ when offers('decline') => 'decline',
      _ => 'cancel',
    },
  };
}

/// What Codex asks for beyond its sandbox ([permissions], a
/// `RequestPermissionProfile`), a line each.
String codexWanted(Object? permissions) {
  final wanted = permissions is Map ? permissions : const {};
  final network = wanted['network'];
  final files = wanted['fileSystem'];
  return [
    if (network is Map && network['enabled'] == true) 'Network',
    if (files is Map) ...[
      for (final path in files['write'] as List? ?? const []) 'Write $path',
      for (final path in files['read'] as List? ?? const []) 'Read $path',
      for (final entry in files['entries'] as List? ?? const [])
        if (entry case {'access': final access, 'path': final Map path})
          '$access ${path['path'] ?? path['pattern'] ?? path['value']}',
    ],
  ].join('\n');
}

/// Codex's app server: JSON-RPC a line each way. A thread is the chat
/// (its id kept as the session), a turn each message; Codex asks before a
/// command or a change as a request of its own, answered `accept`,
/// `acceptForSession` or `decline`.
class CodexTalk extends Talk {
  CodexTalk(super.ask, super.sink, {required super.dir});

  String? _thread;
  String? _turn;
  Future<void> _sending = Future.value();
  int _pendingInput = 0;

  @override
  bool get hasPendingInput => _pendingInput != 0;

  var _completedTurns = 0;
  late final _rpc = CodexRpc(_writeLine, firstId: 0, onMessage: _event);
  static const _callTimeout = Duration(seconds: 30);
  final _asks = <String, ({Object id, String method, Map params, Map body})>{};

  /// The chat's permission, changed in the app perhaps since Codex began:
  /// its turn under way keeps asking as it began ([retuned]).
  late String? _permission = ask.permission;
  String _last = '';

  /// The times after which what a resumed thread holds is shown: what was
  /// said in its terminal meanwhile.
  int? since;

  @override
  void _wrote(Map line) {
    if (line['method'] == null && line['result'] != null) {
      _asks.removeWhere((_, asked) => asked.id == line['id']);
    }
  }

  @override
  void _takenUp(String? session) {
    _thread ??= session;
    // Questions its worker before left open, the permission changed since.
    _settle();
    // Past every id the worker before used, for its calls and its notes:
    // a note under one it used would be written over that one.
    _rpc.advanceTo(DateTime.now().microsecondsSinceEpoch);
  }

  @override
  Future<void> start({
    required String files,
    String? resume,
    bool fork = false,
  }) async {
    await _run(files, [
      'codex',
      ...codexInCaldo(ask.projectFile),
      'app-server',
    ]);
    try {
      await _rpc.initialize(
        extra: {'capabilities': null},
        timeout: _callTimeout,
      );
    } on CodexRpcError catch (error) {
      throw StateError(error.message);
    }
    final (approval, sandbox) = codexPolicy(ask.permission);
    final settings = {
      'cwd': dir,
      'approvalPolicy': approval,
      'sandbox': sandbox,
      'model': ?ask.model,
      'developerInstructions': [
        ?ask.rules,
        turnStatusInstructions,
      ].join('\n\n'),
    };
    Map? result;
    if (resume != null) {
      try {
        // A subchat's first start: its parent's thread, carried on as a
        // new thread of its own.
        result = await _call(fork ? 'thread/fork' : 'thread/resume', {
          'threadId': resume,
          ...settings,
        });
        forked = fork;
      } on StateError {
        // A thread never spoken in may not have been kept: begun afresh.
      }
    }
    result ??= await _call('thread/start', settings);
    final model = result['model'] ?? ask.model;
    if (model is String) sink.usage(set: {'model': model});
    final thread = result['thread'] as Map? ?? const {};
    _thread = thread['id'] as String?;
    if (_thread != null) sink.inSession(_thread!);
    final since = this.since;
    if (since != null) {
      for (final turn in thread['turns'] as List? ?? const []) {
        final t = turn as Map;
        if (((t['startedAt'] as num?) ?? 0) * 1000 <= since) continue;
        for (final item in t['items'] as List? ?? const []) {
          _done(item as Map, history: true);
        }
      }
    }
  }

  Future<Map> _call(String method, Map<String, Object?> params) async {
    try {
      final result = await _rpc.request(
        method,
        params: params,
        timeout: _callTimeout,
      );
      return result as Map? ?? const {};
    } on CodexRpcError catch (error) {
      throw StateError(error.message);
    }
  }

  @override
  void _disconnected() => _rpc.close();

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
    final input = withBefore(
      before,
      withSender(withFiles(text, files), sender),
    );
    _pendingInput++;
    final sent = _sending
        .then((_) => _send(input, confirm: confirm))
        .whenComplete(() {
          _pendingInput--;
          sink.inputSettled(this);
        });
    _sending = sent.then((_) {}, onError: (Object _) {});
    return sent;
  }

  Future<void> _send(String text, {required bool confirm}) async {
    final thread = _thread;
    final turn = _turn;
    try {
      if (thread == null || _kept == null) {
        throw StateError('Codex is disconnected.');
      }
      if (turn == null) sink.stands('running');
      final completed = _completedTurns;
      final result = await _call(turn == null ? 'turn/start' : 'turn/steer', {
        'threadId': thread,
        'input': [
          {'type': 'text', 'text': text, 'text_elements': <Object>[]},
        ],
        if (turn == null) 'effort': ?ask.effort else 'expectedTurnId': turn,
      });
      if (turn == null && completed == _completedTurns) {
        _turn ??= (result['turn'] as Map?)?['id'] as String?;
      }
    } on CodexRpcClosed {
      // The process exit handler owns chat state and decides whether to resume.
      if (confirm) rethrow;
    } catch (e) {
      sink.item('e${_rpc.takeId()}', 'note', {'text': '$e', 'error': true});
      if (turn == null && _turn == null) {
        sink.turnEnded('', failed: true);
        sink.stands('idle');
      }
      if (confirm) rethrow;
    }
  }

  @override
  Future<void> answer(
    String id,
    String choice, {
    Map<String, String> answers = const {},
    bool confirm = false,
  }) {
    final asked = _asks.remove(id);
    if (asked == null) return Future.value();
    sink.item(id, 'ask', {...asked.body, 'answer': choice});
    final sent = _write({
      'id': asked.id,
      'result': codexVerdict(asked.method, asked.params, choice),
    }, confirm: confirm);
    sink.stands(_asks.isEmpty ? 'running' : 'asking');
    return sent;
  }

  @override
  void retuned(ChatAsk now) {
    _permission = now.permission;
    _settle();
  }

  /// What the chat's permission answers by itself: full access allows
  /// all, never refuses all, as Codex would have under them. Otherwise
  /// null: the user is asked.
  String? get _standing => switch (_permission) {
    'full-access' => 'allow',
    'never' => 'deny',
    _ => null,
  };

  /// Every open question answered as the permission now says, so one
  /// changed in the app takes hold in the turn under way, not after it.
  void _settle() {
    final standing = _standing;
    if (standing == null || _replay != null) return;
    for (final id in _asks.keys.toList()) {
      answer(id, standing);
    }
  }

  @override
  Future<void> interrupt({bool confirm = false}) async {
    final thread = _thread, turn = _turn;
    if (thread == null || turn == null) return;
    try {
      await _call('turn/interrupt', {'threadId': thread, 'turnId': turn});
    } catch (_) {
      if (confirm) rethrow;
    }
  }

  /// Codex compacts as a turn of its own (`thread/compacted` says so).
  @override
  Future<void> compact({bool confirm = false}) {
    final sent = _sending.then((_) async {
      final thread = _thread;
      try {
        if (thread == null || _kept == null) {
          throw StateError('Codex is disconnected.');
        }
        sink.stands('running', note: 'Compacting context');
        await _call('thread/compact/start', {'threadId': thread});
      } on CodexRpcClosed {
        if (confirm) rethrow;
      } catch (e) {
        sink.item('e${_rpc.takeId()}', 'note', {'text': '$e', 'error': true});
        sink.turnEnded('', failed: true);
        sink.stands('finished');
        if (confirm) rethrow;
      }
    });
    _sending = sent.then((_) {}, onError: (Object _) {});
    return sent;
  }

  @override
  Future<void> close() => _stop();

  /// The changes a file item will make, kept from its start for the
  /// question asked about it.
  final _changes = <String, String>{};

  @override
  void _line(String line) => _rpc.takeLine(line);

  @override
  void take(Map line) => _rpc.take(line);

  void _event(String method, Object? id, Map params) {
    if (id != null) {
      _request(id, method, params);
      return;
    }
    switch (method) {
      case 'turn/started':
        _turn = (params['turn'] as Map?)?['id'] as String?;
        _last = '';
        _began = DateTime.now();
        sink.stands('running');
      case 'item/started':
        _started(params['item'] as Map? ?? const {});
      case 'item/agentMessage/delta':
        _replyDelta('${params['itemId']}', '${params['delta'] ?? ''}');
      case 'item/completed':
        _done(params['item'] as Map? ?? const {});
      case 'turn/completed':
        _replyPrefixes.clear();
        final turn = params['turn'] as Map? ?? const {};
        final failed = turn['status'] != 'completed';
        if (turn['error'] case final Map error when failed) {
          sink.item('${turn['id']}:error', 'note', {
            'text': '${error['message']}',
            'error': true,
          });
        }
        _turn = null;
        _completedTurns++;
        final began = _began;
        _began = null;
        sink.usage(
          add: {
            'turns': 1,
            if (began != null)
              'working': DateTime.now().difference(began).inMilliseconds,
          },
        );
        final limited =
            failed &&
            (turn['error'] as Map?)?['codexErrorInfo'] == 'usageLimitExceeded';
        sink.turnEnded(
          _last,
          failed: failed,
          limited: limited,
          resets: limited
              ? _lifted() ??
                    liftsFrom(
                      '${(turn['error'] as Map?)?['message'] ?? ''}',
                      DateTime.now(),
                    )
              : null,
        );
        sink.stands('finished');
      case 'error' when params['willRetry'] != true:
        sink.item('e${_rpc.takeId()}', 'note', {
          'text': '${(params['error'] as Map?)?['message'] ?? 'Error'}',
          'error': true,
        });
      case 'thread/compacted':
        sink.item('c${_rpc.takeId()}', 'note', {'text': 'Context compacted.'});
      case 'thread/tokenUsage/updated':
        _tokens(params['tokenUsage'] as Map? ?? const {});
      case 'account/rateLimits/updated':
        _limits(params['rateLimits'] as Map? ?? const {});
    }
  }

  /// When the turn under way began, for how long it worked.
  DateTime? _began;

  /// The thread's tokens as last said, to tell what each saying adds.
  Map? _total;

  /// The thread's tokens: its total, the last request's, and how many its
  /// model holds. Said again with nothing new (as limits change), so what
  /// is added is how far the total went on; the first said by a program,
  /// whose total may hold a resumed thread's past, adds only its last.
  /// Codex counts the cached part in what was taken in.
  void _tokens(Map usage) {
    final total = usage['total'], last = usage['last'];
    if (total is! Map) return;
    num of(Map? m, String key) => m?[key] is num ? m![key] as num : 0;
    final had = _total;
    final from = had == null && last is Map ? last : total;
    num added(String key) =>
        had == null ? of(from, key) : max(0, of(total, key) - of(had, key));
    _total = total;
    final cached = added('cachedInputTokens');
    sink.usage(
      set: {
        if (last is Map) 'context': of(last, 'totalTokens'),
        'window': usage['modelContextWindow'],
      },
      add: {
        'input': max(0, added('inputTokens') - cached),
        'cacheRead': cached,
        'output': added('outputTokens'),
      },
    );
  }

  /// The account's limits: each window's percent used and when it starts
  /// again.
  void _limits(Map limits) {
    _limited = limits;
    // An extra bucket can stop this turn, but the account display shows
    // the shared Codex allowance.
    if (limits['limitId'] case final String id when id != 'codex') return;
    final rows = codexLimitRows(limits);
    if (rows.isEmpty) return;
    sink.usage(
      set: {'limits': rows, 'limitsAt': DateTime.now().millisecondsSinceEpoch},
    );
  }

  /// The limits as last heard, for when a refused turn may go again.
  Map _limited = const {};

  /// When the windows used up start again, the latest of them; null if
  /// none is said to be.
  DateTime? _lifted() {
    num? at;
    for (final name in const ['primary', 'secondary']) {
      if (_limited[name] case final Map window
          when window['usedPercent'] is num &&
              (window['usedPercent'] as num) >= 100 &&
              window['resetsAt'] is num) {
        at = max(at ?? 0, window['resetsAt'] as num);
      }
    }
    return at == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((at * 1000).round());
  }

  void _started(Map item) {
    final id = '${item['id']}';
    switch (item['type']) {
      case 'commandExecution':
        sink.item(id, 'tool', {
          'name': 'Shell',
          'line': '${item['command'] ?? ''}'.split('\n').first,
          'detail': '${item['command'] ?? ''}'.contains('\n')
              ? '${item['command']}'
              : '',
          'done': false,
        });
      case 'fileChange':
        final changes = item['changes'] as List? ?? const [];
        _changes[id] = clip(
          [for (final c in changes) '${(c as Map)['diff'] ?? ''}'].join('\n'),
          1500,
        );
        sink.item(id, 'tool', {
          'name': 'Edit',
          'line': [for (final c in changes) '${(c as Map)['path']}'].join(', '),
          'detail': _changes[id],
          'done': false,
        });
      case 'mcpToolCall':
        sink.item(id, 'tool', {
          'name': '${item['server']}.${item['tool']}',
          'line': toolLine('', item['arguments'] as Map? ?? const {}),
          'done': false,
        });
      case 'webSearch':
        sink.item(id, 'tool', {
          'name': 'Search',
          'line': '${item['query'] ?? ''}',
          'done': false,
        });
    }
  }

  /// A finished item; with [history], one read back from a resumed thread,
  /// the user's words among them.
  void _done(Map item, {bool history = false}) {
    final id = '${item['id']}';
    switch (item['type']) {
      case 'userMessage' when history:
        final text = [
          for (final c in item['content'] as List? ?? const [])
            if (c is Map && c['type'] == 'text') '${c['text']}',
        ].join('\n');
        if (text.isNotEmpty) sink.item(id, 'user', {'text': text});
      case 'agentMessage':
        final text = '${item['text'] ?? ''}';
        _last = text;
        _replyItem(id, text);
      case 'reasoning':
        final text = [
          ...(item['summary'] as List? ?? const []),
        ].join('\n\n').trim();
        if (text.isNotEmpty) sink.item(id, 'thinking', {'text': text});
      case 'commandExecution':
        final command = '${item['command'] ?? ''}';
        sink.item(id, 'tool', {
          'name': 'Shell',
          'line': command.split('\n').first,
          'detail': command.contains('\n') ? command : '',
          'output': clip('${item['aggregatedOutput'] ?? ''}'),
          'failed': (item['exitCode'] as num? ?? 0) != 0,
          'done': true,
        });
      case 'fileChange':
        final changes = item['changes'] as List? ?? const [];
        sink.item(id, 'tool', {
          'name': 'Edit',
          'line': [for (final c in changes) '${(c as Map)['path']}'].join(', '),
          'detail': clip(
            [for (final c in changes) '${(c as Map)['diff'] ?? ''}'].join('\n'),
            1500,
          ),
          'failed': item['status'] != 'completed',
          'done': true,
        });
        _changes.remove(id);
      case 'mcpToolCall':
        final error = item['error'];
        sink.item(id, 'tool', {
          'name': '${item['server']}.${item['tool']}',
          'line': toolLine('', item['arguments'] as Map? ?? const {}),
          'output': clip(
            error is Map ? '${error['message']}' : _mcpText(item['result']),
          ),
          'failed': error != null,
          'done': true,
        });
      case 'webSearch':
        sink.item(id, 'tool', {
          'name': 'Search',
          'line': '${item['query'] ?? ''}',
          'done': true,
        });
    }
  }

  static String _mcpText(Object? result) => result is Map
      ? _textOf(result['content'])
      : result == null
      ? ''
      : '$result';

  void _request(Object id, String method, Map params) {
    final key = 'ask:$id';
    final Map<String, Object?> body;
    switch (method) {
      case 'item/commandExecution/requestApproval' || 'execCommandApproval':
        final command = params['command'];
        final line = command is List ? command.join(' ') : '${command ?? ''}';
        body = {
          'tool': 'Shell',
          'line': line.split('\n').first,
          'detail': params['reason'] ?? '',
          'choices': const ['allow', 'always', 'deny'],
        };
      case 'item/fileChange/requestApproval' || 'applyPatchApproval':
        body = {
          'tool': 'Edit',
          'line': '${params['reason'] ?? 'Change files'}',
          'detail': _changes['${params['itemId']}'] ?? '',
          'choices': const ['allow', 'always', 'deny'],
        };
      case 'item/permissions/requestApproval':
        // More than its sandbox gives: the network, or folders outside its
        // own. Refused, Codex was left to fail; asked, it is given them for
        // the turn, or for the session with "always".
        final wanted = codexWanted(params['permissions']);
        body = {
          'tool': 'Permissions',
          'line': '${params['reason'] ?? wanted.split('\n').first}',
          'detail': wanted,
          'choices': const ['allow', 'always', 'deny'],
        };
      default:
        // Questions of a kind not drawn here yet: refused, not left
        // hanging.
        _write({
          'id': id,
          'error': {'code': -32601, 'message': 'Not handled by Caldo.'},
        });
        return;
    }
    _asks[key] = (id: id, method: method, params: params, body: body);
    sink.item(key, 'ask', body);
    if (_standing != null && _replay == null) return _settle();
    sink.stands('asking', note: '${body['tool']}: ${body['line']}');
  }
}
