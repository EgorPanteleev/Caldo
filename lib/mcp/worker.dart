import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:caldo_chat/caldo_chat.dart' show ChatItem, Wire;
import 'package:meta/meta.dart';
import 'package:supabase/supabase.dart';

import '../models/task.dart';
import '../services/chat_files.dart';
import '../utils/chat_title.dart';
import 'accounts.dart';
import 'agents.dart';
import 'asks_back.dart';
import 'book.dart';
import 'chat_inbox.dart';
import 'context_files.dart';
import 'kept.dart';
import 'model_catalog.dart';
import 'notices.dart';
import 'remote.dart';
import 'scoped_worker.dart';
import 'subscriptions.dart';
import 'talk.dart';
import 'task_report.dart';
import 'terminal.dart';
import 'tools.dart';
import 'transcript_writer.dart';
import 'usage.dart';
import 'watch.dart';
import 'worker_usage.dart';
import 'project_files.dart';
import 'workspace.dart';

/// Who this worker is, kept beside the session so it is the same worker
/// each time it starts, and where each chat it runs had got to.
class WorkerState {
  final File file;
  late String id;
  String? name;

  /// Per chat: how far into its output file has been sent, the seq the next
  /// piece is sent as, the last two snapshots' seqs, and how far into its
  /// events file has been read.
  final Map<String, Map<String, int>> chats = {};

  /// Per chat moved from its chat to its terminal: when, so what was said
  /// there is read back into the chat from its transcript on the way back.
  final Map<String, int> marks = {};

  /// Per chat spoken to in messages: how far into its program's output has
  /// been handed on, for a worker started again to read on from.
  final Map<String, int> talks = {};

  /// A clear or compact accepted while a turn is still running.
  final deferred = <String, String>{};

  /// Task reports live in the same restart checkpoint as the agent sessions.
  final taskReports = <TaskReport>[];

  /// The folders a project's info was written into one way, before
  /// [ProjectSync] keeps its own list: read once, for their copies to go.
  final Set<String> projectDirs = {};

  WorkerState(this.file) {
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map;
      id = json['id'] as String;
      name = json['name'] as String?;
      for (final MapEntry(:key, :value)
          in (json['chats'] as Map? ?? const {}).entries) {
        chats[key as String] = (value as Map).cast<String, int>();
      }
      marks.addAll((json['marks'] as Map? ?? const {}).cast<String, int>());
      talks.addAll((json['talks'] as Map? ?? const {}).cast<String, int>());
      deferred.addAll(
        (json['deferred'] as Map? ?? const {}).cast<String, String>(),
      );
      taskReports.addAll([
        for (final row in json['task_reports'] as List? ?? const [])
          TaskReport.fromJson(row as Map),
      ]);
      projectDirs.addAll([
        for (final d in json['project_dirs'] as List? ?? const []) '$d',
      ]);
    } catch (_) {
      id = _uuid();
    }
  }

  /// What was last written, so a save with nothing changed writes
  /// nothing: the worker saves every second while a terminal is open.
  String? _saved;

  void save({bool flush = false}) {
    final text = jsonEncode({
      'id': id,
      'name': name,
      'chats': chats,
      'marks': marks,
      'talks': talks,
      'deferred': deferred,
      'task_reports': [for (final report in taskReports) report.toJson()],
      'project_dirs': projectDirs.toList(),
    });
    if (text == _saved) return;
    file.parent.createSync(recursive: true);
    final next = File('${file.path}.next')
      ..writeAsStringSync(text, flush: flush);
    next.renameSync(file.path);
    _saved = text;
  }

  static String _uuid() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}'
        '-${h.substring(16, 20)}-${h.substring(20)}';
  }
}

/// How a turn of Claude's ended, for a task waiting on its answer.
typedef _Turn = ({bool answered, String text});

/// One chat running here.
class _Live {
  final ChatAsk ask;
  final AgentSpec spec;

  /// Where its output file has been read to, and its events file.
  int offset;
  int events;

  /// The seq the next piece goes up as, and the last two snapshots'.
  int seq;
  int snap;
  int lastSnap;

  /// Read, not yet sent; a UTF-8 character cut across two reads is held by
  /// the decoder until the rest comes.
  final pending = StringBuffer();
  late final ByteConversionSink decoder;

  /// The chat's private channel, on which what is read goes out at once.
  final RealtimeChannel line;

  /// Where [pending] starts in this run's output, and how far into it has
  /// been broadcast; [life] tells this run from one before, which counted
  /// from nothing too.
  int at = 0;
  int cast = 0;
  final life = DateTime.now().microsecondsSinceEpoch;

  DateTime sentAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime wroteAt = DateTime.now();
  bool sending = false;
  int sinceSnap = 0;
  String state = 'running';
  String? session;

  /// Keys are put in one after another, in the order they were sent.
  Future<void> typing = Future.value();

  /// Completed with the first turn's end, for a task waiting on it.
  Completer<_Turn>? turn;

  /// Its settings changed while it was at work: started again with them
  /// once its turn is done.
  bool retune = false;

  _Live(
    this.ask,
    this.spec, {
    required this.offset,
    required this.events,
    required this.seq,
    required this.snap,
    required this.lastSnap,
    required this.line,
  }) {
    decoder = const Utf8Decoder(allowMalformed: true).startChunkedConversion(
      StringConversionSink.fromStringSink(_NoNul(pending)),
    );
  }

  Map<String, int> get kept => {
    'offset': offset,
    'events': events,
    'seq': seq,
    'snap': snap,
    'last_snap': lastSnap,
  };
}

/// [into] less NULs: a terminal's output goes up as text, which Postgres
/// refuses with one in it, and a refused piece stopped the terminal for
/// good. A terminal draws nothing for one anyway.
class _NoNul implements StringSink {
  final StringSink into;
  _NoNul(this.into);

  @override
  void write(Object? object) {
    final text = '$object';
    into.write(text.contains('\u0000') ? text.replaceAll('\u0000', '') : text);
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      write(objects.join(separator));

  @override
  void writeCharCode(int charCode) {
    if (charCode != 0) into.writeCharCode(charCode);
  }

  @override
  void writeln([Object? object = '']) {
    write(object);
    into.writeln();
  }
}

typedef TalkFactory =
    Talk? Function(
      AgentSpec spec,
      ChatAsk ask,
      TalkSink sink,
      String dir, {
      String? given,
      String? promptFile,
    });

/// Runs the agents the app asks this computer for, each in a terminal of
/// its own ([Tmux]), and is the way between them and the app: what the
/// terminal writes goes up as `chat_out`, a few times a second at most;
/// what the app types comes down as `chat_in` and is put in as keys.
///
/// Realtime says the moment something is asked; a look every so often
/// catches what it dropped.
class Worker {
  final SupabaseRemote remote;
  final ScopedWorker? scoped;
  final Tmux tmux;
  final AgentBook book;
  final WorkerState state;
  final String home;
  final void Function(String line) log;
  final TalkFactory _makeTalk;

  final Map<String, _Live> _live = {};

  /// The chats spoken to in messages, by id: their programs, while up.
  final Map<String, _Talker> _talks = {};

  late final _inbox = ChatInbox(
    state.id,
    apply: (command, begin) =>
        _apply(command['chat_id'] as String, command, begin: begin),
    report: _reportDelivery,
    log: log,
  );

  Worker({
    required this.remote,
    required this.tmux,
    required this.book,
    required this.state,
    required this.home,
    this.caldo,
    this.scoped,
    void Function(String line)? log,
    GitHub? github,
    TalkFactory makeTalk = Talk.of,
  }) : log = log ?? print,
       _makeTalk = makeTalk,
       github = github ?? GitHub();

  @visibleForTesting
  Future<
    ({
      Future<void> Function(Map<String, Object?>) send,
      Future<void> Function() close,
    })
  >
  attachTalkForTest(
    ChatAsk ask,
    AgentSpec spec,
    Talk Function(TalkSink) build,
  ) async {
    _know(ask);
    final talker = _talks[ask.id] = await _Talker.make(this, ask, spec);
    final talk = talker.talk = build(talker);
    await talk.start(files: talker._files);
    return (
      send: (row) => _apply(ask.id, row),
      close: () async {
        _talks.remove(ask.id);
        await talker.close();
      },
    );
  }

  @visibleForTesting
  Future<bool> readInboxForTest() async => (await _readInbox(await _db)).more;

  @visibleForTesting
  Future<void> takeAskedForTest(String chat, String from) =>
      _takeAsked(chat, from);

  @visibleForTesting
  Future<void> scanForTest({bool inboxFirst = false}) =>
      _guard(() => _look(inboxFirst: inboxFirst));

  Future<({bool more, DateTime? next})> _readInbox(SupabaseClient db) async {
    // Restore a deferred clear before the next queued message could use
    // the old context after restart.
    await Future.wait([
      for (final talker in _talks.values) _guard(talker._applyDeferred),
    ]);
    return _inbox.read(db, {..._live.keys, ..._talks.keys});
  }

  /// The account's tasks, for those its chats were sent from: where each
  /// stands and the answer written back to it, and one left to start when
  /// due started then. Without it a task's chat is only a chat.
  final Caldo? caldo;

  /// Reads the pull requests its chats are subscribed to.
  final GitHub github;

  /// At most this often a chat's output goes up: a spinner redrawn every
  /// tenth of a second would otherwise be ten rows a second.
  static const _gap = Duration(milliseconds: 200);

  /// A snapshot after this many pieces, once the terminal is quiet.
  static const _snapEvery = 300;

  Future<SupabaseClient> get _db => remote.signedIn();

  /// The accounts chats may run under, beside the worker's own.
  late final logins = AgentLogins(home: home, root: '${book.config}/accounts');

  String get name => state.name ?? Platform.localHostname;

  Future<Never> run() async {
    // Nothing goes on until the server has heard of this worker: a chat
    // can only be asked of one it knows.
    for (var wait = 5; ; wait = min(wait * 2, 300)) {
      try {
        await _hello();
        // Read before any chat is taken up, so each starts under its own.
        await _guard(_tendAccounts);
        await _adopt();
        unawaited(_guard(_sweep));
        unawaited(_guard(_sweepAsks));
        unawaited(_guard(_syncProjects));
        break;
      } catch (e) {
        log('worker: $e; trying again in ${wait}s');
        await Future<void>.delayed(Duration(seconds: wait));
      }
    }
    _listen();
    _pumpSoon();
    Timer.periodic(const Duration(seconds: 1), (_) => _guard(_check));
    Timer.periodic(const Duration(seconds: 30), (_) => _guard(_hello));
    Timer.periodic(_watchEvery, (_) => _watchSoon(Duration.zero));
    // A change heard at once by realtime; this, should one be missed.
    Timer.periodic(const Duration(minutes: 1), (_) => _guard(_syncProjects));
    _watchSoon(const Duration(seconds: 5));
    _tendSoon(const Duration(seconds: 20));
    while (true) {
      final inboxFirst = _inboxWoken;
      _inboxWoken = false;
      await _guard(() => _look(inboxFirst: inboxFirst));
      await _guard(_answerWaiting);
      await _guard(_sendTaskReports);
      await Future.any([
        _wake.future,
        Future<void>.delayed(const Duration(seconds: 15)),
      ]);
      if (_wake.isCompleted) _wake = Completer<void>();
    }
  }

  var _wake = Completer<void>();
  bool _inboxWoken = false;
  String? _failing;

  Future<void> _guard(Future<void> Function() body) async {
    try {
      await body();
      _failing = null;
    } catch (e) {
      if ('$e' != _failing) log('worker: $e');
      _failing = '$e';
    }
  }

  final _modelCatalog = ModelCatalog();
  final _usage = WorkerUsage();

  /// Says this worker is here, and what it can run.
  Future<void> _hello() async {
    final db = await _db;
    final access = scoped;
    if (access != null) {
      access.credential.check(
        server: remote.server,
        account: db.auth.currentUser?.id,
        worker: state.id,
      );
      await access.heartbeat();
    }
    final agents = book.read();
    await _modelCatalog.refresh(agents);
    final usage = await _usage.read();
    final seenAt = DateTime.now().toUtc().toIso8601String();
    final fields = <String, Object?>{
      'name': name,
      'home': home,
      'agents': [
        for (final a in agents)
          a.toJson(
            modelLabels: _modelCatalog.labelsFor(a),
            defaultModel: _modelCatalog.defaultFor(a),
          ),
      ],
      'dirs': book.dirs(),
    };
    Future<void> publish(Map<String, Object?> metadata) async {
      final workers = db.from('workers');
      if (access == null) {
        await workers.upsert({'id': state.id, 'seen_at': seenAt, ...metadata});
      } else {
        // Capabilities and resource samples are still account operations.
        // This update must not refresh the heartbeat or recreate the worker.
        await workers.update(metadata).eq('id', state.id);
      }
    }

    try {
      await publish({
        ...fields,
        'resources': usage.isEmpty ? null : {...usage, 'sampled_at': seenAt},
      });
    } on PostgrestException catch (e) {
      // A worker can still register while its server awaits the migration.
      if (e.code != 'PGRST204' || !e.message.contains('resources')) rethrow;
      await publish(fields);
    }
  }

  /// Takes up the chats still running in tmux from before this worker
  /// started, and says the rest have ended.
  Future<void> _adopt() async {
    final db = await _db;
    final panes = await tmux.panes();
    final mine = await db
        .from('chats')
        .select()
        .eq('worker_id', state.id)
        .inFilter('state', [
          'running',
          'asking',
          'idle',
          'finished',
          'your_turn',
          'limited',
        ]);
    for (final row in mine) {
      // With its context, so a program started again for it is told it.
      final ask = await _withContext(ChatAsk.fromJson(row));
      final before = row['state'] as String;
      _know(ask);
      // Answered before: its task has the answer already.
      if (_ready(before)) _answered.add(ask.id);
      if (ask.mode == 'chat') {
        final spec = _specOf(ask.agent);
        if (spec == null) {
          await _set(
            ask.id,
            'ended',
            'There is no ${ask.agent} on $name.',
            recoveredFrom: before,
          );
          continue;
        }
        final talker = _talks[ask.id] = await _Talker.make(this, ask, spec)
          ..state = before
          .._note = row['note'] as String?;
        if (talker.takeUp()) {
          log('[${_short(ask.id)}] taken up again (chat)');
          continue;
        }
        // Its program is gone (or was the last worker's child, and went
        // with it) in the middle of a turn: carried on from its session,
        // as one cut off under a worker is.
        if (!_ready(before)) {
          talker.cutOff(
            'Cut off when the worker on $name started again.',
            carryOn: true,
          );
        }
        continue;
      }
      final kept = state.chats[ask.id];
      final pane = panes[Tmux.nameOf(ask.id)];
      final spec = _specOf(ask.agent);
      if (pane != null && kept != null && spec != null) {
        final live = _live[ask.id] =
            _Live(
                ask,
                spec,
                // Skipped to the end of its files: what was read but not
                // sent went with the last worker, and the snapshot below
                // draws the screen whole instead.
                offset: _lengthOf(tmux.outOf(ask.id)),
                events: _lengthOf(tmux.eventsOf(ask.id)),
                seq: await _seqAfter(ask.id, kept),
                snap: kept['snap'] ?? -1,
                lastSnap: kept['last_snap'] ?? -1,
                line: _lineOf(ask.id),
              )
              ..state = before
              ..session = row['session'] as String?;
        await _snapshot(ask.id, live);
        if (pane.dead) {
          await _end(ask.id, live, pane.status, recoveredFrom: before);
          continue;
        }
        log('[${_short(ask.id)}] taken up again');
      } else {
        state.chats.remove(ask.id);
        if (pane != null) await tmux.kill(ask.id);
        await _set(
          ask.id,
          'ended',
          'Its terminal was gone when the worker '
              'on $name started again.',
          recoveredFrom: before,
        );
      }
    }
  }

