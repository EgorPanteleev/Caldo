import 'dart:convert';

import 'package:meta/meta.dart';

import 'agents.dart';
import 'asks_back.dart';
import 'kept.dart';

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

  @protected
  bool get isReplaying => _replay != null;

  // Null means the prefix was already resolved and subsequent pieces go
  // straight through. The whole item replaces these pieces on completion.
  final _replyPrefixes = <String, String?>{};

  @protected
  void replyDelta(String id, String piece) {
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

  @protected
  void replyItem(String id, String reply) {
    _replyPrefixes.remove(id);
    sink.item(id, 'text', {'text': turnReply(reply).text});
  }

  @protected
  void clearReplyPrefixes() => _replyPrefixes.clear();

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
  @protected
  void replayInput(Map line) {}

  /// Its program as a worker before this one left it, running or ended
  /// meanwhile: what that worker handed on is read again unheard, with
  /// what it wrote, to know what is open (a question waiting, a tool under
  /// way), and the rest goes on as it comes. How the chat stands is the
  /// row's, which that worker kept: its output alone does not say a turn
  /// began, as a turn begins with what was written.
  void takeUp(Kept kept, {String? session}) {
    _replay = const _Replay();
    kept.before().forEach(receiveLine);
    for (final line in kept.written()) {
      try {
        replayInput(jsonDecode(line) as Map);
      } on FormatException {
        // Cut short as it was written.
      }
    }
    _replay = null;
    afterTakeUp(session);
    _follow(kept);
  }

  /// What a program taken up needs beyond its output: [session], its own.
  @protected
  void afterTakeUp(String? session) {}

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

  /// Its program, run apart from the worker so it outlives it.
  Kept? _kept;

  @protected
  bool get isConnected => _kept != null;

  /// How far into its program's output has been handed on: kept by the
  /// worker, for one started again to read on from.
  int? get offset => _kept?.offset;

  /// The words its program is started after: the account it runs under
  /// (`AgentLogins.envOf`).
  List<String> env = const [];

  // The chat's id is in its program's environment, and so in that of
  // every MCP server it starts: Caldo's tells another chat who a message
  // is from (`ChatTools`).
  Future<void> Function()? beforeProgramStart;

  @protected
  Future<void> startProgram(String files, List<String> argv) async => _follow(
    await Kept.start(
      files,
      boxedFor(ask, [...env, ...argv]),
      cwd: dir,
      beforeLaunch: beforeProgramStart,
      environment: {chatEnv: ask.id, ...quietEnv},
    ),
  );

  void _follow(Kept kept) {
    _kept = kept;
    kept.listen(receiveLine, (code, why, cut) {
      if (_kept == kept) {
        _kept = null;
        programDisconnected();
      }
      Kept.clear(kept.base);
      _sink.exited(code, why.trim(), cut: cut);
    });
  }

  @protected
  void receiveLine(String line) {
    if (line.trim().isEmpty) return;
    try {
      take(jsonDecode(line) as Map);
    } on FormatException {
      // Not ours: a line some tool printed past the protocol.
    }
  }

  @protected
  Future<void> writeMessage(
    Map<String, Object?> message, {
    bool confirm = false,
  }) => writeLine(jsonEncode(message), confirm: confirm);

  @protected
  Future<void> writeLine(String line, {bool confirm = false}) {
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

  @protected
  void programDisconnected() {}

  @protected
  Future<void> stopProgram() async {
    final kept = _kept;
    _kept = null;
    programDisconnected();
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
