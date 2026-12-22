import 'dart:math';

import 'agents.dart';
import 'asks_back.dart';
import 'codex_rpc.dart';
import 'project_files.dart';
import 'talk_base.dart';
import 'tool_words.dart';
import 'usage.dart';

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
  late final _rpc = CodexRpc(writeLine, firstId: 0, onMessage: _event);
  static const _callTimeout = Duration(seconds: 30);
  // A loaded worker can start the process before its app server can answer.
  static const _startupTimeout = Duration(seconds: 60);
  final _asks = <String, ({Object id, String method, Map params, Map body})>{};

  /// The chat's permission, changed in the app perhaps since Codex began:
  /// its turn under way keeps asking as it began ([retuned]).
  late String? _permission = ask.permission;
  String _last = '';

  /// The times after which what a resumed thread holds is shown: what was
  /// said in its terminal meanwhile.
  int? since;

  @override
  void replayInput(Map line) {
    if (line['method'] == null && line['result'] != null) {
      _asks.removeWhere((_, asked) => asked.id == line['id']);
    }
  }

  @override
  void afterTakeUp(String? session) {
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
    await startProgram(files, [
      'codex',
      ...codexInCaldo(ask.projectFile),
      'app-server',
    ]);
    try {
      await _rpc.initialize(
        extra: {'capabilities': null},
        timeout: _startupTimeout,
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
        }, timeout: _startupTimeout);
        forked = fork;
      } on StateError {
        // A thread never spoken in may not have been kept: begun afresh.
      }
    }
    result ??= await _call('thread/start', settings, timeout: _startupTimeout);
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

  Future<Map> _call(
    String method,
    Map<String, Object?> params, {
    Duration timeout = _callTimeout,
  }) async {
    try {
      final result = await _rpc.request(
        method,
        params: params,
        timeout: timeout,
      );
      return result as Map? ?? const {};
    } on CodexRpcError catch (error) {
      throw StateError(error.message);
    }
  }

  @override
  void programDisconnected() => _rpc.close();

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
      if (thread == null || !isConnected) {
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
    final sent = writeMessage({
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
    if (standing == null || isReplaying) return;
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
        if (thread == null || !isConnected) {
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
  Future<void> close() => stopProgram();

  /// The changes a file item will make, kept from its start for the
  /// question asked about it.
  final _changes = <String, String>{};

  @override
  void receiveLine(String line) => _rpc.takeLine(line);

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
        replyDelta('${params['itemId']}', '${params['delta'] ?? ''}');
      case 'item/completed':
        _done(params['item'] as Map? ?? const {});
      case 'turn/completed':
        clearReplyPrefixes();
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
        replyItem(id, text);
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
      ? toolText(result['content'])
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
        writeMessage({
          'id': id,
          'error': {'code': -32601, 'message': 'Not handled by Caldo.'},
        });
        return;
    }
    _asks[key] = (id: id, method: method, params: params, body: body);
    sink.item(key, 'ask', body);
    if (_standing != null && !isReplaying) return _settle();
    sink.stands('asking', note: '${body['tool']}: ${body['line']}');
  }
}