  void _listen() {
    remote.client
        .channel('caldo-worker')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chat_in',
          callback: (_) => _wakeInbox(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chats',
          callback: (change) {
            final gone = change.eventType == PostgresChangeEvent.delete;
            final id = (gone ? change.oldRecord : change.newRecord)['id'];
            if (gone && (_live.containsKey(id) || _talks.containsKey(id))) {
              unawaited(_guard(() => _drop(id as String)));
            }
            // Its own folder goes with it, whichever worker ran it: none
            // but this computer's would be there.
            if (gone && id is String) {
              unawaited(_guard(() => Workspace.remove(home, id)));
            }
            if (!_wake.isCompleted) _wake.complete();
          },
        )
        .subscribe();
    // A message left for later, or taken back: the next one's time is
    // looked at again. A channel of its own, so a server without the table
    // yet costs only this.
    remote.client
        .channel('caldo-worker-later')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_later',
          callback: (_) {
            if (!_wake.isCompleted) _wake.complete();
          },
        )
        .subscribe();
    // A subscription made: looked at soon, so the first round of what it
    // watches is seen before anything is told. One changed or put away is
    // read at the next round; its worker's own writes, of what it has
    // seen, come back as changes too.
    remote.client
        .channel('caldo-worker-subscriptions')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chat_subscriptions',
          callback: (_) => _watchSoon(const Duration(seconds: 1)),
        )
        .subscribe();
    // A project's info changed: its folders' files written at once.
    remote.client
        .channel('caldo-worker-projects')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'agent_projects',
          callback: (_) => unawaited(_guard(_syncProjects)),
        )
        .subscribe();
    // A project's files asked to be read or written: answered at once.
    remote.client
        .channel('caldo-worker-context')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'agent_context_asks',
          callback: (change) =>
              unawaited(_guard(() => _answer(change.newRecord))),
        )
        .subscribe();
    // An account asked for, a code handed back, one removed: seen to at
    // once.
    remote.client
        .channel('caldo-worker-accounts')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'agent_accounts',
          callback: (change) {
            // Its own writes come back too: a limit read is no news.
            final row = change.newRecord;
            if (change.eventType == PostgresChangeEvent.update &&
                row['state'] == 'ready' &&
                _accounts[row['id']]?.state == 'ready') {
              return;
            }
            _tendSoon(const Duration(milliseconds: 300));
          },
        )
        .subscribe();
  }

  /// A broadcast wakes the same reader as a row notification. Applying
  /// the payload here could jump ahead of older committed commands.
  RealtimeChannel _lineOf(String chat) =>
      remote.client
          .channel(
            'chat:$chat',
            opts: const RealtimeChannelConfig(private: true),
          )
          .onBroadcast(event: 'in', callback: (_) => _wakeInbox())
        ..subscribe();

  void _wakeInbox() {
    _inboxWoken = true;
    _wakeLook();
  }

  void _wakeLook() {
    if (!_wake.isCompleted) _wake.complete();
  }

  /// Starts the chats asked of this worker, and puts in what was typed.
  Future<void> _look({required bool inboxFirst}) async {
    if (scoped?.revoked == true) return;
    final db = await _db;
    // Input for an open chat can reach its agent while other launches
    // and task refreshes are still waiting for this scan.
    if (inboxFirst) await _guard(() => _lookInbox(db));
    if (scoped?.revoked == true) return;
    final asked = await db
        .from('chats')
        .select('id, task_uuid')
        .eq('worker_id', state.id)
        .eq('state', 'new');
    for (final row in asked) {
      if (scoped?.revoked == true) return;
      await _takeAsked(
        row['id'] as String,
        'new',
        task: row['task_uuid'] != null,
      );
    }
    final due = await _startDue();
    if (scoped?.revoked == true) return;
    if (!inboxFirst || asked.isNotEmpty || due) await _lookInbox(db);
  }

  Future<void> _lookInbox(SupabaseClient db) async {
    final (:more, :next) = await _readInbox(db);
    _nextLater?.cancel();
    if (next != null) {
      _nextLater = Timer(next.difference(DateTime.now()), _wakeInbox);
    }
    if (more) _wakeInbox();
  }

  /// Starts chat [id] once taken from [from]: a second
  /// worker started with the same id — or this one looking twice — finds
  /// it taken and leaves it. A task's chat sent with words of its own
  /// ([ChatAsk] `preface`) is told its task as the task is now.
  Future<void> _takeAsked(
    String id,
    String from, {
    bool task = false,
    int? taskRevision,
  }) async {
    final db = await _db;
    ScopedChatStatus? checked;
    try {
      final requested = await _statusForCommand(id);
      if (requested != null && requested.state != from) return;
      // Do the chat's wake authorization while its opening is still pending.
      // The claim below checks the newly verified state, assignment and mode.
      checked = requested?.mode == 'chat'
          ? await _statusForCommand(id)
          : requested;
      if (checked != null && checked.state != from) return;
    } on ScopedWorkerFailure catch (error) {
      // The credential belongs to the worker, so revocation ends this scan
      // and leaves every queued opening eligible after re-enrollment.
      if (scoped?.revoked == true) rethrow;
      log('[${_short(id)}] automatic start will retry: $error');
      return;
    } on UndeliverableCommand catch (error) {
      if (scoped?.revoked == true) return;
      final failed = await db
          .from('chats')
          .update({'state': 'failed', 'note': error.message})
          .eq('id', id)
          .eq('worker_id', state.id)
          .eq('state', from)
          .select('task_uuid')
          .maybeSingle();
      if (failed?['task_uuid'] case final String task) {
        _taskOf[id] = task;
        _follow(id, 'failed', error.message);
      }
      return;
    }

    // Use the claimed row so edits made while it was waiting are included.
    if (scoped?.revoked == true) return;
    final row = await _claim(
      db,
      id,
      from,
      task: task,
      taskRevision: taskRevision,
      mode: checked?.mode,
    );
    if (row == null) return;
    var ask = ChatAsk.fromJson(row);
    _know(ask);
    _tellTask(ask.id, AgentState.working);
    final told = await _toldNow(row);
    if (told != null && told != ask.prompt) {
      await db.from('chats').update({'prompt': told}).eq('id', ask.id);
      ask = ChatAsk.fromJson({...row, 'prompt': told});
    }
    await _guard(
      () async => ask.mode == 'chat'
          ? await _startTalk(ask, checkedStatus: checked)
          : await _start(ask),
    );
  }

  Future<Map<String, dynamic>?> _claim(
    SupabaseClient db,
    String id,
    String from, {
    required bool task,
    required String? mode,
    int? taskRevision,
  }) async {
    if (task) {
      try {
        final row = await db.rpc(
          'claim_task_chat',
          params: {
            'p_chat': id,
            'p_worker': state.id,
            'p_from': from,
            'p_task_revision': ?taskRevision,
            'p_mode': ?mode,
          },
        );
        return (row as Map?)?.cast<String, dynamic>();
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST202') rethrow;
      }
    }
    // The scoped credential can be revoked while the RPC was in flight.
    if (scoped?.revoked == true) return null;
    final claim = db
        .from('chats')
        .update({'state': 'running'})
        .eq('id', id)
        .eq('worker_id', state.id)
        .eq('state', from);
    return (mode == null ? claim : claim.eq('mode', mode))
        .select()
        .maybeSingle();
  }

  /// What a task's chat sent with a preface is told first, from its task
  /// as it is now — notes added since it was sent, say — or null to keep
  /// the words it was sent with.
  Future<String?> _toldNow(Map row) async {
    final preface = row['preface'] as String?;
    final task = row['task_uuid'] as String?;
    final caldo = this.caldo;
    if (preface == null || task == null || caldo == null) return null;
    final canonical = row['handoff_task'] as Map?;
    try {
      await caldo.refresh();
    } catch (_) {
      if (canonical == null) return null;
    }
    final h = caldo.book.tasks.where((t) => t.uuid == task).firstOrNull;
    final current = canonical == null
        ? h?.task
        : _handoffTask(canonical) ?? h?.task;
    return current == null
        ? null
        : taskMessage(
            current,
            preface,
            parents: [
              if (h != null)
                for (final p in caldo.book.parentsOf(h)) p.task,
            ],
          );
  }

  Task? _handoffTask(Map row) {
    try {
      return Book.taskOf(row.cast<String, Object?>());
    } catch (error) {
      log('Could not read claimed task: $error');
      return null;
    }
  }

  DateTime _dueLookedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Starts the chats left to wait for their tasks whose day or time has
  /// come — read from the task each time, so one moved to another day
  /// waits for that day — and ends those whose task went meanwhile.
  Future<bool> _startDue() async {
    final caldo = this.caldo;
    if (caldo == null || scoped?.revoked == true) return false;
    // Every write to a chat wakes the look, its worker's own among them:
    // the tasks are pulled for this a few times a minute at most.
    final now = DateTime.now();
    if (now.difference(_dueLookedAt) < const Duration(seconds: 10)) {
      return false;
    }
    _dueLookedAt = now;
    final db = await _db;
    final rows = await db
        .from('chats')
        .select()
        .eq('worker_id', state.id)
        .eq('state', 'waiting');
    // One with no task waits for the user to start it, whenever.
    final waiting = [...rows.where((r) => r['task_uuid'] != null)];
    if (waiting.isEmpty) return false;
    await caldo.refresh();
    var started = false;
    for (final row in waiting) {
      if (scoped?.revoked == true) return started;
      final uuid = row['task_uuid'] as String?;
      final h = uuid == null
          ? null
          : caldo.book.tasks.where((t) => t.uuid == uuid).firstOrNull;
      if (h == null || h.task.done) {
        await _set(
          row['id'] as String,
          'ended',
          h == null
              ? 'Its task was deleted before it was due.'
              : 'Its task was ticked off before it was due.',
        );
        continue;
      }
      if (!h.task.isDueBy(now)) continue;
      log('[${_short(row['id'] as String)}] its task is due');
      await _takeAsked(
        row['id'] as String,
        'waiting',
        task: true,
        taskRevision: caldo.book.row('tasks', h.uuid)?.seq,
      );
      started = true;
    }
    return started;
  }

  /// Wakes [_look] when the next message left for later is due.
  Timer? _nextLater;

  /// How often what chats are subscribed to is looked at: a minute late
  /// at most, a call to GitHub a repository a minute — far inside its
  /// limit of 5000 an hour.
  static const _watchEvery = Duration(minutes: 1);

  Timer? _watchTimer;
  Future<void>? _watching;

  void _watchSoon(Duration wait) {
    _watchTimer?.cancel();
    _watchTimer = Timer(wait, () {
      // One round at a time: a slow `gh` must not be asked twice.
      _watching ??= _guard(_watch).whenComplete(() => _watching = null);
    });
  }

  /// Looks at what this worker's chats are subscribed to and tells each
  /// chat what has happened since the last look, as one message. What a
  /// chat has seen is written before it is told — a write that keeps
  /// failing must not tell it the same every minute. One for a chat not
  /// running here is left as it was, and told once it is started again.
  Future<void> _watch() async {
    final db = await _db;
    final rows = await db
        .from('chat_subscriptions')
        .select('*, chats!inner(worker_id, dir, agent)')
        .eq('chats.worker_id', state.id)
        .order('id', ascending: true);
    if (rows.isEmpty) return;
    final read = <String, Future<List<Pull>>>{};
    for (final row in rows) {
      var sub = Subscription.fromJson(row);
      final chat = sub.chat;
      final of = row['chats'] as Map? ?? const {};
      // A shell would run the words as a command.
      if (_specOf('${of['agent']}')?.talks != true) continue;
      final dir = _expand(of['dir'] as String? ?? home);
      Future<void> fail(Object e) async {
        if (sub.error == '$e') return;
        log('[${_short(chat)}] cannot watch ${sub.label}: $e');
        await db
            .from('chat_subscriptions')
            .update({'error': '$e'})
            .eq('id', sub.id);
      }

      if (sub.target == null) {
        try {
          final repo = await github.repoIn(dir);
          await db
              .from('chat_subscriptions')
              .update({'target': repo, 'error': null})
              .eq('id', sub.id);
          sub = Subscription.fromJson({...row, 'target': repo, 'error': null});
        } catch (e) {
          await fail(e);
          continue;
        }
      }
      final List<Pull> pulls;
      try {
        pulls = await (read[sub.target!] ??= github.pulls(sub.target!));
      } catch (e) {
        await fail(e);
        continue;
      }
      var (:told, :seen) = pullEvents(sub, pulls);
      final live = _live.containsKey(chat) || _talks.containsKey(chat);
      if (told.isNotEmpty && !live) continue;
      final known = jsonEncode(seen) == jsonEncode(sub.seen ?? const {});
      if (!known || sub.error != null) {
        await db
            .from('chat_subscriptions')
            .update({'seen': seen, 'error': null})
            .eq('id', sub.id);
      }
      if (told.isEmpty) continue;
      final by = await _openers(sub, pulls);
      if (by.isNotEmpty) told = pullEvents(sub, pulls, by: by).told;
      log('[${_short(chat)}] told of ${told.length} in ${sub.label}');
      await _apply(chat, {
        'kind': 'line',
        'data': pullsMessage(sub, told),
        'key': 'e${sub.id}-${DateTime.now().microsecondsSinceEpoch}',
        'sender': eventSender(sub),
      });
    }
  }

  /// Which of the account's chats opened [pulls], by number, as [sub]'s
  /// events name them. None if it can't be read: the events go as before.
  Future<Map<int, String>> _openers(Subscription sub, List<Pull> pulls) async {
    try {
      final db = await _db;
      final rows = await readWithFirstMessage(
        (excerpt) async => db
            .from('chat_pulls')
            .select('number, chat_id, chats(title, prompt$excerpt)')
            .eq('repo', sub.target!)
            .inFilter('number', [for (final p in pulls) p.number]),
      );
      return {
        for (final row in rows)
          row['number'] as int: openerLabel(
            row['chat_id'] as String,
            chatTitleFromRow(row['chats'] as Map? ?? const {}),
            told: sub.chat,
          ),
      };
    } catch (e) {
      log('[${_short(sub.chat)}] cannot tell who opened pull requests: $e');
      return const {};
    }
  }

  /// Notes the pull requests one of [chat]'s tool calls opened
  /// (`chat_pulls`), so a chat told of them knows whom to talk to. The
  /// first chat to show one keeps it: a second `gh pr create` on the same
  /// branch only prints the link to the one already there.
  void _notePulls(String chat, String tool, String command, String output) {
    final made = pullsOpened(tool, command, output);
    if (made.isEmpty) return;
    unawaited(
      _guard(() async {
        final db = await _db;
        // Only the rows new here come back: one shown again isn't told
        // again.
        final kept = await db
            .from('chat_pulls')
            .upsert(
              [
                for (final p in made)
                  {
                    'chat_id': chat,
                    'repo': p.repo,
                    'number': p.number,
                    'url': p.url,
                  },
              ],
              onConflict: 'user_id,repo,number',
              ignoreDuplicates: true,
            )
            .select('repo, number');
        log(
          '[${_short(chat)}] opened '
          '${made.map((p) => '${p.repo}#${p.number}').join(', ')}',
        );
        for (final row in kept) {
          notices.opened(chat, '${row['repo']}#${row['number']}');
        }
      }),
    );
  }

  Future<void> _reportDelivery(ChatCommand row, String issue) async {
    final chat = row['chat_id'] as String;
    final db = await _db;
    if (_talks[chat] case final talker?) {
      final key = row['key'] ?? row['id'];
      final id = 'inbox:${row['kind']}:$key';
      await db
          .from('chat_items')
          .upsert(
            talker._itemRow(id, 'note', {'text': issue, 'error': true}),
            ignoreDuplicates: true,
          );
    } else {
      await db.from('chats').update({'note': issue}).eq('id', chat);
    }
  }

  /// A command claimed from the inbox, or one from an internal producer.
  /// Preparation can be retried until [begin] records the handoff boundary.
  Future<void> _apply(String chat, Map row, {BeginDelivery? begin}) async {
    Future<void> handOff() async => begin?.call();
    final key = row['key'] ?? (row['id'] == null ? null : 'i${row['id']}');
    final live = _live[chat];
    final talker = _talks[chat];
    if (live != null) _brisk();
    switch (row['kind']) {
      case 'line' when talker != null:
        final text = row['data'] as String? ?? '';
        if (!_keepsFirstMessage(talker.ask) && !_isEvent(row)) {
          _name(talker.ask, text);
        }
        final sender = row['sender'] is Map ? row['sender'] as Map : null;
        await _inTurn(chat, () async {
          final fetched = <String>[];
          final files = await _fetch(
            chat,
            row['files'],
            retainPictures: true,
            removeAfter: begin != null ? fetched : null,
          );
          await talker.wake();
          await handOff();
          talker.carrying = key is String && key.startsWith(CarryOn.key);
          notices.heard(chat, sender);
          await talker.say(
            text,
            id: key is String ? 'u$key' : null,
            files: files,
            sender: sender,
            confirm: begin != null,
          );
          _removeFetched(fetched);
        });
      case 'picture' when talker != null:
        final files = row['files'];
        final file = files is List ? files.whereType<Map>().firstOrNull : null;
        final object = ChatFiles.objectId(chat, file?['key']);
        // Pictures only write a stable transcript item and can safely retry.
        if (file != null && object != null) {
          await talker.picture(object, row['data'] as String? ?? '', file);
        }
      case 'answer' when talker != null:
        final (item, choice, answers) = answerOf(row['data'] as String?);
        if (item != null) {
          await handOff();
          await talker.answer(
            item,
            choice,
            answers: answers,
            confirm: begin != null,
          );
        }
      case 'edit' when talker != null:
        final (item, text) = editOf(row['data'] as String?);
        if (item == null) break;
        notices.heard(chat, null);
        await _inTurn(chat, () => talker.edit(item, text, begin: begin));
      case 'interrupt' when talker != null:
        await handOff();
        await talker.interrupt(confirm: begin != null);
      case 'clear' when talker != null:
        await handOff();
        await _inTurn(chat, () => talker.clear(keep: begin != null));
      case 'compact' when talker != null:
        await handOff();
        await _inTurn(chat, () => talker.compact(keep: begin != null));
      case 'stop' when talker != null:
        await handOff();
        _talks.remove(chat);
        await talker.close();
        await _set(chat, 'ended', null);
      case 'mode':
        await handOff();
        await _move(chat, row['data'] as String? ?? '');
      case 'settings':
        await handOff();
        await _retune(chat, from: row['data'] as String?);
      case 'start' when live == null && talker == null:
        await _restart(chat, begin: begin);
      case 'start' when talker != null && talker.talk == null:
        await talker.wake(begin: begin);
      case 'stop' when live != null:
        await handOff();
        await tmux.kill(chat);
      case 'size':
        final cols = row['cols'] as int?;
        final rows = row['rows'] as int?;
        if (cols == null || rows == null) break;
        if (live != null) {
          await _type(live, () => tmux.resize(chat, cols, rows));
        }
        // Both resize and saving the dimensions can safely be retried.
        final db = await _db;
        await db
            .from('chats')
            .update({'cols': cols, 'rows': rows})
            .eq('id', chat);
      case 'keys' when live != null:
        await _type(live, () async {
          await handOff();
          notices.typed(chat);
          await tmux.keys(chat, utf8.encode(row['data'] as String? ?? ''));
        });
      case 'line' when live != null:
        final text = row['data'] as String? ?? '';
        if (!_isEvent(row)) _name(live.ask, text);
        final sender = row['sender'] is Map ? row['sender'] as Map : null;
        await _type(live, () async {
          final fetched = <String>[];
          final files = await _fetch(
            chat,
            row['files'],
            removeAfter: begin != null ? fetched : null,
          );
          await handOff();
          notices.heard(chat, sender);
          await tmux.line(chat, withSender(withFiles(text, files), sender));
          _removeFetched(fetched);
        });
      default:
        if (live == null &&
            talker == null &&
            !const {'start', 'stop', 'size'}.contains(row['kind'])) {
          throw StateError('The chat is not running.');
        }
    }
  }

  Future<void> _type(_Live live, Future<void> Function() type) {
    final typed = live.typing.then((_) => type());
    live.typing = typed.then((_) {}, onError: (Object _) {});
    return typed;
  }

  /// Whether [row] tells of what the chat is subscribed to: not words a
  /// chat is named by.
  static bool _isEvent(Map row) =>
      row['sender'] is Map && (row['sender'] as Map)['event'] != null;

  /// Each chat's messages, said one after another: one sent with files
  /// waits on their taking down, and one typed after it, heard meanwhile,
  /// must not go first.
  final _saying = <String, Future<void>>{};

  Future<void> _inTurn(String chat, Future<void> Function() say) {
    final said = (_saying[chat] ?? Future.value()).then((_) => say());
    _saying[chat] = said.then((_) {}, onError: (_) {});
    return said;
  }

  /// The files sent with a message to [chat], taken down from the server
  /// into the chat's own folder on this computer. Photos shown in the chat
  /// also stay in Storage for devices that open its history later. The
  /// inbox supplies [removeAfter] to keep uploads available across retries.
  Future<List<Given>> _fetch(
    String chat,
    Object? files, {
    bool retainPictures = false,
    List<String>? removeAfter,
  }) async {
    if (files is! List || files.isEmpty) return const [];
    SupabaseClient? db;
    String? given;
    try {
      db = await _db;
      if (removeAfter != null && db.auth.currentUser == null) {
        throw StateError('The worker has no session for chat attachments.');
      }
      given = tmux.givenOf(chat);
    } catch (e) {
      if (removeAfter != null) rethrow;
      log('[${_short(chat)}] could not take its files down: $e');
    }
    final bucket = db?.storage.from(ChatFiles.bucket);
    final user = db?.auth.currentUser?.id;
    final out = <Given>[];
    for (final f in files.whereType<Map>()) {
      final key = '${f['key'] ?? ''}';
      final name = '${f['name'] ?? key.split('/').last}';
      final mime = '${f['mime'] ?? 'application/octet-stream'}';
      final size = f['size'] is int ? f['size'] as int : 0;
      // "<chat>/<uuid>": the server takes no key in other letters than
      // Latin, so the name comes beside it — and, being the app's, is
      // kept from leaving the chat's folder here.
      final object = ChatFiles.objectId(chat, key);
      if (removeAfter != null && object == null) {
        throw UndeliverableCommand(
          'Message was not sent because "$name" has an invalid attachment reference. '
          'Attach the file again and resend.',
        );
      }
      final keep =
          retainPictures && mime.startsWith('image/') && object != null;
      final safe = name
          .replaceAll(RegExp(r'[/\\\x00]'), '_')
          .replaceFirst(RegExp(r'^\.+'), '');
      String? path;
      if (bucket != null && given != null && user != null && object != null) {
        try {
          final bytes = await bucket.download('$user/$key');
          final file = File('$given/$object/${safe.isEmpty ? 'file' : safe}');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes, flush: true);
          path = file.path;
        } catch (e) {
          if (removeAfter != null) {
            // Storage can report a deleted object as either 404 or 400.
            if (e is StorageException &&
                (e.statusCode == '404' ||
                    (e.statusCode == '400' &&
                        e.message.toLowerCase().contains(
                          'object not found',
                        )))) {
              throw UndeliverableCommand(
                'Message was not sent because "$name" is no longer available. '
                'Attach the file again and resend.',
              );
            }
            rethrow;
          }
          log('[${_short(chat)}] could not take $name down: $e');
        }
        if (path != null && !keep) {
          if (removeAfter != null) {
            removeAfter.add('$user/$key');
          } else {
            // Left there, it is only the server's room spent.
            await bucket.remove(['$user/$key']).then((_) {}, onError: (_) {});
          }
        }
      }
      out.add(
        Given(
          path: path,
          name: name,
          mime: mime,
          size: size,
          key: keep ? key : null,
          shape: keep ? ChatFiles.shapeIn(f) : null,
        ),
      );
    }
    return out;
  }

  void _removeFetched(List<String> fetched) {
    if (fetched.isEmpty) return;
    unawaited(
      _guard(() async {
        final db = await _db;
        await db.storage.from(ChatFiles.bucket).remove(fetched);
      }),
    );
  }

  AgentSpec? _specOf(String agent) =>
      book.read().where((a) => a.id == agent).firstOrNull;

  /// The projects' files on this computer, two ways ([ProjectSync]).
  late final projects = ProjectSync(
    home: home,
    store: _SupabaseProjects(this),
    computer: name,
    log: log,
    linkedBefore: state.projectDirs,
  );

  bool _syncing = false;
  bool _syncAgain = false;

  /// One pass of [projects], one at a time; one asked for meanwhile runs
  /// after it. The chats here of a project whose info changed are started
  /// again with it once their turn is done, wherever it was changed.
  Future<void> _syncProjects() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        final changed = await projects.run();
        _watchProjects();
        for (final chat in {..._talks.keys, ..._live.keys}) {
          final ask = _talks[chat]?.ask ?? _live[chat]?.ask;
          if (changed.contains(ask?.row?['project_id'])) {
            unawaited(_guard(() => _retune(chat)));
          }
        }
      } while (_syncAgain);
    } finally {
      _syncing = false;
    }
  }

  /// Folders watched for a project's file edited, by path.
  final _projectWatches = <String, StreamSubscription<FileSystemEvent>>{};
  Timer? _settle;

  /// The projects' folder and each folder linked to them watched: an edit
  /// is saved to Caldo two seconds after the last write, so an editor's
  /// several writes are saved once.
  void _watchProjects() {
    final want = {
      projects.dir,
      for (final folders in projects.folders.values) ...folders,
    };
    for (final gone in _projectWatches.keys.toSet().difference(want)) {
      unawaited(_projectWatches.remove(gone)!.cancel());
    }
    for (final folder in want.difference(_projectWatches.keys.toSet())) {
      if (!Directory(folder).existsSync()) continue;
      _projectWatches[folder] = Directory(folder).watch().listen((event) {
        // An editor saves by writing a file aside and moving it over:
        // where it was moved to is the one that counts.
        final names = [
          event.path,
          if (event is FileSystemMoveEvent) ?event.destination,
        ].map((p) => p.split('/').last);
        final ours = names.any(
          (name) => folder == projects.dir
              ? name.endsWith('.md')
              : ProjectSync.names.contains(name),
        );
        if (!ours) return;
        _settle?.cancel();
        _settle = Timer(
          const Duration(seconds: 2),
          () => unawaited(_guard(_syncProjects)),
        );
      }, onError: (_) {});
    }
  }

  String _expand(String dir) => dir == '~'
      ? home
      : dir.startsWith('~/')
      ? '$home${dir.substring(1)}'
      : dir;

  // ---- Accounts ------------------------------------------------------------

  /// This worker's accounts as last read, by id.
  Map<String, LoginRow> _accounts = {};

  /// When each account's limits were last read here, and when who it is.
  final _limitsRead = <String, DateTime>{};
  final _statusRead = <String, DateTime>{};

  /// When each sign-in under way began here.
  final _signing = <String, DateTime>{};

  Timer? _tendTimer;
  bool _tending = false;
  bool _tendAgain = false;

  /// The accounts seen to again after [wait]: soon after a change, else
  /// every few seconds while a sign-in waits and every 20s otherwise.
  void _tendSoon(Duration wait) {
    _tendTimer?.cancel();
    _tendTimer = Timer(wait, () async {
      await _guard(_tendAccounts);
      _tendSoon(Duration(seconds: _signing.isNotEmpty ? 3 : 20));
    });
  }

  /// How often an account's limits are read without a turn: Claude's is
  /// one small request; Codex's starts its app server.
  static Duration _limitsEvery(String agent) => agent == 'claude'
      ? const Duration(minutes: 2)
      : const Duration(minutes: 5);

  /// The words a chat's program is started after to run under its account;
  /// none for the worker's own, or an account not here. Its folder is
  /// known by its id, so a chat taken up before the accounts are read
  /// still runs under its own.
  List<String> _envOf(ChatAsk ask) {
    final id = ask.account;
    if (id == null || _accounts[id]?.main == true) return const [];
    final agent = _accounts[id]?.agent ?? ask.agent;
    final folder = logins.folderOf(id);
    if (agent != ask.agent || !Directory(folder).existsSync()) return const [];
    logins.mirror(agent, folder);
    return AgentLogins.envOf(agent, folder);
  }

  /// Every account of this worker's seen to: its own login of each agent
  /// here said, sign-ins begun and followed, limits read, folders of
  /// accounts removed put away.
  Future<void> _tendAccounts() async {
    if (_tending) {
      _tendAgain = true;
      return;
    }
    _tending = true;
    try {
      do {
        _tendAgain = false;
        await _tendOnce();
      } while (_tendAgain);
    } finally {
      _tending = false;
    }
  }

  Future<void> _tendOnce() async {
    final db = await _db;
    List<Map<String, dynamic>> rows;
    try {
      rows = await db.from('agent_accounts').select().eq('worker_id', state.id);
    } on PostgrestException {
      // A server without the table yet: chats run under the worker's own.
      return;
    }
    final have = [for (final r in rows) LoginRow.fromJson(r)];
    for (final spec in book.read()) {
      if (spec.id != 'claude' && spec.id != 'codex') continue;
      if (have.any((a) => a.main && a.agent == spec.id)) continue;
      final status = await logins.status(spec.id, null);
      final made = await db
          .from('agent_accounts')
          .insert({
            'worker_id': state.id,
            'agent': spec.id,
            'main': true,
            'state': status.signedIn ? 'ready' : 'signed_out',
            'email': status.email,
            'plan': status.plan,
          })
          .select()
          .single();
      have.add(LoginRow.fromJson(made));
      _statusRead[made['id'] as String] = DateTime.now();
    }
    _accounts = {for (final a in have) a.id: a};
    for (final account in have) {
      await _guard(() => _tend(account));
    }
    // Removed in the app: its sign-in ended, its folder put away.
    for (final id in [..._signing.keys]) {
      if (_accounts.containsKey(id)) continue;
      _signing.remove(id);
      await tmux.kill(_loginOf(id));
      tmux.forget(_loginOf(id));
    }
    for (final id in logins.strays(_accounts.keys)) {
      log('account ${_short(id)} removed');
      await logins.remove(logins.folderOf(id));
    }
  }

  /// The terminal an account is signed in in.
  static String _loginOf(String account) => 'login-$account';

  Future<void> _tend(LoginRow a) async {
    switch (a.state) {
      case 'new':
        await _beginLogin(a);
      case 'signing_in':
        await _followLogin(a);
      // The worker's own may be signed into again on the computer.
      case 'ready' || 'signed_out' when a.state == 'ready' || a.main:
        final now = DateTime.now();
        final asked = _statusRead[a.id];
        if (asked == null || now.difference(asked).inMinutes >= 30) {
          _statusRead[a.id] = now;
          final status = await logins.status(a.agent, logins.placeOf(a));
          if (status.signedIn != (a.state == 'ready')) {
            await _account(a.id, {
              'state': status.signedIn ? 'ready' : 'signed_out',
              'email': status.email ?? a.email,
              'plan': status.plan ?? a.plan,
            });
            log(
              'account ${_short(a.id)} is ${status.signedIn ? 'signed in' : 'signed out'}',
            );
            return;
          }
          if (status.signedIn &&
              (status.email != a.email || status.plan != a.plan)) {
            await _account(a.id, {'email': status.email, 'plan': status.plan});
          }
        }
        if (a.state != 'ready') return;
        final read = _limitsRead[a.id];
        if (read == null || now.difference(read) >= _limitsEvery(a.agent)) {
          _limitsRead[a.id] = now;
          final limits = await logins.limits(a.agent, logins.placeOf(a));
          if (limits != null) await _keepLimits(a.id, limits);
        }
    }
  }

  /// A sign-in begun in a terminal of its own; the app is shown the page
  /// it prints once it does.
  Future<void> _beginLogin(LoginRow a) async {
    final folder = logins.placeOf(a);
    if (folder != null) logins.mirror(a.agent, folder);
    final name = _loginOf(a.id);
    await tmux.kill(name);
    tmux.forget(name);
    _signing[a.id] = DateTime.now();
    await _account(a.id, {
      'state': 'signing_in',
      'note': null,
      'login_url': null,
      'login_hint': null,
      'login_code': null,
    });
    try {
      // Wide, so the page's long address is never wrapped.
      await tmux.start(
        name,
        logins.loginArgv(a.agent, folder),
        cwd: home,
        cols: 500,
        rows: 40,
      );
    } catch (e) {
      _signing.remove(a.id);
      await _account(a.id, {'state': 'failed', 'note': '$e'});
      return;
    }
    log('account ${_short(a.id)}: signing in to ${a.agent}');
  }

  Future<void> _followLogin(LoginRow a) async {
    final name = _loginOf(a.id);
    final began = _signing[a.id];
    final pane = (await tmux.panes())[Tmux.nameOf(name)];
    if (began == null || pane == null) {
      // Begun by a worker before this one, whose terminal went with it.
      await _beginLogin(a);
      return;
    }
    final text = await tmux.text(name) ?? '';
    final shown = AgentLogins.loginScreen(a.agent, text);
    if (shown.url != null && shown.url != a.loginUrl) {
      await _account(a.id, {'login_url': shown.url, 'login_hint': shown.hint});
    }
    if (a.loginCode case final code?
        when code.trim().isNotEmpty && !pane.dead) {
      await _account(a.id, {'login_code': null});
      await tmux.line(name, code.trim());
      return;
    }
    final status = await (pane.dead || a.agent == 'codex'
        ? logins.status(a.agent, logins.placeOf(a))
        : Future.value((signedIn: false, email: null, plan: null)));
    if (status.signedIn && (pane.dead || a.agent == 'codex')) {
      _signing.remove(a.id);
      await tmux.kill(name);
      tmux.forget(name);
      _statusRead[a.id] = DateTime.now();
      _limitsRead.remove(a.id);
      await _account(a.id, {
        'state': 'ready',
        'email': status.email,
        'plan': status.plan,
        'note': null,
        'login_url': null,
        'login_hint': null,
      });
      log('account ${_short(a.id)}: signed in as ${status.email ?? '?'}');
      return;
    }
    final late = DateTime.now().difference(began) > const Duration(minutes: 20);
    if (pane.dead || late) {
      _signing.remove(a.id);
      await tmux.kill(name);
      tmux.forget(name);
      await _account(a.id, {
        'state': 'failed',
        'note': late
            ? 'The sign-in was not finished within 20 minutes.'
            : AgentLogins.lastWords(text),
        'login_url': null,
        'login_hint': null,
      });
    }
  }

  Future<void> _account(String id, Map<String, Object?> fields) async {
    final db = await _db;
    await db.from('agent_accounts').update(fields).eq('id', id);
  }

  /// [limits] kept as the account's, if they say anything new.
  Future<void> _keepLimits(String id, Map<String, Object?> limits) async {
    final had = _accounts[id]?.usage;
    String said(Map? m) => jsonEncode({...?m}..remove('limitsAt'));
    if (had != null &&
        said(had) == said(limits) &&
        DateTime.now().millisecondsSinceEpoch -
                ((had['limitsAt'] as num?) ?? 0) <
            const Duration(minutes: 10).inMilliseconds) {
      return;
    }
    await _account(id, {
      'usage': limits,
      'usage_at': DateTime.now().toUtc().toIso8601String(),
    });
    final a = _accounts[id];
    if (a != null) {
      _accounts[id] = LoginRow(
        id: a.id,
        agent: a.agent,
        main: a.main,
        state: a.state,
        created: a.created,
        email: a.email,
        plan: a.plan,
        usage: limits,
      );
    }
  }

  /// Limits a chat heard, the newest there are of its account's: kept as
  /// the account's a few seconds on, the last of several heard together.
  final _limitsHeard = <String, Map<String, Object?>>{};
  Timer? _keepingHeard;

  /// The account [ask] runs under: its own, else its agent's main one.
  String? _accountOf(ChatAsk ask) =>
      ask.account ??
      _accounts.values
          .where((a) => a.main && a.agent == ask.agent)
          .firstOrNull
          ?.id;

  /// When [ask]'s account's limits are lifted as last heard or read
  /// ([liftedOf]), for a turn refused without saying.
  DateTime? _liftedFor(ChatAsk ask, DateTime now) {
    final id = _accountOf(ask);
    if (id == null) return null;
    return liftedOf([
      ...?(_accounts[id]?.usage?['limits'] as List?),
      ...?(_limitsHeard[id]?['limits'] as List?),
    ], now);
  }

  static final _random = Random();

  /// A key for input the worker leaves itself, as the app makes them.
  String _newKey() => [
    for (var i = 0; i < 12; i++)
      'abcdefghijklmnopqrstuvwxyz0123456789'[_random.nextInt(36)],
  ].join();

  void _heardLimits(ChatAsk ask, Map<String, Object?> set) {
    final heard = set['limits'];
    if (heard is! List) return;
    final id = _accountOf(ask);
    if (id == null) return;
    final known =
        _limitsHeard[id]?['limits'] ?? _accounts[id]?.usage?['limits'];
    _limitsHeard[id] = {
      'limits': mergeAccountLimits(ask.agent, known, heard),
      'limitsAt': set['limitsAt'] ?? DateTime.now().millisecondsSinceEpoch,
      if (set['limited'] != null) 'limited': set['limited'],
    };
    _limitsRead[id] = DateTime.now();
    _keepingHeard ??= Timer(const Duration(seconds: 5), () {
      _keepingHeard = null;
      final heard = {..._limitsHeard};
      _limitsHeard.clear();
      for (final MapEntry(:key, :value) in heard.entries) {
        unawaited(_guard(() => _keepLimits(key, value)));
      }
    });
  }

  /// Starts [ask] in a terminal: fresh, or with Claude's [resume] taken up
  /// and [prompt] in place of the chat's own first message.
  Future<_Live?> _start(ChatAsk ask, {String? resume, String? prompt}) async {
    _know(ask);
    final place = await _placeOf(ask);
    if (place == null) return null;
    final (spec, dir, placed) = place;
    ask = await _withContext(placed);
    resume = resumable(spec, home, dir, resume);
    var first = prompt ?? (resume != null ? '' : ask.prompt);
    if (_saysFirst(ask, prompt, resume) && spec.prompt != 'none') {
      first = withFiles(first, await _fetch(ask.id, ask.files));
    }
    // A subchat begun in a terminal is told its parent's words first.
    if (prompt == null && resume == null && ask.parentId != null) {
      final (_, parent) = await _forkOf(ask, spec, dir);
      if (parent != null && spec.prompt != 'none') {
        first = withBefore(await _wordsOf(parent), first);
      }
    }
    final argv = boxedFor(ask, [
      ..._envOf(ask),
      ...launchOf(
        spec,
        ask,
        resume: resume,
        prompt: first,
        events: tmux.eventsOf(ask.id),
        given: tmux.givenOf(ask.id),
        promptFile: tmux.promptOf(ask.id),
      ),
    ]);
    final kept = state.chats[ask.id];
    final out = File(tmux.outOf(ask.id));
    final events = File(tmux.eventsOf(ask.id));
    final live = _Live(
      ask,
      spec,
      // What is already in the files is from before, and sent or lost.
      offset: out.existsSync() ? out.lengthSync() : 0,
      events: events.existsSync() ? events.lengthSync() : 0,
      seq: await _seqAfter(ask.id, kept),
      snap: kept?['snap'] ?? -1,
      lastSnap: kept?['last_snap'] ?? -1,
      line: _lineOf(ask.id),
    )..session = resume ?? ask.session;
    if (live.seq > 0) {
      // Taken up again in the same chat: the old screen is put by, so the
      // new program's first screen is not drawn over its last.
      live.pending.write('\x1b[0m\r\n\x1b[2m── started again ──\x1b[0m\r\n');
    }
    _live[ask.id] = live;
    _brisk();
    state.chats[ask.id] = live.kept;
    state.save();
    try {
      await tmux.start(ask.id, argv, cwd: dir, cols: ask.cols, rows: ask.rows);
    } catch (e) {
      _live.remove(ask.id);
      await remote.client.removeChannel(live.line);
      await _set(ask.id, 'failed', '$e');
      return null;
    }
    // Claude taken up with nothing to say waits for the user from the
    // start; it says nothing until a turn has begun.
    live.state = spec.isClaude && first.isEmpty ? 'idle' : 'running';
    await _set(ask.id, live.state, null);
    log('[${_short(ask.id)}] ${spec.label} in $dir');
    _name(ask, first);
    if (spec.prompt == 'type' && first.isNotEmpty) {
      live.typing = Future<void>.delayed(
        const Duration(milliseconds: 600),
      ).then((_) => tmux.line(ask.id, first));
    }
    return live;
  }

  /// An ended chat of this worker's started again: Claude takes up its own
  /// session; any other agent starts afresh in the same chat.
  Future<void> _restart(String chat, {BeginDelivery? begin}) async {
    final status = await _statusForCommand(chat);
    final db = await _db;
    final row = await db
        .from('chats')
        .select()
        .eq('id', chat)
        .eq('worker_id', state.id)
        .maybeSingle();
    if (row == null) {
      if (status != null) {
        throw const UndeliverableCommand(
          'The chat is no longer assigned here.',
        );
      }
      return;
    }
    final ask = ChatAsk.fromJson(row);
    if (status != null && status.mode != ask.mode) {
      throw const UndeliverableCommand(
        'The chat changed mode before starting.',
      );
    }
    if (ask.mode == 'chat') {
      if (status == null) await begin?.call();
      await _startTalk(
        ask,
        resume: ask.session,
        begin: status == null ? null : begin,
      );
      return;
    }
    await begin?.call();
    await _start(ask, resume: ask.agent == 'claude' ? ask.session : null);
  }

  Future<ScopedChatStatus?> _statusForCommand(String chat) async {
    try {
      return await scoped?.status(chat);
    } on ScopedWorkerFailure catch (error) {
      if (!error.permanent || scoped?.revoked == true) rethrow;
      throw UndeliverableCommand(error.message);
    }
  }

  /// [chat]'s settings changed in the app — its model, effort,
  /// permissions, plugins, skills or rules: its program is started again
  /// with them, carrying on its session. A chat's waits for the turn
  /// under way and then for the next message; a terminal is started again
  /// at once if idle, Claude's after its turn. A terminal with no session
  /// to carry on (a shell, a Codex begun there) keeps what it has until it
  /// is started again. Moved [from] another agent, a chat with no program
  /// is taken up as the new one at once, told what was said.
  Future<void> _retune(String chat, {String? from}) async {
    final db = await _db;
    final row = await db
        .from('chats')
        .select()
        .eq('id', chat)
        .eq('worker_id', state.id)
        .maybeSingle();
    if (row == null) return;
    final ask = await _withContext(ChatAsk.fromJson(row));
    final talker = _talks[chat];
    if (talker != null) {
      await talker.retune(ask);
      return;
    }
    final live = _live[chat];
    if (live == null) {
      if (from == null || from == ask.agent) return;
      final to = _specOf(ask.agent);
      if (to == null) return;
      final words = await _switched(chat, _specOf(from)?.label ?? from);
      log('[${_short(chat)}] moved from $from to ${to.label}');
      final afresh = ask.withRow({'session': null});
      if (ask.mode == 'chat') {
        final talker = await _startTalk(afresh, prompt: '');
        talker?.before = words;
      } else {
        await _start(afresh, prompt: to.prompt == 'none' ? '' : words ?? '');
      }
      return;
    }
    if (live.spec.id != ask.agent) {
      // Another agent: once Claude's turn is done, started afresh as it,
      // told what was said, as no session goes from one to the other.
      if (live.spec.isClaude && !_ready(live.state)) {
        live.retune = true;
        return;
      }
      final to = _specOf(ask.agent);
      if (to == null) return;
      if (_live[chat] != live) return;
      _live.remove(chat);
      await _putAway(chat, live);
      final words = await _switched(chat, live.spec.label);
      log('[${_short(chat)}] moved from ${live.spec.label} to ${to.label}');
      await _start(
        ask.withRow({'session': null}),
        prompt: to.prompt == 'none' ? '' : words ?? '',
      );
      return;
    }
    final session = live.session ?? ask.session;
    if (session == null || !(live.spec.isClaude || live.spec.id == 'codex')) {
      return;
    }
    if (live.spec.isClaude && !_ready(live.state)) {
      live.retune = true;
      return;
    }
    if (_live[chat] != live) return;
    _live.remove(chat);
    await _putAway(chat, live);
    log('[${_short(chat)}] started again with new settings');
    await _start(ask, resume: session, prompt: '');
  }

  /// Where [ask] is to run, and [ask] as it is once there, or null — the
  /// chat marked failed — if this computer has not got the agent or the
  /// folder. A chat of the app's own is run in its own folder, made here
  /// the first time ([Workspace]) and found again every time after.
  Future<(AgentSpec, String, ChatAsk)?> _placeOf(ChatAsk ask) async {
    final spec = _specOf(ask.agent);
    if (spec == null) {
      await _set(ask.id, 'failed', 'There is no ${ask.agent} on $name.');
      return null;
    }
    if (ask.ownFolder) {
      final Workspace made;
      try {
        made = await Workspace.make(home, ask.id, [
          for (final s in ask.sources) _expand(s),
        ]);
      } on FileSystemException catch (e) {
        await _set(ask.id, 'failed', '${e.message} on $name.');
        return null;
      } catch (e) {
        await _set(ask.id, 'failed', '$e');
        return null;
      }
      if (jsonEncode(made.toJson()) != jsonEncode(ask.workspace?.toJson())) {
        // Written down, so the app shows where it is, and the next start
        // finds the same folders.
        final db = await _db;
        await db
            .from('chats')
            .update({'workspace': made.toJson(), 'dir': made.cwd})
            .eq('id', ask.id);
        log('[${_short(ask.id)}] its own folder: ${made.root}');
      }
      return (spec, made.cwd, ask.placed(made));
    }
    if (ask.parentId != null && ask.dir == null) {
      final borrowed = await _borrow(ask);
      if (borrowed == null) return null;
      ask = borrowed;
    }
    final dir = _expand(ask.dir ?? home);
    if (!Directory(dir).existsSync()) {
      await _set(ask.id, 'failed', 'There is no folder $dir on $name.');
      return null;
    }
    return (spec, dir, ask);
  }

  /// [ask] with its context as it stands now ([contextText]): its
  /// project's info read afresh, as every chat in a project shares it —
  /// the copy it began with only if the project is gone — the context
  /// of each chat it is part of, outermost first, since a subchat has all
  /// its parent has, and what the user allowed agents to do unasked.
  Future<ChatAsk> _withContext(ChatAsk ask) async {
    final row = ask.row;
    if (row == null) return ask;
    final db = await _db;
    final fields = <String, Object?>{};
    if (row['project_id'] case final String id) {
      try {
        final project = await db
            .from('agent_projects')
            // All of it: a server from before has no `instructions`.
            .select()
            .eq('id', id)
            .maybeSingle();
        if (project != null) {
          final name = '${project['name'] ?? ''}'.trim();
          final words = '${project['context'] ?? ''}'.trim();
          fields['project'] = {
            ...?(row['project'] as Map?),
            'name': name,
            'instructions': '${project['instructions'] ?? ''}'.trim(),
            // Where it is kept on this computer, for the agent to edit.
            'file': projects.fileOf(id),
            'context': [
              if (words.isNotEmpty) {'name': name, 'body': words},
            ],
          };
        }
      } catch (e) {
        log('[${_short(ask.id)}] its project not read: $e');
      }
    }
    final parents = <Map<String, Object?>>[];
    final seen = {ask.id};
    var parent = ask.parentId;
    while (parent != null && seen.add(parent) && parents.length < 20) {
      final Map<String, dynamic>? up;
      try {
        up = await db
            .from('chats')
            // All of it: a server from before has no `notes`.
            .select()
            .eq('id', parent)
            .maybeSingle();
      } catch (e) {
        // A server without `chats.context` yet: no parents' words.
        log('[${_short(ask.id)}] its parents not read: $e');
        break;
      }
      if (up == null) break;
      parents.insert(0, {
        'id': up['id'],
        'title': up['title'],
        'context': up['context'],
        'notes': up['notes'],
      });
      parent = up['parent_id'] as String?;
    }
    if (parents.isNotEmpty) fields['parents'] = parents;
    try {
      // In one order, so a list unchanged is not taken for a change.
      final allows = await db
          .from('agent_allows')
          .select('rule')
          .order('created_at')
          .order('rule');
      fields['allow'] = [for (final a in allows) '${a['rule']}'];
    } catch (e) {
      // A server without the table yet: allowed nothing more.
      log('[${_short(ask.id)}] its allowed commands not read: $e');
    }
    // Its roles as they are now: their rules after its own, their
    // permission sets with its own. Their subscriptions are its rows in
    // `chat_subscriptions`, written by the server.
    final sets = [
      for (final id in row['allow_sets'] as List? ?? const []) '$id',
    ];
    final roles = [for (final id in row['roles'] as List? ?? const []) '$id'];
    if (roles.isNotEmpty) {
      try {
        final given = await db
            .from('agent_roles')
            .select('rules, allow_sets')
            .inFilter('id', roles)
            .order('name')
            .order('id');
        final ids = <String>{
          for (final r in given)
            for (final id in r['rules'] as List? ?? const []) '$id',
        };
        for (final r in given) {
          for (final id in r['allow_sets'] as List? ?? const []) {
            if (!sets.contains('$id')) sets.add('$id');
          }
        }
        if (ids.isNotEmpty) {
          final words = await db
              .from('agent_rules')
              .select('name, body')
              .inFilter('id', ids.toList())
              .order('name')
              .order('id');
          fields['rules'] = withRoleRules(row['rules'], words);
        }
      } catch (e) {
        log('[${_short(ask.id)}] its roles not read: $e');
      }
    }
    // Its permission sets as they are now, after what every chat has:
    // a rule added to a set reaches it at its next start.
    if (sets.isNotEmpty) {
      try {
        final rows = await db
            .from('agent_allow_sets')
            .select('rules')
            .inFilter('id', sets)
            .order('name')
            .order('id');
        fields['allow'] = {
          ...?(fields['allow'] as List<String>?),
          for (final r in rows)
            for (final rule in r['rules'] as List? ?? const []) '$rule',
        }.toList();
      } catch (e) {
        log('[${_short(ask.id)}] its permission sets not read: $e');
      }
    }
    return fields.isEmpty ? ask : ask.withRow(fields);
  }

  /// [ask] with its context read again ([_withContext]) — its own
  /// instructions and notes from its row too — for a program started
  /// again in a chat already under way; as it was if that can't be read.
  Future<ChatAsk> _afresh(ChatAsk ask, {bool checkAssignment = false}) async {
    try {
      final row = await (await _db)
          .from('chats')
          .select()
          .eq('id', ask.id)
          .maybeSingle();
      if (checkAssignment) {
        if (row == null || row['worker_id'] != state.id) {
          throw const UndeliverableCommand(
            'The chat is no longer assigned here.',
          );
        }
        if (row['mode'] != ask.mode) {
          throw const UndeliverableCommand(
            'The chat changed mode before starting.',
          );
        }
      }
      if (row == null) return ask;
      return await _withContext(
        ask.withRow({'context': row['context'], 'notes': row['notes']}),
      );
    } catch (e) {
      if (checkAssignment) rethrow;
      log('[${_short(ask.id)}] its context not read again: $e');
      return ask;
    }
  }

  /// Subchat [ask] placed in the folder of the chat it is part of, the
  /// first time it starts: the same folders, so it carries on the same
  /// work — and Claude finds its parent's session, kept by the folder it
  /// began in. Written down, so it is found again. A parent not started
  /// yet has its folder made here for both. Null, the chat failed, if the
  /// parent is gone or its folder can't be made.
  Future<ChatAsk?> _borrow(ChatAsk ask) async {
    final db = await _db;
    final row = await db
        .from('chats')
        .select()
        .eq('id', ask.parentId!)
        .maybeSingle();
    if (row == null) {
      await _set(ask.id, 'failed', 'The chat it is part of is gone.');
      return null;
    }
    final parent = ChatAsk.fromJson(row);
    var made = parent.workspace;
    if (made == null && parent.ownFolder) {
      try {
        made = await Workspace.make(home, parent.id, [
          for (final s in parent.sources) _expand(s),
        ]);
      } on FileSystemException catch (e) {
        await _set(ask.id, 'failed', '${e.message} on $name.');
        return null;
      } catch (e) {
        await _set(ask.id, 'failed', '$e');
        return null;
      }
      await db
          .from('chats')
          .update({'workspace': made.toJson(), 'dir': made.cwd})
          .eq('id', parent.id);
    }
    final fields = {
      'workspace': ?made?.toJson(),
      'dir': made?.cwd ?? parent.dir ?? '~',
    };
    await db.from('chats').update(fields).eq('id', ask.id);
    log('[${_short(ask.id)}] in the folder of ${_short(parent.id)}');
    return ask.withRow(fields);
  }

  /// What subchat [ask] begins from, on its first start in [dir]: its
  /// parent's session, if [spec] can carry that on — the same agent, a
  /// session spoken in — else null, with the parent's row to tell it the
  /// words said there instead.
  Future<(String?, Map<String, dynamic>?)> _forkOf(
    ChatAsk ask,
    AgentSpec spec,
    String dir,
  ) async {
    final db = await _db;
    final row = await db
        .from('chats')
        .select()
        .eq('id', ask.parentId!)
        .maybeSingle();
    if (row == null) return (null, null);
    final session = row['agent'] == ask.agent
        ? resumable(spec, home, dir, row['session'] as String?)
        : null;
    return (session, row);
  }

  /// What a subchat not begun from its parent's session is told of it
  /// ([parentWords]): the parent's messages and answers, the latest last.
  Future<String> _wordsOf(Map<String, dynamic> parent) async {
    final db = await _db;
    final items = await db
        .from('chat_items')
        .select('kind, body')
        .eq('chat_id', parent['id'] as String)
        .inFilter('kind', ['user', 'text'])
        .order('seq', ascending: false)
        .limit(400);
    return parentWords(parent, items.reversed.toList());
  }

  /// [chat] moved in the app from agent [was] to another: its session,
  /// [was]'s, forgotten, and what the new agent is told of what was said
  /// ([switchWords]), or null if nothing was.
  Future<String?> _switched(String chat, String was) async {
    final db = await _db;
    await db.from('chats').update({'session': null}).eq('id', chat);
    final items = await db
        .from('chat_items')
        .select('kind, body')
        .eq('chat_id', chat)
        .inFilter('kind', ['user', 'text'])
        .order('seq', ascending: false)
        .limit(400);
    return switchWords(was, items.reversed.toList());
  }

  /// Whether [ask] is begun now with its own first message, and so with
  /// the files said with it: never again once it has a session, as they
  /// are taken off the server the first time.
  static bool _saysFirst(ChatAsk ask, String? prompt, String? resume) =>
      prompt == null &&
      resume == null &&
      ask.session == null &&
      ask.files.isNotEmpty;

  /// Starts [ask] spoken to in messages ([Talk]): fresh, or carrying on
  /// [resume], with [prompt] — else the chat's own first message — said
  /// once it is up.
  Future<_Talker?> _startTalk(
    ChatAsk ask, {
    String? resume,
    String? prompt,
    BeginDelivery? begin,
    ScopedChatStatus? checkedStatus,
  }) async {
    _know(ask);
    final place = await _placeOf(ask);
    if (place == null) return null;
    final (spec, dir, placed) = place;
    ask = await _withContext(placed);
    final talker = _talks[ask.id] = await _Talker.make(
      this,
      ask,
      spec,
      session: resume,
      dir: dir,
    );
    // A subchat's first start: begun from its parent's session where its
    // agent can carry that on, else told its parent's words with its
    // first message.
    Map<String, dynamic>? parent;
    if (resume == null && ask.session == null && ask.parentId != null) {
      final (fork, row) = await _forkOf(ask, spec, dir);
      talker.fork = fork;
      parent = row;
    }
    try {
      await talker.wake(begin: begin, checkedStatus: checkedStatus);
    } catch (e) {
      _talks.remove(ask.id);
      await talker.close();
      if (begin != null) rethrow;
      await _set(
        ask.id,
        'failed',
        e is UndeliverableCommand ? e.message : '$e',
      );
      return null;
    }
    if (parent != null) {
      final title = chatTitleFromRow(parent);
      final named = title.isEmpty ? 'its parent chat' : 'chat “$title”';
      if (talker.forked) {
        talker.item('p${DateTime.now().millisecondsSinceEpoch}', 'note', {
          'text': 'Begun from $named, knowing what was said there.',
        });
      } else {
        talker.before = await _wordsOf(parent);
        talker.item('p${DateTime.now().millisecondsSinceEpoch}', 'note', {
          'text': 'Begun from $named, told what was said there.',
        });
      }
    }
    final first = prompt ?? (resume != null ? '' : ask.prompt);
    final files = _saysFirst(ask, prompt, resume)
        ? await _fetch(ask.id, ask.files, retainPictures: true)
        : const <Given>[];
    log('[${_short(ask.id)}] ${spec.label} in $dir (chat)');
    if (first.isNotEmpty || files.isNotEmpty) {
      if (!_keepsFirstMessage(ask)) _name(ask, first);
      // By the id the app shows it under while the chat is not begun, so
      // its item takes that one's place.
      await talker.say(
        first,
        files: files,
        id: prompt == null && resume == null && ask.session == null
            ? 'u${Wire.openingKey}'
            : null,
      );
    } else {
      await _set(ask.id, 'idle', null);
    }
    return talker;
  }

  /// A chat moved between its chat and its terminal: one program at a
  /// time has its session. Into the terminal, Claude or Codex is taken up
  /// there in its own screen; back, what was said there is read from the
  /// session's transcript into the chat.
  Future<void> _move(String chat, String to) async {
    final db = await _db;
    final row = await db
        .from('chats')
        .select()
        .eq('id', chat)
        .eq('worker_id', state.id)
        .maybeSingle();
    if (row == null) return;
    final ask = ChatAsk.fromJson(row);
    if (to == 'terminal') {
      final talker = _talks.remove(chat);
      if (talker == null) return;
      await talker.close();
      state.marks[chat] = DateTime.now().millisecondsSinceEpoch;
      state.save();
      await db.from('chats').update({'mode': 'terminal'}).eq('id', chat);
      await _start(ask, resume: talker.session, prompt: '');
      return;
    }
    if (to != 'chat' || _talks.containsKey(chat)) return;
    final live = _live.remove(chat);
    var session = ask.session;
    if (live != null) {
      session = live.session ?? session;
      await _putAway(chat, live);
    }
    await db
        .from('chats')
        .update({'mode': 'chat', 'session': session})
        .eq('id', chat);
    final place = await _placeOf(ask);
    if (place == null) return;
    final (spec, dir, placed) = place;
    final talker = _talks[chat] = await _Talker.make(
      this,
      placed,
      spec,
      session: session,
      dir: dir,
    );
    final since = state.marks.remove(chat);
    state.save();
    if (since != null && session != null) talker.readBack(since);
    try {
      await talker.wake();
      await _set(chat, 'idle', null);
    } catch (e) {
      await _set(chat, 'idle', '$e');
    }
  }

  /// The seq [chat]'s next piece goes up as: past what was [kept] here and
  /// past what the server has — a worker ended hard last saved its seq up
  /// to a second before it sent more, and every piece after went up as one
  /// the server already had, and was refused.
  Future<int> _seqAfter(String chat, Map<String, int>? kept) async =>
      max(kept?['seq'] ?? 0, await _nextSeq(chat));

  static int _lengthOf(String path) {
    final file = File(path);
    return file.existsSync() ? file.lengthSync() : 0;
  }

  Future<int> _nextSeq(String chat) async {
    final db = await _db;
    final last = await db
        .from('chat_out')
        .select('seq')
        .eq('chat_id', chat)
        .order('seq', ascending: false)
        .limit(1);
    return last.isEmpty ? 0 : (last.first['seq'] as int) + 1;
  }

  /// The chats named while this worker runs, or being named: each once.
  final _named = <String>{};

  static bool _keepsFirstMessage(ChatAsk ask) =>
      ask.row?.containsKey('first_message_excerpt') ?? false;

  /// [ask] named from [said], the first thing it was told, as Claude's own
  /// app names its chats — unless it has a title, is a shell (a command
  /// says nothing of what the chat is for), or there is no Claude here to
  /// name it. The title goes in only while the chat still has none.
  void _name(ChatAsk ask, String said) {
    final text = said.trim();
    if (ask.title.isNotEmpty || ask.agent == 'shell') return;
    if (_named.contains(ask.id)) return;
    // A command to Claude's terminal, `/model` say: the next line may say.
    if (text.isEmpty || text.startsWith('/')) return;
    // Read once a chat: the book reads Claude's plugins and skills anew.
    final claude = _specOf('claude');
    _named.add(ask.id);
    if (claude == null) return;
    unawaited(
      _guard(() async {
        final title = await nameChat(
          text,
          command: '${claude.command.first}',
          language: ask.language,
        );
        if (title == null) return;
        final db = await _db;
        var update = db
            .from('chats')
            .update({'title': title})
            .eq('id', ask.id)
            .eq('title', '');
        if (_keepsFirstMessage(ask)) {
          update = update.isFilter('first_message_excerpt', null);
        }
        await update;
      }),
    );
  }

  /// Whether a chat in [state] waits for the user's word: `idle` before it
  /// has done anything, `finished` once a turn has ended, `your_turn` once
  /// one has ended waiting for input, `limited`
  /// once the account's limit refused one — told apart so the app can say
  /// what became of a chat, all taking a message alike.
  static bool _ready(Object? state) =>
      state == 'idle' ||
      state == 'finished' ||
      state == 'your_turn' ||
      state == 'limited';

  /// Where a chat stands once a turn has ended with [said].
  static String _ended(String said) =>
      asksBack(said) ? 'your_turn' : 'finished';

  Future<void> _set(
    String chat,
    String to,
    String? note, {
    String? said,
    String? recoveredFrom,
  }) {
    notices.stands(chat, to, note: note, said: said);
    if (recoveredFrom != null) {
      return _setRecovered(chat, recoveredFrom, to, note);
    }
    return _setRow(chat, to, note);
  }

  /// Losing a process can change what the chat can do, but it does not
  /// make the chat more recent in the list.
  Future<void> _setRecovered(
    String chat,
    String before,
    String to,
    String? note,
  ) async {
    final db = await _db;
    final bool changed;
    try {
      changed = await db.rpc<bool>(
        'recover_chat',
        params: {
          'chat': chat,
          'worker': state.id,
          'before_state': before,
          'next_state': to,
          'reason': note,
        },
      );
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202') rethrow;
      // An older server still needs to release the interrupted chat.
      final rows = await db
          .from('chats')
          .update({'state': to, 'note': note})
          .eq('id', chat)
          .eq('worker_id', state.id)
          .eq('state', before)
          .select('id');
      if (rows.isNotEmpty) _follow(chat, to, note);
      return;
    }
    if (changed) _follow(chat, to, note);
  }

  Future<void> _setRow(String chat, String to, String? note) async {
    final db = await _db;
    await db.from('chats').update({'state': to, 'note': note}).eq('id', chat);
    _follow(chat, to, note);
  }

  // ---- The tasks chats were sent from ---------------------------------

  /// Each chat's task, by chat id, for those sent from one.
  final Map<String, String> _taskOf = {};

  /// The watcher's errands: it writes their answers itself ([Watcher]),
  /// so only where they stand on the way is said here.
  final Set<String> _errands = {};

  /// The chats whose answer is in their task's notes already: only a
  /// task's first answer goes there; what is said after is in the chat.
  final Set<String> _answered = {};

  /// What was last said of each chat's task, so a state said again is not
  /// written again.
  final Map<String, String> _toldTask = {};

  void _know(ChatAsk ask) {
    if (ask.taskUuid case final task?) _taskOf[ask.id] = task;
  }

  /// [chat] standing at [to], said of its task.
  void _follow(String chat, String to, String? note) {
    final stand = AgentState.ofChat(to);
    if (stand == null) return;
    // A failed errand is the watcher's to tell, with its reason.
    if (stand == AgentState.failed && _errands.contains(chat)) return;
    // Exited after answering: the answer stands.
    if (stand == AgentState.failed && _toldTask[chat] == AgentState.review) {
      return;
    }
    _tellTask(
      chat,
      stand,
      note: stand == AgentState.failed
          ? 'Not done: ${note ?? 'it stopped.'}'
          : null,
    );
  }

  /// A turn of [chat]'s done: its task is to be looked over, with the
  /// first answer in its notes; or, failed, says so — unless it had
  /// answered already, an ending that says nothing of the answer.
  void _turnDone(
    String chat,
    String answer,
    String who, {
    bool failed = false,
  }) {
    if (_errands.contains(chat)) return;
    if (failed) {
      if (_toldTask[chat] == AgentState.review || answer.trim().isEmpty) {
        return;
      }
      _tellTask(chat, AgentState.failed, note: answer, who: who);
      return;
    }
    final first = _answered.add(chat);
    _tellTask(
      chat,
      AgentState.review,
      note: first
          ? _cut(answer.trim().isEmpty ? '(Nothing said.)' : answer)
          : null,
      who: who,
    );
  }

  void _tellTask(String chat, String stand, {String? note, String? who}) {
    final task = _taskOf[chat];
    if (task == null || caldo == null) return;
    final user = remote.userId;
    if (user == null) return;
    final owner = jsonEncode([remote.server, user]);
    if (_toldTask[chat] == stand && note == null) return;
    _toldTask[chat] = stand;
    state.taskReports.add(
      TaskReport(
        id: WorkerState._uuid(),
        owner: owner,
        chat: chat,
        task: task,
        state: stand,
        note: note?.replaceAll('\u0000', ''),
        who: who ?? 'Agent',
        at: DateTime.now(),
      ),
    );
    try {
      state.save(flush: true);
    } catch (error) {
      // If the disk is temporarily unavailable, keep the in-memory report
      // and try saving again before it is sent.
      log('Could not checkpoint task report: $error');
    }
    _wakeLook();
  }

  @visibleForTesting
  Future<void> sendTaskReportsForTest() => _sendTaskReports();

  Future<void> _sendTaskReports() async {
    if (state.taskReports.isEmpty) return;
    final db = await _db;
    final owner = jsonEncode([remote.server, remote.userId]);
    state.save(flush: true);
    for (final report in state.taskReports.toList()) {
      if (report.owner != owner) continue;
      await _sendTaskReport(db, report);
      state.taskReports.remove(report);
      state.save(flush: true);
    }
  }

  Future<void> _sendTaskReport(SupabaseClient db, TaskReport report) async {
    final note = report.note?.trim();
    try {
      final handled = await db.rpc<bool>(
        'report_task_chat',
        params: {
          'p_chat': report.chat,
          'p_worker': state.id,
          'p_report': report.id,
          'p_state': report.state,
          'p_note': note == null || note.isEmpty
              ? null
              : '${agentLine(report.who, report.at)}\n$note',
        },
      );
      if (!handled) {
        throw StateError('The server did not settle the task report.');
      }
      return;
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202') rethrow;
    }
    // Servers without the report RPC still use task sync for write-back.
    await caldo?.agentSays(
      report.task,
      state: report.state,
      note: note,
      who: report.who,
    );
  }

  /// Most of an answer a task's notes take; the rest is in its chat.
  static String _cut(String text) => text.length <= 6000
      ? text
      : '${text.substring(0, 6000)}…\n(The rest is in its chat.)';

  /// The user's phones told of a chat waiting on them.
  late final notices = Notices(
    tell: (chat, kind, text) => unawaited(
      _guard(() async {
        final db = await _db;
        var words = text;
        if (words.isEmpty && kind == 'waiting') {
          // A terminal's turn may end without its words: the chat's last.
          final last = await db
              .from('chat_items')
              .select('body')
              .eq('chat_id', chat)
              .eq('kind', 'text')
              .order('seq', ascending: false)
              .limit(1);
          final body = last.firstOrNull?['body'];
          if (body is Map) words = '${body['text'] ?? ''}';
        }
        await db.functions.invoke(
          'push',
          body: {'chat': chat, 'kind': kind, 'text': clip(words.trim(), 1000)},
        );
      }),
    ),
  );

  /// Reads on in every chat's files, and sends what has come if it is time.
  /// Reads of the terminals in a row that found nothing new in any.
  int _pumpQuiet = 0;
  Timer? _pumping;

  /// The terminals read every 50ms while any writes, four times a second
  /// once all have been quiet a second: twenty looks a second at every
  /// terminal's files, for hours, held up the one thread that also sends
  /// everything else. Input for a chat has them read briskly again
  /// ([_brisk]), so what is typed is echoed at once.
  void _pumpSoon() {
    _pumping?.cancel();
    _pumping = Timer(Duration(milliseconds: _pumpQuiet < 20 ? 50 : 250), () {
      _pumpQuiet = _pump() ? 0 : _pumpQuiet + 1;
      _pumpSoon();
    });
  }

  void _brisk() {
    if (_pumpQuiet == 0) return;
    _pumpQuiet = 0;
    _pumpSoon();
  }

  /// Whether any terminal had something to read or to send.
  bool _pump() {
    final now = DateTime.now();
    var busy = false;
    for (final MapEntry(key: chat, value: live) in _live.entries.toList()) {
      if (_readOut(chat, live)) {
        live.wroteAt = now;
        busy = true;
        _castOut(live);
      }
      if (live.pending.isNotEmpty) busy = true;
      _readEvents(chat, live);
      if (!live.sending &&
          live.pending.isNotEmpty &&
          now.difference(live.sentAt) >= _gap) {
        unawaited(_guard(() => _send(chat, live)));
      }
    }
    return busy;
  }

  bool _readOut(String chat, _Live live) {
    final file = File(tmux.outOf(chat));
    if (!file.existsSync()) return false;
    final length = file.lengthSync();
    if (length <= live.offset) return false;
    final raf = file.openSync();
    try {
      raf.setPositionSync(live.offset);
      // At most a megabyte a read; the rest the next time round.
      final bytes = raf.readSync(min(length - live.offset, 1 << 20));
      live.offset += bytes.length;
      live.decoder.add(bytes);
    } finally {
      raf.closeSync();
    }
    return true;
  }

  /// What has been read since the last piece, broadcast at once: a row
  /// goes up a few times a second at most, and is heard through Postgres
  /// changes a quarter of a second or so later; a broadcast is heard in a
  /// few milliseconds. The rows stay the record, and fill any gap.
  void _castOut(_Live live) {
    final text = live.pending.toString();
    final from = max(live.cast, live.at);
    final to = live.at + text.length;
    if (to <= from) return;
    live.cast = to;
    final piece = text.substring(from - live.at);
    // Too big for a broadcast: its row brings it.
    if (piece.length > 100000) return;
    unawaited(
      live.line
          .sendBroadcastMessage(
            event: 'out',
            payload: {
              'life': live.life,
              'seq': live.seq,
              'start': live.at,
              'at': from,
              'data': piece,
            },
          )
          .then((_) {}, onError: (Object _) {}),
    );
  }

  /// Claude's hooks, one line each: its session, a turn begun or done, a
  /// question for whoever is at the keys.
  void _readEvents(String chat, _Live live) {
    final file = File(tmux.eventsOf(chat));
    if (!file.existsSync()) return;
    final length = file.lengthSync();
    if (length <= live.events) return;
    final raf = file.openSync();
    final String text;
    try {
      raf.setPositionSync(live.events);
      text = utf8.decode(
        raf.readSync(length - live.events),
        allowMalformed: true,
      );
    } finally {
      raf.closeSync();
    }
    // A line not yet ended is read again whole next time.
    final end = text.lastIndexOf('\n');
    if (end < 0) return;
    live.events += utf8.encode(text.substring(0, end + 1)).length;
    for (final line in LineSplitter.split(text.substring(0, end))) {
      if (line.trim().isEmpty) continue;
      try {
        _event(chat, live, jsonDecode(line) as Map);
      } on FormatException {
        // A hook's line cut by a crash: nothing to go on.
      }
    }
  }

  void _event(String chat, _Live live, Map event) {
    String? to;
    String? note;
    if (event['hook_event_name'] == 'PostToolUse') {
      final input = event['tool_input'] as Map? ?? const {};
      final response = event['tool_response'];
      _notePulls(
        chat,
        '${event['tool_name'] ?? ''}',
        '${input['command'] ?? ''}',
        response is Map
            ? '${response['stdout'] ?? ''}\n${response['stderr'] ?? ''}'
            : '$response',
      );
    }
    switch (event['hook_event_name']) {
      case 'SessionStart':
        final session = event['session_id'] as String?;
        if (session != null && session != live.session) {
          live.session = session;
          unawaited(
            _guard(
              () async => (await _db)
                  .from('chats')
                  .update({'session': session})
                  .eq('id', chat),
            ),
          );
        }
      case 'UserPromptSubmit':
        to = 'running';
      case 'PostToolUse' when live.state == 'asking':
        to = 'running';
      case 'Notification':
        to = 'asking';
        note = event['message'] as String?;
      case 'Stop':
        to = _ended(event['last_assistant_message'] as String? ?? '');
        _turnDone(
          chat,
          event['last_assistant_message'] as String? ?? '',
          live.spec.label,
        );
        final turn = live.turn;
        if (turn != null && !turn.isCompleted) {
          turn.complete((
            answered: true,
            text: event['last_assistant_message'] as String? ?? '',
          ));
        }
    }
    if (to != null && (to != live.state || note != null)) {
      live.state = to;
      final said = event['last_assistant_message'] as String?;
      unawaited(_guard(() => _set(chat, to!, note, said: said)));
    }
    if (_ready(to) && live.retune) {
      live.retune = false;
      unawaited(_guard(() => _retune(chat)));
    }
  }

  Future<void> _send(String chat, _Live live) =>
      _alone(live, () => _flush(chat, live, all: false));

  /// Runs [body] with nothing else sending for [live]: two pieces sent at
  /// once would both go up as the same seq.
  Future<void> _alone(_Live live, Future<void> Function() body) async {
    while (live.sending) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    live.sending = true;
    try {
      await body();
    } finally {
      live.sending = false;
    }
  }

  /// Sends what is pending, as one piece, or with [all] until nothing is.
  Future<void> _flush(String chat, _Live live, {bool all = true}) async {
    while (live.pending.isNotEmpty) {
      final data = live.pending.toString();
      final db = await _db;
      await db.from('chat_out').insert({
        'chat_id': chat,
        'seq': live.seq,
        'data': data,
      });
      // Only what was sent: more may have been read meanwhile.
      final rest = live.pending.toString().substring(data.length);
      live.pending
        ..clear()
        ..write(rest);
      live.at += data.length;
      live.seq++;
      live.sinceSnap++;
      live.sentAt = DateTime.now();
      state.chats[chat] = live.kept;
      if (!all) break;
    }
  }

  /// Once a second: chats whose program ended, snapshots due, and how far
  /// each chat's program has been read.
  Future<void> _check() async {
    var read = false;
    final now = DateTime.now();
    for (final MapEntry(key: chat, value: talker) in _talks.entries) {
      final offset = talker.talk?.offset;
      if (offset != null && state.talks[chat] != offset) {
        state.talks[chat] = offset;
        read = true;
        talker.lastActivity = now;
      }
      talker._resumeDeferred();
      talker.retireIfIdle(now);
    }
    if (read && _live.isEmpty) state.save();
    if (_live.isEmpty) return;
    final panes = await tmux.panes();
    var changed = false;
    for (final MapEntry(key: chat, value: live) in _live.entries.toList()) {
      final pane = panes[Tmux.nameOf(chat)];
      if (pane == null || pane.dead) {
        await _end(chat, live, pane?.status);
        changed = true;
        continue;
      }
      final quiet = DateTime.now().difference(live.wroteAt).inSeconds >= 1;
      if (live.sinceSnap >= _snapEvery && quiet && !live.sending) {
        await _snapshot(chat, live);
        changed = true;
      }
    }
    if (changed || _live.isNotEmpty) state.save();
  }

  /// The screen as it stands, so the app can start from here; and what came
  /// before the snapshot ahead of it let go.
  Future<void> _snapshot(String chat, _Live live) => _alone(live, () async {
    _readOut(chat, live);
    await _flush(chat, live);
    await _snap(chat, live);
  });

  Future<void> _snap(String chat, _Live live) async {
    final shot = await tmux.snapshot(chat);
    if (shot == null) return;
    final db = await _db;
    await db.from('chat_out').insert({
      'chat_id': chat,
      'seq': live.seq,
      'data': shot,
      'snap': true,
    });
    final before = live.snap;
    live
      ..lastSnap = before
      ..snap = live.seq
      ..seq = live.seq + 1
      ..sinceSnap = 0;
    if (before >= 0) {
      await db.from('chat_out').delete().eq('chat_id', chat).lt('seq', before);
    }
  }

  /// A chat whose program has ended: the last of it sent, its terminal put
  /// away.
  Future<void> _end(
    String chat,
    _Live live,
    int? status, {
    String? recoveredFrom,
  }) async {
    // Once: the check each second may find it ended while it is ended here.
    if (_live[chat] != live) return;
    _live.remove(chat);
    await _putAway(chat, live);
    final failed = status != null && status != 0;
    await _set(
      chat,
      failed ? 'failed' : 'ended',
      failed ? '${live.spec.label} exited with $status.' : null,
      recoveredFrom: recoveredFrom,
    );
    final turn = live.turn;
    if (turn != null && !turn.isCompleted) {
      turn.complete((answered: false, text: ''));
    }
    log('[${_short(chat)}] ended${failed ? ' ($status)' : ''}');
  }

  /// A terminal done with, already out of [_live]: the last of it sent, its
  /// tmux session and files put away.
  Future<void> _putAway(String chat, _Live live) async {
    _readOut(chat, live);
    _readEvents(chat, live);
    live.decoder.close();
    await _alone(live, () => _flush(chat, live));
    await remote.client.removeChannel(live.line);
    await tmux.kill(chat);
    tmux.forget(chat);
    state.chats.remove(chat);
    state.save();
  }

  /// The folders of chats deleted while this worker was away, deleted.
  Future<void> _sweep() async {
    final made = Workspace.made(home);
    if (made.isEmpty) return;
    final db = await _db;
    final rows = await db.from('chats').select('id').inFilter('id', made);
    final there = {for (final r in rows) r['id'] as String};
    for (final chat in made) {
      if (there.contains(chat)) continue;
      await Workspace.remove(home, chat);
      log('[${_short(chat)}] its folder removed, the chat deleted');
    }
  }

  // ---- A project's files --------------------------------------------------

  /// The asks being answered, so one heard twice is answered once.
  final Set<String> _answering = {};

  /// The asks left from before, the app long done waiting, put away.
  Future<void> _sweepAsks() async {
    final db = await _db;
    final since = DateTime.now().toUtc().subtract(const Duration(minutes: 1));
    await db
        .from('agent_context_asks')
        .delete()
        .eq('worker_id', state.id)
        .lt('created_at', since.toIso8601String());
  }

  /// The asks realtime didn't bring, answered: looked for at each look,
  /// well within the app's wait.
  Future<void> _answerWaiting() async {
    final db = await _db;
    final rows = await db
        .from('agent_context_asks')
        .select()
        .eq('worker_id', state.id)
        .isFilter('done_at', null);
    for (final row in rows) {
      await _answer(row);
    }
  }

  /// The app's ask [row] answered on it: a project's files read from this
  /// computer, or one of them written.
  Future<void> _answer(Map<String, dynamic> row) async {
    final id = row['id'] as String?;
    if (id == null || row['worker_id'] != state.id || row['done_at'] != null) {
      return;
    }
    if (!_answering.add(id)) return;
    Map<String, Object?> answer;
    try {
      final files = row['kind'] == 'read'
          ? await ContextFiles.read(home, [
              for (final s in row['sources'] as List? ?? const []) '$s',
            ])
          : [
              await ContextFiles.write(
                home,
                row['path'] as String,
                body: row['kind'] == 'remove' ? null : row['body'] as String?,
                was: row['was'] as String?,
              ),
            ];
      answer = {
        'files': [for (final f in files) f.toJson()],
      };
      if (row['kind'] != 'read') log('context: ${row['kind']} ${row['path']}');
    } on ContextChanged {
      answer = {'error': 'changed'};
    } catch (e) {
      answer = {'error': '$e'};
    }
    try {
      final db = await _db;
      await db
          .from('agent_context_asks')
          .update({
            ...answer,
            'done_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', id);
    } finally {
      _answering.remove(id);
    }
  }

  /// A chat deleted in the app: its terminal goes with it.
  Future<void> _drop(String chat) async {
    final talker = _talks.remove(chat);
    if (talker != null) {
      talker.discard();
      await talker.close();
      talker.turn?.complete((answered: false, text: ''));
      talker.turn = null;
    }
    notices.forget(chat);
    final live = _live.remove(chat);
    if (live != null) await remote.client.removeChannel(live.line);
    await tmux.kill(chat);
    tmux.forget(chat);
    tmux.forgetGiven(chat);
    state.chats.remove(chat);
    state.deferred.remove(chat);
    state.save();
    final turn = live?.turn;
    if (turn != null && !turn.isCompleted) {
      turn.complete((answered: false, text: ''));
    }
  }

  /// A task's errand, done as a chat of this worker's, so the app can watch
  /// it and talk to it: Claude spoken to in messages, the answer its first
  /// turn's last. Handed back, the task's chat carries on Claude's session.
  Future<Answer> errand(
    Errand errand, {
    required String permission,
    required Duration timeout,
  }) async {
    final db = await _db;
    String? chat;
    if (errand.resume != null && errand.task != null) {
      final row = await db
          .from('chats')
          .select('id')
          .eq('task_uuid', errand.task!)
          .eq('worker_id', state.id)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      chat = row?['id'] as String?;
    }
    if (chat != null) {
      final old = _live[chat];
      if (old != null) {
        await tmux.kill(chat);
        await _end(chat, old, 0);
      }
      await _talks.remove(chat)?.close();
      await db
          .from('chats')
          .update({'model': errand.model, 'state': 'running', 'mode': 'chat'})
          .eq('id', chat);
    } else {
      final made = await db
          .from('chats')
          .insert({
            'worker_id': state.id,
            'agent': 'claude',
            'title': errand.title ?? '',
            'model': errand.model,
            'dir': errand.dir,
            'permission': permission,
            'prompt': errand.prompt,
            'task_uuid': errand.task,
            'state': 'running',
            'mode': 'chat',
          })
          .select()
          .single();
      chat = made['id'] as String;
    }
    _errands.add(chat);
    final row = await db.from('chats').select().eq('id', chat).single();
    final turn = Completer<_Turn>();
    _waiting[chat] = turn;
    final talker = await _startTalk(
      ChatAsk.fromJson(row),
      resume: errand.resume,
      prompt: errand.prompt,
    );
    _waiting.remove(chat);
    if (talker == null) {
      final failed = await db
          .from('chats')
          .select('note')
          .eq('id', chat)
          .single();
      return Answer(false, '${failed['note'] ?? 'Not started.'}');
    }
    final _Turn ended;
    try {
      ended = await turn.future.timeout(timeout);
    } on TimeoutException {
      return Answer(
        false,
        'Still at work after ${timeout.inMinutes} minutes; it goes on in its '
        'chat in Caldo\'s Agents tab.',
        session: talker.session,
      );
    } finally {
      if (talker.turn == turn) talker.turn = null;
    }
    return ended.answered
        ? Answer(true, ended.text.trim(), session: talker.session)
        : Answer(
            false,
            'Claude ended before it answered.',
            session: talker.session,
          );
  }

  /// A turn an errand waits on, handed to its chat's talker as it is made:
  /// a quick turn could end before the talker were given it after.
  final Map<String, Completer<_Turn>> _waiting = {};
}

/// One chat spoken to in messages here: its [Talk] while its program is
/// up, and the way what it says reaches the app — each item as a row of
/// `chat_items`, said again as it changes; an answer's words as they are
/// written as a broadcast on the chat's private channel, a few times a
/// second, which a row would be too slow and too heavy for.
class _Talker implements TalkSink {
  final Worker worker;

  /// The chat as last read: changed in the app, the next program is
  /// started with it ([retune]).
  ChatAsk ask;

  /// Its agent's: another once the chat is moved to it ([_switchIfAsked]).
  AgentSpec spec;
  final String dir;
  Talk? talk;
  String? session;
  String state = 'idle';
  Completer<_Turn>? turn;

  /// Deleted in the app: nothing more is written for it.
  bool forgotten = false;
  bool _closing = false;
  bool _recoveringExit = false;

  /// The seq the next new item goes up as, and each item's own.
  int _seq;
  final _seqs = <String, int>{};
  late final _writes = TranscriptWriter(
    writeBatch: _writeBatch,
    writeItem: _writeItem,
    log: (message) => worker.log('[${_short(ask.id)}] $message'),
  );

  final _pieces = <String, StringBuffer>{};
  final _sent = <String, int>{};
  final _whole = <String>{};
  Timer? _piecing;
  final RealtimeChannel _channel;

  /// What a resumed Codex thread said after this, shown when it is up.
  int? _since;

  /// A subchat's parent's session, which its first program is begun from
  /// as a new one of its own; then null.
  String? fork;

  /// Whether its program was begun from [fork].
  bool forked = false;

  /// What a subchat not begun from its parent's session is told of it
  /// ahead of its first message; then null.
  String? before;

  /// The last turn's answer, for the phones told it is over.
  String _said = '';

  /// The last turn's outcome, also kept across a compaction.
  bool _needsInput = false;

  /// What the chat has spent (`ChatUsage`), as last said; and the row's
  /// copy of it, to be written.
  Map<String, Object?>? _usage;
  String? _usageSaid;
  Timer? _keeping;

  _Talker._(
    this.worker,
    this.ask,
    this.spec,
    this._seq, {
    required this.dir,
    this.session,
  }) : _channel = worker._lineOf(ask.id),
       _usage = ask.usage == null ? null : ChatUsage.merged(ask.usage);

  void _broadcast(String event, Map<String, dynamic> payload) => unawaited(
    _channel
        .sendBroadcastMessage(event: event, payload: {...payload})
        .then((_) {}, onError: (Object _) {}),
  );

  static Future<_Talker> make(
    Worker worker,
    ChatAsk ask,
    AgentSpec spec, {
    String? session,
    String? dir,
  }) async {
    final db = await worker._db;
    // Supabase caps each response. Walk by item ID because older histories
    // can share sequence numbers. Replayed items keep their saved positions.
    final seqs = <String, int>{};
    String? after;
    while (true) {
      var query = db.from('chat_items').select('id, seq').eq('chat_id', ask.id);
      if (after != null) query = query.gt('id', after);
      final page = await query.order('id', ascending: true).limit(1000);
      if (page.isEmpty) break;
      for (final item in page) {
        seqs[item['id'] as String] = item['seq'] as int;
      }
      after = page.last['id'] as String;
    }
    return _Talker._(
        worker,
        ask,
        spec,
        seqs.values.fold(-1, max) + 1,
        dir: dir ?? worker._expand(ask.dir ?? worker.home),
        session: session ?? ask.session,
      )
      .._seqs.addAll(seqs)
      .._clearing = worker.state.deferred[ask.id] == 'clear'
      .._compactAfter = worker.state.deferred[ask.id] == 'compact'
      .._maintenanceUncertain = worker.state.deferred[ask.id] == 'dispatching'
      ..turn = worker._waiting[ask.id];
  }

  /// Where its program's files are kept, beside the terminals'.
  String get _files => '${worker.tmux.dir}/${ask.id}.talk';

  /// Its program gone: nothing to read on from.
  void _forgetOffset() {
    if (worker.state.talks.remove(ask.id) != null) worker.state.save();
  }

  /// Its program as the worker before this one left it, taken up again if
  /// there is one: true if there was.
  bool takeUp() {
    final offset = worker.state.talks[ask.id];
    // Read from its start, unheard, if where the last worker got to was
    // never saved: what was said is on the server already.
    final kept = Kept.find(_files, offset ?? 1 << 62);
    if (kept == null) return false;
    final made = worker._makeTalk(
      spec,
      ask,
      this,
      dir,
      given: worker.tmux.givenOf(ask.id),
      promptFile: worker.tmux.promptOf(ask.id),
    );
    if (made == null) return false;
    _recoveringExit = kept.hasExited;
    talk = made..takeUp(kept, session: session);
    return true;
  }

  /// Its program started, if it is not up: carrying on its session. Asked
  /// twice at once — two messages heard together — it starts once, and
  /// neither is said before it is up.
  Future<void> wake({BeginDelivery? begin, ScopedChatStatus? checkedStatus}) =>
      talk != null && _waking == null
      ? Future.value()
      : _waking ??= _wake(
          begin,
          checkedStatus,
        ).whenComplete(() => _waking = null);

  Future<void>? _waking;

  DateTime lastActivity = DateTime.now();
  static const _idleFor = Duration(minutes: 5);

  /// A quiet chat with a saved session can release its agent and tools.
  /// Active turns, pending messages and questions still need their process.
  void retireIfIdle(DateTime now) {
    final was = talk;
    if (was == null ||
        forgotten ||
        _closing ||
        _waking != null ||
        turn != null ||
        _hasPendingInput ||
        !Worker._ready(state) ||
        now.difference(lastActivity) < _idleFor ||
        resumable(spec, worker.home, dir, session) == null) {
      return;
    }
    worker.log('[${_short(ask.id)}] released idle ${spec.label}');
    unawaited(worker._guard(() => _sleep(was)));
  }

  Future<void> _sleep(Talk was) {
    talk = null;
    _forgetOffset();
    return _sleeping = was.close().whenComplete(() => _sleeping = null);
  }

  Future<void> _wake(
    BeginDelivery? begin,
    ScopedChatStatus? checkedStatus,
  ) async {
    // Wait for the old process to finish before opening the same session.
    await _forgetting;
    await _sleeping;
    await _switching;
    if (_closing || forgotten) throw StateError('The chat is closed.');
    if (talk != null) return;
    final status = checkedStatus ?? await worker._statusForCommand(ask.id);
    if (status != null && status.mode != 'chat') {
      throw const UndeliverableCommand(
        'The chat changed mode before starting.',
      );
    }
    lastActivity = DateTime.now();
    await ask.workspace?.restoreIfMissing(worker.home);
    // Its context as it is now: its notes above all, kept by its agent for
    // the program that comes after a cleared context or a quiet spell.
    ask = await worker._afresh(ask, checkAssignment: status != null);
    if (_closing || forgotten || talk != null) return;
    final made = worker._makeTalk(
      spec,
      ask,
      this,
      dir,
      given: worker.tmux.givenOf(ask.id),
      promptFile: worker.tmux.promptOf(ask.id),
    );
    if (made == null) {
      throw StateError('${spec.label} has no chat, only a terminal.');
    }
    await begin?.call();
    if (made is CodexTalk) made.since = _since;
    made.env = worker._envOf(ask);
    _since = null;
    talk = made;
    final own = resumable(spec, worker.home, dir, session);
    final from = own == null ? fork : null;
    try {
      await made.start(files: _files, resume: own ?? from, fork: from != null);
      if (from != null) {
        forked = made.forked;
        fork = null;
      }
    } catch (e) {
      talk = null;
      await made.close();
      rethrow;
    }
  }

  Future<void> say(
    String text, {
    String? id,
    List<Given> files = const [],
    Map? sender,
    Map<String, Object?>? shownAs,
    bool confirm = false,
  }) async {
    if (text.trim().isEmpty && files.isEmpty) return;
    lastActivity = DateTime.now();
    // Said meanwhile, it stands in for carrying on after a cut.
    _carryAfterCut?.cancel();
    _carryAfterCut = null;
    await wake();
    final submitted = talk!.say(
      text,
      id: id,
      files: files,
      sender: sender,
      before: before,
      shownAs: shownAs,
      confirm: confirm,
    );
    before = null;
    if (talk is! CodexTalk) _owed++;
    if (confirm) {
      await submitted;
      if (id != null && !forgotten) {
        final db = await worker._db;
        await db
            .from('chat_items')
            .upsert(
              _itemRow(
                id,
                'user',
                shownAs ?? saidBody(text, files, sender: sender),
              ),
              ignoreDuplicates: true,
            );
      }
    }
  }

  /// [id], a message of the user's, as they edited it to [text]: its item
  /// takes the new words, marked edited, and the agent is told what it
  /// said and says now — in a note of its own, not a message of theirs.
  Future<void> edit(String id, String text, {BeginDelivery? begin}) async {
    if (forgotten || text.trim().isEmpty) return;
    final db = await worker._db;
    final row = await db
        .from('chat_items')
        .select('kind, body')
        .eq('chat_id', ask.id)
        .eq('id', id)
        .maybeSingle();
    final body = row?['body'];
    // Only the user's own words: not another chat's, nor an event's.
    if (row?['kind'] != 'user' || body is! Map || body['sender'] != null) {
      return;
    }
    final was = '${body['text'] ?? ''}';
    if (was == text) return;
    await wake();
    await begin?.call();
    item(id, 'user', {
      ...Map<String, Object?>.from(body),
      'text': text,
      'edited': true,
    });
    await say(
      editedWords(was, text),
      shownAs: {'text': text, 'edit': id},
      confirm: begin != null,
    );
  }

  /// Turns owed for Claude messages or an explicit compaction. Codex tracks
  /// its queued input requests separately, since a steer shares a turn.
  int _owed = 0;

  bool get _hasPendingInput => _owed > 0 || (talk?.hasPendingInput ?? false);

  @override
  void inputSettled(Talk source) {
    if (identical(talk, source)) _finishDeferred();
  }

  /// [now], the chat's settings as changed in the app: its program is
  /// put by — once the turn under way is done — and the next message
  /// starts one with them, carrying on the session.
  Future<void> retune(ChatAsk now) async {
    final before = _before ?? ask;
    ask = now;
    // Only its title, say: its program runs on as it is.
    if (settingsChanged(before, now) == null) {
      _before = null;
      _retuning = false;
      return;
    }
    _before = before;
    if (talk == null) {
      _sayChanged();
      return;
    }
    if (_busy) {
      _retuning = true;
      // A question waiting would hold the turn, and so the change, for
      // ever: the new permission answers what it can at once.
      talk!.retuned(now);
      return;
    }
    await _putBy();
  }

  /// What the program now put by was started with, while it finishes its
  /// turn: the note says what changed from it, where it changed.
  ChatAsk? _before;
  bool _retuning = false;
  Future<void>? _sleeping;

  void _sayChanged() {
    final before = _before;
    _before = null;
    _switchIfAsked();
    // Not its context: its project's info and its own notes change with
    // every agent's edit, and each was a note in every chat of the
    // project. The next program reads them, said or not.
    final said = before == null
        ? null
        : settingsChanged(before, ask, context: false);
    if (said == null) return;
    item('s${DateTime.now().millisecondsSinceEpoch}', 'note', {'text': said});
  }

  /// The words for the new agent of a chat just moved to it, being read.
  Future<void>? _switching;

  /// Moved to another agent in the app, its program now put by: the next
  /// is the new agent's, begun afresh — no session goes from one to the
  /// other — and told what was said with the next message.
  void _switchIfAsked() {
    if (ask.agent == spec.id) return;
    final to = worker._specOf(ask.agent);
    if (to == null || !to.talks) {
      item('s${DateTime.now().millisecondsSinceEpoch}', 'note', {
        'text':
            'There is no ${ask.agent} to chat with on ${worker.name}: '
            '${spec.label} carries on.',
      });
      ask = ask.withRow({'agent': spec.id});
      return;
    }
    final was = spec.label;
    spec = to;
    session = null;
    fork = null;
    forked = false;
    _since = null;
    worker.log('[${_short(ask.id)}] moved from $was to ${to.label}');
    _switching = worker
        ._switched(ask.id, was)
        .then((words) => before = words ?? before)
        .catchError((Object e) {
          worker.log('[${_short(ask.id)}] its words not read: $e');
          return null;
        })
        .whenComplete(() => _switching = null);
  }

  Future<void> _putBy() {
    _sayChanged();
    final was = talk;
    if (was == null) return Future.value();
    worker.log('[${_short(ask.id)}] put by for new settings');
    return _sleep(was);
  }

  Future<void> answer(
    String item,
    String choice, {
    Map<String, String> answers = const {},
    bool confirm = false,
  }) async => talk?.answer(item, choice, answers: answers, confirm: confirm);

  Future<void> interrupt({bool confirm = false}) async {
    // Stopped while waiting to carry on after a cut: it waits for the user.
    if (_carryAfterCut case final waiting?) {
      waiting.cancel();
      _carryAfterCut = null;
      stands('your_turn', note: 'Stopped before carrying on.');
      turnEnded('', failed: true);
      return;
    }
    await talk?.interrupt(confirm: confirm);
  }

  /// Asked to clear its context while a turn is under way: done once the
  /// turn ends, so its last words — the agent's own, asking for it — are
  /// said and kept.
  bool _clearing = false;

  /// Its context cleared, as Claude's `/clear` does: its program put by
  /// and its session forgotten, so the next message starts one afresh.
  /// The chat's rules, skills and subscriptions stay, as each program is
  /// started with them; what was said stays on the chat's screen.
  Future<void> clear({bool keep = false}) async {
    if (_waking case final waking?) await waking;
    if (forgotten || _closing) return;
    if (_busy) {
      if (keep) _defer('clear');
      _clearing = true;
      return;
    }
    await (_forgetting ??= _runDeferred(
      'clear',
      _forget,
    ).whenComplete(() => _forgetting = null));
  }

  void _defer(String? command) {
    final saved = worker.state.deferred;
    if (saved[ask.id] == command) return;
    if (command == null) {
      saved.remove(ask.id);
    } else {
      saved[ask.id] = command;
    }
    worker.state.save();
  }

  Future<void> _runDeferred(String kind, Future<void> Function() run) async {
    final kept = worker.state.deferred[ask.id] == kind;
    if (kept) _defer('dispatching');
    try {
      await run();
    } catch (_) {
      if (kept) _maintenanceUncertain = true;
      rethrow;
    }
    if (kept) _defer(null);
  }

  bool _maintenanceUncertain = false;
  bool _reportingMaintenance = false;

  void _resumeDeferred() {
    if (!_maintenanceUncertain || _reportingMaintenance || forgotten) return;
    _reportingMaintenance = true;
    unawaited(
      worker._guard(() async {
        try {
          final db = await worker._db;
          await db
              .from('chat_items')
              .upsert(
                _itemRow(
                  'deferred:${DateTime.now().microsecondsSinceEpoch}',
                  'note',
                  {
                    'text':
                        'A context command was interrupted. Check the context before trying again.',
                    'error': true,
                  },
                ),
              );
          _maintenanceUncertain = false;
          if (worker.state.deferred[ask.id] == 'dispatching') _defer(null);
        } finally {
          _reportingMaintenance = false;
        }
      }),
    );
  }

  Future<void>? _forgetting;

  bool get _busy =>
      turn != null ||
      _hasPendingInput ||
      state == 'running' ||
      state == 'asking';

  void _finishDeferred() {
    if (_hasPendingInput || !(_clearing || _compactAfter || _retuning)) return;
    // The final state is reported after turnEnded. A steer can settle on
    // either side of it, and settings must not retire the process early.
    scheduleMicrotask(() => unawaited(worker._guard(_applyDeferred)));
  }

  Future<void> _applyDeferred() async {
    if (_busy || forgotten || _closing) return;
    if (_clearing) {
      await clear();
    } else if (_compactAfter) {
      await compact();
    } else if (_retuning) {
      _retuning = false;
      await _putBy();
    }
  }

  /// Asked to compact its context while a turn is under way: done once
  /// the turn and what waits behind it end, as its program would refuse
  /// it mid-turn.
  bool _compactAfter = false;

  /// Its compaction under way: the turn it ends is no answer, so neither
  /// the task nor the chat's state takes it for one.
  bool _compacting = false;

  /// Its context compacted, as Claude's `/compact` does: its program sums
  /// up what was said and goes on from the summary, the session kept.
  Future<void> compact({bool keep = false}) async {
    if (_busy) {
      if (keep && !_clearing) _defer('compact');
      _compactAfter = true;
      return;
    }
    _compactAfter = false;
    await _runDeferred('compact', () async {
      if (talk == null && session == null) {
        item('c${DateTime.now().millisecondsSinceEpoch}', 'note', {
          'text': 'Nothing to compact yet.',
        });
        return;
      }
      lastActivity = DateTime.now();
      await wake();
      _compacting = true;
      _owed++;
      await talk!.compact(
        confirm: keep || worker.state.deferred[ask.id] == 'dispatching',
      );
    });
  }

  Future<void> _forget() async {
    _clearing = false;
    _compactAfter = false;
    _retuning = false;
    // Settings changed meanwhile are told too: the next program has them.
    _sayChanged();
    final was = talk;
    talk = null;
    _forgetOffset();
    session = null;
    _since = null;
    // Cleared, a subchat starts afresh too, not from its parent's.
    fork = null;
    before = null;
    // How full the context was is no longer so; the chat's totals stay.
    final usage = _usage;
    if (usage != null && usage.containsKey('context')) {
      _usage = {...usage}..remove('context');
      _usageSaid = jsonEncode(_usage);
      _broadcast('usage', _usage!);
    }
    item('c${DateTime.now().millisecondsSinceEpoch}', 'note', {
      'text': 'Context cleared: the next message starts afresh.',
    });
    worker.log('[${_short(ask.id)}] context cleared');
    await Future.wait<void>([
      if (was != null) was.close(),
      () async {
        final db = await worker._db;
        await db
            .from('chats')
            .update({'session': null, 'usage': ?_usage})
            .eq('id', ask.id);
      }(),
    ]);
    if (worker.state.deferred[ask.id] == 'compact') _defer(null);
  }

  Future<void> close() async {
    _closing = true;
    _carryAfterCut?.cancel();
    // Startup may still be opening the transport. Let it finish before
    // closing it so a stopped chat cannot leave a newly spawned agent.
    try {
      await _waking;
    } catch (_) {
      // _wake closes its transport on failure.
    }
    await _forgetting;
    await _sleeping;
    await talk?.close();
    talk = null;
    _forgetOffset();
    _piecing?.cancel();
    if (_keeping != null) _keepUsage();
    await _standing;
    await worker.remote.client.removeChannel(_channel);
  }

  /// What was said in the chat's terminal since [since]: read from
  /// Claude's transcript now, or from Codex's thread as it is taken up.
  void readBack(int since) {
    if (spec.id == 'codex') {
      _since = since;
      return;
    }
    final file = File(claudeTranscript(worker.home, dir, session!));
    if (!file.existsSync()) return;
    final reader = ClaudeTalk(spec, ask, this, dir: dir);
    for (final line in file.readAsLinesSync()) {
      try {
        final json = jsonDecode(line) as Map;
        final at = DateTime.tryParse('${json['timestamp']}');
        if (at == null || at.millisecondsSinceEpoch <= since) continue;
        if (json['type'] == 'assistant' || json['type'] == 'user') {
          reader.take(json);
        }
      } on FormatException {
        // A line cut short: the program was ended as it wrote it.
      }
    }
  }

  @override
  void item(String id, String kind, Map<String, Object?> body) {
    if (forgotten) return;
    if (kind == 'text') {
      _whole.add(id);
      _pieces.remove(id);
    }
    final row = _itemRow(id, kind, body);
    if (kind == 'tool' && body['done'] == true) {
      worker._notePulls(
        ask.id,
        '${body['name'] ?? ''}',
        '${body['line'] ?? ''}\n${body['detail'] ?? ''}',
        '${body['output'] ?? ''}',
      );
    }
    // Enrolled chats announce items with their confirmed server position.
    // Live reply fragments still arrive by ID as soon as they're available.
    if (worker.scoped == null && jsonEncode(body).length < 100000) {
      _broadcast('item', row);
    }
    unawaited(_writes.add(row));
  }

  Map<String, Object?> _itemRow(
    String id,
    String kind,
    Map<String, Object?> body,
  ) => ChatItem.workerRow(
    chatId: ask.id,
    id: id,
    seq: _seqs[id] ??= _seq++,
    kind: kind,
    body: withoutNul(body) as Map,
  );

  Future<void> picture(String object, String caption, Map file) async {
    if (forgotten) return;
    final row = _itemRow('picture-$object', 'text', {
      'text': caption,
      'files': [file],
    });
    // The input is acknowledged only once it can be read from history.
    if (worker.scoped != null) {
      await _writeItems([row], insertOnly: true);
      return;
    }
    final db = await worker._db;
    await db.from('chat_items').upsert(row, ignoreDuplicates: true);
    _broadcast('item', row);
  }

  bool _scopedReply(TranscriptRow row) =>
      worker.scoped != null && ScopedWorker.supports(row);

  Future<void> _writeBatch(List<TranscriptRow> rows) async {
    if (!rows.any(_scopedReply)) return _writeItems(rows);
    final ordinary = <TranscriptRow>[];
    for (final row in rows) {
      if (!_scopedReply(row)) {
        ordinary.add(row);
        continue;
      }
      if (ordinary.isNotEmpty) {
        await _writeItems(ordinary);
        ordinary.clear();
      }
      await _writeItem(row);
    }
    if (ordinary.isNotEmpty) await _writeItems(ordinary);
  }

  Future<void> _writeItem(TranscriptRow row) async {
    if (!_scopedReply(row)) return _writeItems([row]);
    final seq = await worker.scoped!.saveReply(row);
    _confirmItem(row, seq);
  }

  void _confirmItem(TranscriptRow row, int seq) {
    _seqs[row['id'] as String] = seq;
    _seq = max(_seq, seq + 1);
    if (!forgotten && jsonEncode(row['body']).length < 100000) {
      _broadcast('item', {...row, 'seq': seq});
    }
  }

  Future<void> _writeItems(
    List<TranscriptRow> rows, {
    bool insertOnly = false,
  }) async {
    final db = await worker._db;
    final write = db
        .from('chat_items')
        .upsert(rows, ignoreDuplicates: insertOnly);
    if (worker.scoped == null) {
      await write;
      return;
    }
    final confirmed = await write.select('id, seq');
    final seqs = {for (final item in confirmed) item['id']: item['seq'] as int};
    for (final row in rows) {
      if (seqs[row['id']] case final seq?) _confirmItem(row, seq);
    }
  }

  void discard() {
    forgotten = true;
    _writes.discard();
  }

  @override
  void delta(String id, String text) {
    if (forgotten ||
        worker.scoped?.revoked == true ||
        _whole.contains(id) ||
        text.isEmpty) {
      return;
    }
    (_pieces[id] ??= StringBuffer()).write(text);
    _piecing ??= Timer(const Duration(milliseconds: 40), _sendPieces);
  }

  void _sendPieces() {
    _piecing = null;
    for (final MapEntry(key: id, value: text) in _pieces.entries) {
      if (text.isEmpty) continue;
      final at = _sent[id] ?? 0;
      _sent[id] = at + text.length;
      unawaited(
        _channel
            .sendBroadcastMessage(
              event: 'delta',
              payload: {'id': id, 'at': at, 'text': text.toString()},
            )
            .then((_) {}, onError: (Object _) {}),
      );
      text.clear();
    }
  }

  @override
  void stands(String to, {String? note, bool recovering = false}) {
    // Keep the outcome when a compaction finishes without a fresh reply.
    if (to == 'finished' && note == null && _needsInput) to = 'your_turn';
    // Said again without its note (a wait for background work over), the
    // note is taken off.
    if (forgotten || (to == state && note == _note)) return;
    final before = state;
    state = to;
    _note = note;
    _broadcast('state', {'state': to, 'note': note});
    final said = _said;
    _standing = _standing.then(
      (_) => worker._guard(
        () => worker._set(
          ask.id,
          to,
          note,
          said: said,
          recoveredFrom: recovering ? before : null,
        ),
      ),
    );
  }

  /// The line [state] was last said with.
  String? _note;

  /// A recovery write checks the previous state, which may still be on
  /// its way to the server while the process finishes exiting.
  Future<void> _standing = Future.value();

  @override
  void inSession(String id) {
    if (id == session || forgotten) return;
    session = id;
    unawaited(
      worker._guard(
        () async => (await worker._db)
            .from('chats')
            .update({'session': id})
            .eq('id', ask.id),
      ),
    );
  }

  @override
  void usage({
    Map<String, Object?> set = const {},
    Map<String, num> add = const {},
  }) {
    if (forgotten) return;
    if (set['limits'] != null) worker._heardLimits(ask, set);
    final now = ChatUsage.merged(_usage, set: set, add: add);
    final said = jsonEncode(now);
    if (said == _usageSaid) return;
    _usage = now;
    _usageSaid = said;
    // Heard at once by an open chat; its row is for one opened later.
    _broadcast('usage', now);
    _keeping ??= Timer(const Duration(seconds: 20), _keepUsage);
  }

  /// The chat's figures written to its row: when a turn ends, or a while
  /// into a long one. Not on every change: every write to a chat's row has
  /// each app watching read the list of chats again.
  void _keepUsage() {
    _keeping?.cancel();
    _keeping = null;
    final usage = _usage;
    if (usage == null || forgotten) return;
    unawaited(
      worker._guard(
        () async => (await worker._db)
            .from('chats')
            .update({'usage': usage})
            .eq('id', ask.id),
      ),
    );
  }

  @override
  void turnEnded(
    String answer, {
    bool failed = false,
    bool limited = false,
    DateTime? resets,
    bool goesOn = false,
  }) {
    if (_keeping != null) _keepUsage();
    final compacted = _compacting;
    _compacting = false;
    final reply = turnReply(answer);
    // Stopped by the limit, it carries on once lifted; waiting on its
    // background work, once that ends: its task is still under way.
    if (!limited && !goesOn && !forgotten && !compacted) {
      worker._turnDone(ask.id, reply.text, spec.label, failed: failed);
    }
    // A compaction's turn says nothing: the chat stands as its last
    // answer left it (`stands` reads it).
    if (!compacted) {
      _said = reply.text;
      _needsInput =
          !failed &&
          !limited &&
          !goesOn &&
          (reply.needsInput ?? asksBack(reply.text));
    }
    final waiting = turn;
    turn = null;
    if (waiting != null && !waiting.isCompleted) {
      waiting.complete((answered: !failed, text: reply.text));
    }
    _owed = max(0, _owed - 1);
    _finishDeferred();
    if (limited && !compacted) {
      unawaited(worker._guard(() => _atLimit(resets)));
    } else if (!failed) {
      _cuts = 0;
      _carries = 0;
      if (_booked ?? true) unawaited(worker._guard(_unbook));
    }
    carrying = false;
  }

  /// Whether the turn under way was begun by carrying on after the limit
  /// ([CarryOn]), and how many such in a row the limit refused: one
  /// refused again is left for later again, not dropped — the switch the
  /// user turned on stayed on, and the chat sat stopped at a limit long
  /// lifted.
  bool carrying = false;
  int _carries = 0;

  /// Whether a carrying on is left for later: not known once the user
  /// may have ticked one in the app, or for a chat taken up by a worker
  /// started again, which looks.
  bool? _booked;

  /// A turn refused for the account's limit: said in the chat, with a box
  /// the user may tick to have it carry on by itself once the limit is
  /// lifted ([CarryOn]) — left at once for a chat set to carry on after
  /// every limit. Never carried on unasked. One asked for already
  /// (the user wrote meanwhile, and was refused too) is moved to the new
  /// end, not doubled.
  Future<void> _atLimit(DateTime? resets) async {
    if (forgotten) return;
    final now = DateTime.now();
    // Not said by the turn: as its account's limits were last read.
    resets ??= worker._liftedFor(ask, now);
    final told = resets != null && resets.isAfter(now);
    final db = await worker._db;
    final left = await db
        .from('chat_later')
        .select('id')
        .eq('chat_id', ask.id)
        .like('key', '${CarryOn.key}%');
    final tries = carrying ? ++_carries : 0;
    carrying = false;
    final at = CarryOn.at(told ? resets : null, now, tries: tries);
    if (left.isNotEmpty) {
      await db
          .from('chat_later')
          .update({'send_at': at.toUtc().toIso8601String()})
          .inFilter('id', [for (final row in left) row['id']]);
    } else if (tries > 0 || await _carriesOn(db)) {
      await db.from('chat_later').insert({
        'chat_id': ask.id,
        'data': CarryOn.words,
        'send_at': at.toUtc().toIso8601String(),
        'key': '${CarryOn.key}${worker._newKey()}',
      });
      worker.log(
        '[${_short(ask.id)}] carrying on '
        '${tries > 0 ? 'refused again' : 'as set'}; '
        'left for ${at.toIso8601String()}',
      );
    }
    _booked = null;
    item('l${now.microsecondsSinceEpoch}', 'note', {
      'text': 'Stopped at the usage limit.',
      'limit': true,
      if (told) 'resets': resets.millisecondsSinceEpoch,
    });
    // A state of its own: the app says it apart from a turn finished, and
    // the phones are told of it whoever began the turn.
    stands(
      'limited',
      note: told
          ? 'Out of usage: the limit resets ${_at(resets)}.'
          : 'Out of usage: stopped at the limit.',
    );
    worker.log('[${_short(ask.id)}] at the limit');
  }

  /// Whether the chat is set to carry on by itself after every limit
  /// (`carry_on`), as its row says now: the user may have set it since
  /// it began. False on a server without the column.
  Future<bool> _carriesOn(SupabaseClient db) async {
    try {
      final row = await db
          .from('chats')
          .select('carry_on')
          .eq('id', ask.id)
          .maybeSingle();
      return row?['carry_on'] == true;
    } on PostgrestException {
      return false;
    }
  }

  /// A turn gone through: a carrying on still left would come after the
  /// user went on themselves, and is taken back.
  Future<void> _unbook() async {
    _booked = false;
    if (forgotten) return;
    final db = await worker._db;
    await db
        .from('chat_later')
        .delete()
        .eq('chat_id', ask.id)
        .like('key', '${CarryOn.key}%');
  }

  /// [at] as this computer tells it: the time, and the day if not today.
  static String _at(DateTime at) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final time = 'at ${two(at.hour)}:${two(at.minute)}';
    final today =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return today ? time : 'on ${at.day}.${two(at.month)} $time';
  }

  @override
  void exited(int code, String why, {Cut? cut}) {
    final hadPendingInput = _hasPendingInput;
    talk = null;
    _owed = 0;
    _forgetOffset();
    if (_closing || forgotten) return;
    final recovering = _recoveringExit || code == -1;
    _recoveringExit = false;
    worker.log(
      '[${_short(ask.id)}] ${spec.label} exited '
      '(${cut == null ? code : cut.name})',
    );
    // The next message can start a new process. Losing an idle process
    // does not undo the outcome of the last turn.
    if (Worker._ready(state) && !hadPendingInput) {
      if (turn != null) turnEnded('', failed: true);
      return;
    }
    final reason = why.isEmpty ? '${spec.label} exited with $code.' : why;
    // Ended in an error before it ever began a session: nothing to carry
    // on, or to write to.
    if (cut == null && code != 0 && session == null) {
      item('x${DateTime.now().millisecondsSinceEpoch}', 'note', {
        'text': reason,
        'error': true,
      });
      stands(
        'failed',
        note: recovering ? reason : null,
        recovering: recovering,
      );
      turnEnded('', failed: true);
      return;
    }
    cutOff(
      reason,
      carryOn: cut?.carriesOn ?? false,
      after: cut == Cut.memory ? const Duration(minutes: 1) : Duration.zero,
      recovering: recovering,
    );
  }

  /// How many times in a row it carried on by itself after a cut.
  int _cuts = 0;
  Timer? _carryAfterCut;

  /// Its program gone in the middle of a turn, for [reason]. With
  /// [carryOn] — the computer's doing — and a session to carry on, it is
  /// told to ([CutOff]) [after] a while, its turn left open: a chat cut
  /// off by a restart sat Ready, its work half done, and said only "It was
  /// ended from outside". Otherwise, or cut off too often, it waits for
  /// the user's word, saying why — not Ready, as if its turn were done.
  void cutOff(
    String reason, {
    required bool carryOn,
    Duration after = Duration.zero,
    bool recovering = true,
  }) {
    _owed = 0;
    final again =
        carryOn &&
        _cuts < CutOff.most &&
        resumable(spec, worker.home, dir, session) != null;
    final later = after > Duration.zero ? ' in a minute' : '';
    item('x${DateTime.now().millisecondsSinceEpoch}', 'note', {
      'text': again
          ? '$reason Carrying on$later.'
          : '$reason Write to ${session == null ? 'begin again' : 'carry on'}.',
      'error': true,
    });
    if (!again) {
      // With no session yet, a message begins it afresh.
      stands(
        session == null ? 'idle' : 'your_turn',
        note: reason,
        recovering: recovering,
      );
      turnEnded('', failed: true);
      return;
    }
    _cuts++;
    worker.log('[${_short(ask.id)}] cut off; carrying on$later');
    // Still under way: what it was asking went with its program.
    stands('running', note: reason, recovering: recovering);
    _carryAfterCut?.cancel();
    _carryAfterCut = Timer(after, () {
      _carryAfterCut = null;
      if (_closing || forgotten) return;
      unawaited(
        worker._guard(
          () => worker._inTurn(ask.id, () async {
            try {
              await say(CutOff.words);
            } catch (e) {
              stands('your_turn', note: '$e');
              turnEnded('', failed: true);
              rethrow;
            }
          }),
        ),
      );
    });
  }
}

String _short(String id) => id.substring(0, 8);

/// [value] with every NUL taken out of its strings, at any depth: Postgres
/// refuses one in text or JSON (22P05), and a refused row was tried again
/// every 2s for ever, holding back each item of its chat after it. What has
/// none is handed back as it is.
Object? withoutNul(Object? value) => switch (value) {
  String s when s.contains('\u0000') => s.replaceAll('\u0000', ''),
  Map m when _holdsNul(m) => {
    for (final MapEntry(:key, :value) in m.entries) key: withoutNul(value),
  },
  List l when _holdsNul(l) => [for (final v in l) withoutNul(v)],
  _ => value,
};

bool _holdsNul(Object? value) => switch (value) {
  String s => s.contains('\u0000'),
  Map m => m.values.any(_holdsNul),
  List l => l.any(_holdsNul),
  _ => false,
};

/// An edit's `chat_in` data, "item words": the message's item and
/// the words it now says.
(String?, String) editOf(String? data) {
  final space = data?.indexOf(' ') ?? -1;
  if (space <= 0) return (null, '');
  return (data!.substring(0, space), data.substring(space + 1));
}

/// An answer as the app writes it: "choice item", and after them, to
/// questions asked of the user, the answers as JSON by each question's
/// words. An app from before answers were sent writes the first two only,
/// and a worker from before reads the item as all after the first space,
/// which then names no question and is let be.
(String?, String, Map<String, String>) answerOf(String? data) {
  final parts = (data ?? '').split(' ');
  if (parts.length < 2 || parts[0].isEmpty || parts[1].isEmpty) {
    return (null, '', const {});
  }
  var answers = const <String, String>{};
  if (parts.length > 2) {
    try {
      final json = jsonDecode(parts.skip(2).join(' '));
      if (json is Map) {
        answers = {
          for (final MapEntry(:key, :value) in json.entries) '$key': '$value',
        };
      }
    } on FormatException {
      // Cut short: no answers, which Claude is told.
    }
  }
  return (parts[1], parts[0], answers);
}

/// [ProjectStore] on the server, signed in as the worker is.
class _SupabaseProjects implements ProjectStore {
  final Worker worker;

  _SupabaseProjects(this.worker);

  @override
  Future<List<Map<String, dynamic>>> projects() async => (await worker._db)
      .from('agent_projects')
      // All of it: a server from before has no `instructions`.
      .select()
      .order('name');

  @override
  Future<int?> save(String id, String text, int expect, String by) async {
    final row = await (await worker._db)
        .from('agent_projects')
        .update({'context': text, 'changed_by': by})
        .eq('id', id)
        .eq('version', expect)
        .select('version')
        .maybeSingle();
    return (row?['version'] as num?)?.toInt();
  }

  @override
  Future<void> keepUnmerged(
    String id,
    String text,
    int version,
    String by,
  ) async => (await worker._db).from('agent_project_versions').insert({
    'project_id': id,
    'version': version,
    'context': text,
    'changed_by': by,
    'unmerged': true,
  });
}
