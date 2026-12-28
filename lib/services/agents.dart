import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:caldo_worker/caldo_chat.dart'
    show CarryOn, ChatInput, ChatItem, ChatOverview, ChatUsage, Wire;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:supabase/supabase.dart';

import '../db/database.dart';
import '../db/task_dispatch.dart';
import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/subscriptions.dart' show Subscription;
import '../models/agent_catalog.dart';
import '../models/project_sources.dart';
import 'package:caldo_worker/models/chat_context.dart';
import 'package:caldo_worker/models/context_file.dart';
import '../models/chat_quote.dart';
import '../models/failed_chat_reply.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo_worker/utils/chat_title.dart';
import '../utils/platform.dart';
import 'account.dart';
import 'agent_catalog_source.dart';
import 'agent_task_drafts.dart';
import 'agents_watch.dart';
import 'chat_cache.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'chat_line.dart';
import 'chat_list_history.dart';
import 'chat_list_source.dart';
import 'chat_message_search.dart';
import 'chat_openings.dart';
import 'chat_outbox.dart';
import 'chat_policy.dart';
import 'chat_send_queue.dart';
import 'chat_uploads.dart';
import 'chat_transfer.dart';
import 'chat_unread.dart';
import 'desktop.dart';
import 'sealing.dart' show Sealing;
import 'sync.dart';
import 'talk_feed.dart';
import 'task_dispatch.dart';
import 'package:caldo_worker/services/supabase_chats.dart';
import 'terminal_feed.dart';
import 'today_widget.dart';

export 'package:caldo_worker/caldo_chat.dart' show ChatItem;
export '../db/database.dart' show AgentTaskDraft;
export '../models/agent_catalog.dart';
export 'package:caldo_worker/models/chat_context.dart' show InfoSize;
export '../models/failed_chat_reply.dart' show FailedChatReply;
export 'chat_send_queue.dart' show ChatSendStatus;
export 'talk_feed.dart' show TalkFeed;
export 'terminal_feed.dart' show ChatFeed;
export 'terminal_order.dart' show TermOrder;

/// A new chat's first message: what was [written], else the openings of
/// the chosen [rules], one after another.
String firstMessage(String written, Iterable<AgentRule> rules) {
  if (written.trim().isNotEmpty) return written.trim();
  return [
    for (final r in rules)
      if (r.opening.trim().isNotEmpty) r.opening.trim(),
  ].join('\n\n');
}

/// The first message of a chat begun to brief [project]'s info: to its
/// agent, so in English whatever the app's language.
String briefMessage(AgentProject project) {
  final size = InfoSize.of(project.context);
  return "Brief this project's info: the project info every chat in it is "
      'told at its start, now ${size.lines} lines, about ${size.tokens} '
      'tokens. Read it whole first. Keep every decision with its code '
      'names and the reason it stays, a line each; drop stories, history '
      'and what git or the code already say; merge repeats. Save it with '
      'update_project_info, then tell me in a few lines what you cut.';
}

/// `idle` is ready, nothing done yet; `finished`, a turn has ended;
/// `yourTurn`, one has ended asking or offering the user something;
/// `limited`, the account's usage limit refused one. All wait for the
/// user's next message.
enum ChatState {
  asked,

  /// A task's chat left to start when its task is due.
  waiting,
  running,
  asking,
  idle,
  finished,
  yourTurn,
  limited,
  ended,
  failed;

  static ChatState? fromWire(String? state) => switch (state) {
    'new' => ChatState.asked,
    'waiting' => ChatState.waiting,
    'running' => ChatState.running,
    'asking' => ChatState.asking,
    'idle' => ChatState.idle,
    'finished' => ChatState.finished,
    'your_turn' => ChatState.yourTurn,
    'limited' => ChatState.limited,
    'ended' => ChatState.ended,
    'failed' => ChatState.failed,
    _ => null,
  };
}

/// A rule as a chat keeps it: its words when it was chosen for the chat.
typedef ChatRule = ({String name, String body});

/// A message left for a chat to be told at [at]: kept on the server until
/// the chat's worker says it, so it goes while the phone is away.
@immutable
class LaterLine {
  final int id;
  final String text;
  final DateTime at;
  final String key;

  const LaterLine({
    required this.id,
    required this.text,
    required this.at,
    this.key = '',
  });

  /// The chat carrying on after the usage limit, as the user asked.
  bool get carriesOn => key.startsWith(CarryOn.key);

  ReplyTarget? get replyTo => ReplyTarget.fromId('u$key');

  factory LaterLine.fromJson(Map json) => LaterLine(
    id: json['id'] as int,
    text: json['data'] as String? ?? '',
    at: DateTime.parse(json['send_at'] as String).toLocal(),
    key: json['key'] as String? ?? '',
  );
}

@immutable
class Chat {
  final String id;
  final String? workerId;
  final String agent;
  final String title;
  final String? model;
  final String? effort;
  final String? dir;
  final String? permission;

  /// The plugins it runs with; null for Claude's own choice.
  final List<String>? plugins;
  final List<String> skills;

  /// The rules it was told, as it keeps their words.
  final List<ChatRule> rules;

  /// The permission sets it has ([AllowSet]), by id. Given by hand
  /// before roles were; a chat now has them through its [roles].
  final List<String> allowSets;

  /// Its roles ([AgentRole]), by id.
  final List<String> roles;
  final String prompt;

  /// The opening instructions of a task chat, kept apart from its task.
  final String? preface;
  final String firstMessageExcerpt;
  final String? taskUuid;
  final ChatState state;
  final String? note;
  final int cols;
  final int rows;
  final String? session;
  final DateTime updatedAt;

  /// Furthest read on the account, -1 before opening, absent on old servers.
  final int? readSeq;

  /// When it was begun; null from a row read without it. A subchat is
  /// shown begun at this time in its parent's talk.
  final DateTime? createdAt;

  /// Whether it is in its chat, spoken to in messages, or in its terminal.
  final bool inChat;

  /// What it has spent and where it stands, as its worker last kept it;
  /// null before its first turn, or from a server without the column.
  final ChatUsage? usage;

  /// The account it runs under; null for its worker's own.
  final String? account;

  /// When it was pinned to the top of the list; null if it is not.
  final DateTime? pinnedAt;

  /// Its phones aren't told when it waits (`push`); its agent's own
  /// `notify` still gets through.
  final bool muted;

  /// It carries on by itself each time the account's limit stops it
  /// ([CarryOn]), its worker leaving that for later as it stops.
  final bool carryOn;

  /// The project shared by this chat and its family.
  final String? projectId;

  /// The last chosen project's name and colour, even after deletion.
  final String? projectName;
  final String? projectColour;

  /// The chat it is a subchat of: begun knowing what was said there, in
  /// its folder, on its computer. Null for a chat of its own.
  final String? parentId;

  /// What the user wrote for it alone, its instructions: told after its
  /// project's and its parents' ([ChatContextScreen]).
  final String context;

  /// What its agent keeps for itself (`update_chat_notes`), told after
  /// [context] each time its program starts.
  final String notes;

  const Chat({
    required this.id,
    required this.agent,
    required this.state,
    required this.updatedAt,
    this.readSeq,
    this.createdAt,
    this.workerId,
    this.title = '',
    this.model,
    this.effort,
    this.dir,
    this.permission,
    this.plugins,
    this.skills = const [],
    this.rules = const [],
    this.allowSets = const [],
    this.roles = const [],
    this.prompt = '',
    this.preface,
    this.firstMessageExcerpt = '',
    this.taskUuid,
    this.note,
    this.cols = 80,
    this.rows = 24,
    this.session,
    this.inChat = false,
    this.usage,
    this.account,
    this.pinnedAt,
    this.muted = false,
    this.carryOn = false,
    this.projectId,
    this.projectName,
    this.projectColour,
    this.parentId,
    this.context = '',
    this.notes = '',
  });

  bool get pinned => pinnedAt != null;

  ChatStatusMark get _statusMark =>
      (state: state, updatedAt: updatedAt, title: title, note: note);

  bool reportsStateAfter(Chat before) =>
      _statusMark.reportsStateAfter(before._statusMark);

  bool get canEditFirstMessage =>
      agent != 'shell' &&
      (state == ChatState.waiting || state == ChatState.asked);

  /// The user can change a task's instructions without editing its details.
  String get firstMessageText => preface ?? prompt;

  /// Replaces the opening while keeping task details, if stored separately.
  String promptWith(String text) {
    final opening = text.trim();
    final before = preface?.trim();
    if (before == null) return opening;
    final prefix = '$before\n\n';
    final task = before.isNotEmpty && prompt.startsWith(prefix)
        ? prompt.substring(prefix.length)
        : prompt;
    return opening.isEmpty ? task : '$opening\n\n$task';
  }

  /// Whether it can be a chat at all: one begun as one, wherever it is now.
  bool get talks => agent == 'claude' || agent == 'codex';

  /// Its program is running: it takes keys.
  bool get live => _isLive(state);

  static bool _isLive(ChatState state) =>
      state == ChatState.running ||
      state == ChatState.asking ||
      state == ChatState.idle ||
      state == ChatState.finished ||
      state == ChatState.yourTurn ||
      state == ChatState.limited;

  String get automaticTitle {
    final opening = prompt.trim();
    return chatTitleFromMessage(
      opening.isEmpty ? firstMessageExcerpt : opening,
    );
  }

  String get name {
    final custom = title.trim();
    return custom.isEmpty ? automaticTitle : custom;
  }

  /// [c] as it is once moved: said here at once, so the screen follows the
  /// tap, not the worker's word on it.
  Chat._moved(Chat c, bool toChat)
    : this(
        id: c.id,
        workerId: c.workerId,
        agent: c.agent,
        title: c.title,
        model: c.model,
        effort: c.effort,
        dir: c.dir,
        permission: c.permission,
        plugins: c.plugins,
        skills: c.skills,
        rules: c.rules,
        allowSets: c.allowSets,
        roles: c.roles,
        prompt: c.prompt,
        preface: c.preface,
        firstMessageExcerpt: c.firstMessageExcerpt,
        taskUuid: c.taskUuid,
        state: c.state,
        note: c.note,
        cols: c.cols,
        rows: c.rows,
        session: c.session,
        updatedAt: c.updatedAt,
        readSeq: c.readSeq,
        createdAt: c.createdAt,
        inChat: toChat,
        usage: c.usage,
        account: c.account,
        pinnedAt: c.pinnedAt,
        muted: c.muted,
        carryOn: c.carryOn,
        projectId: c.projectId,
        projectName: c.projectName,
        projectColour: c.projectColour,
        parentId: c.parentId,
        context: c.context,
        notes: c.notes,
      );

  /// [c] pinned [at], or unpinned for null: said here at once, as a move.
  Chat._pinned(Chat c, DateTime? at)
    : this(
        id: c.id,
        workerId: c.workerId,
        agent: c.agent,
        title: c.title,
        model: c.model,
        effort: c.effort,
        dir: c.dir,
        permission: c.permission,
        plugins: c.plugins,
        skills: c.skills,
        rules: c.rules,
        allowSets: c.allowSets,
        roles: c.roles,
        prompt: c.prompt,
        preface: c.preface,
        firstMessageExcerpt: c.firstMessageExcerpt,
        taskUuid: c.taskUuid,
        state: c.state,
        note: c.note,
        cols: c.cols,
        rows: c.rows,
        session: c.session,
        updatedAt: c.updatedAt,
        readSeq: c.readSeq,
        createdAt: c.createdAt,
        inChat: c.inChat,
        usage: c.usage,
        account: c.account,
        pinnedAt: at,
        muted: c.muted,
        carryOn: c.carryOn,
        projectId: c.projectId,
        projectName: c.projectName,
        projectColour: c.projectColour,
        parentId: c.parentId,
        context: c.context,
        notes: c.notes,
      );

  /// [c] muted or not: said here at once, as a pin.
  Chat._muted(Chat c, bool muted)
    : this(
        id: c.id,
        workerId: c.workerId,
        agent: c.agent,
        title: c.title,
        model: c.model,
        effort: c.effort,
        dir: c.dir,
        permission: c.permission,
        plugins: c.plugins,
        skills: c.skills,
        rules: c.rules,
        allowSets: c.allowSets,
        roles: c.roles,
        prompt: c.prompt,
        preface: c.preface,
        firstMessageExcerpt: c.firstMessageExcerpt,
        taskUuid: c.taskUuid,
        state: c.state,
        note: c.note,
        cols: c.cols,
        rows: c.rows,
        session: c.session,
        updatedAt: c.updatedAt,
        readSeq: c.readSeq,
        createdAt: c.createdAt,
        inChat: c.inChat,
        usage: c.usage,
        account: c.account,
        pinnedAt: c.pinnedAt,
        muted: muted,
        carryOn: c.carryOn,
        projectId: c.projectId,
        projectName: c.projectName,
        projectColour: c.projectColour,
        parentId: c.parentId,
        context: c.context,
        notes: c.notes,
      );

  factory Chat.fromJson(Map json) {
    final chat = ChatOverview(json);
    return Chat(
      id: chat.id,
      workerId: chat.workerId,
      agent: chat.agent,
      title: chat.title,
      model: chat.model,
      effort: json['effort'] as String?,
      dir: chat.dir,
      permission: json['permission'] as String?,
      plugins: json['plugins'] == null ? null : _strings(json['plugins']),
      skills: _strings(json['skills']),
      rules: [
        for (final r in json['rules'] as List? ?? const [])
          if (r is Map)
            (name: '${r['name'] ?? ''}', body: '${r['body'] ?? ''}'),
      ],
      allowSets: _strings(json['allow_sets']),
      roles: _strings(json['roles']),
      prompt: chat.prompt,
      preface: json['preface'] as String?,
      firstMessageExcerpt: chat.firstMessageExcerpt,
      taskUuid: json['task_uuid'] as String?,
      state: ChatState.fromWire(chat.state) ?? ChatState.asked,
      note: json['note'] as String?,
      cols: json['cols'] as int? ?? 80,
      rows: json['rows'] as int? ?? 24,
      session: json['session'] as String?,
      updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
      readSeq: json['read_seq'] as int?,
      createdAt: switch (json['created_at']) {
        final String at => DateTime.parse(at).toLocal(),
        _ => null,
      },
      inChat: chat.mode == 'chat',
      usage: ChatUsage.of(json['usage']),
      account: json['account'] as String?,
      pinnedAt: switch (json['pinned_at']) {
        final String at => DateTime.parse(at).toLocal(),
        _ => null,
      },
      muted: json['muted'] == true,
      carryOn: json['carry_on'] == true,
      projectId: chat.projectId,
      // The list reads only these two of the project (`ChatListSource`).
      projectName: switch (json['project']) {
        {'name': final String name} when name.isNotEmpty => name,
        _ => switch (json['project_name']) {
          final String name when name.isNotEmpty => name,
          _ => null,
        },
      },
      projectColour: switch (json['project']) {
        {'colour': final String colour} => colour,
        _ => json['project_colour'] as String?,
      },
      parentId: chat.parentId,
      context: json['context'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
    );
  }

  int get _listPriority => pinned
      ? 0
      : switch (state) {
          ChatState.asking || ChatState.yourTurn => 1,
          ChatState.running => 2,
          ChatState.limited => 3,
          ChatState.asked || ChatState.waiting || ChatState.idle => 4,
          ChatState.finished || ChatState.ended || ChatState.failed => 5,
        };

  /// The list puts pinned chats and chats needing attention first. A
  /// turn ending updates the chat's timestamp, bringing it to the top
  /// of its group.
  static List<Chat> listOrder(Iterable<Chat> chats) =>
      chats.toList()..sort(_compareListOrder);

  static int _compareListOrder(Chat a, Chat b) {
    final priority = a._listPriority.compareTo(b._listPriority);
    if (priority != 0) return priority;
    if (a.pinned && b.pinned) {
      final pinned = b.pinnedAt!.compareTo(a.pinnedAt!);
      if (pinned != 0) return pinned;
    }
    final recent = b.updatedAt.compareTo(a.updatedAt);
    return recent != 0 ? recent : a.id.compareTo(b.id);
  }

  /// [chats], in [listOrder], with each subchat under the chat it is part
  /// of, and how deep: a family goes where its first member in that order
  /// would, so a subchat asking for the user brings its parent up with it.
  /// A subchat whose parent isn't among them stands alone.
  static List<(Chat, int)> families(Iterable<Chat> chats) {
    final ordered = chats.toList();
    // The list service already sends chats in display order. Other callers
    // can still pass a subset or an arbitrary order.
    for (var i = 1; i < ordered.length; i++) {
      if (_compareListOrder(ordered[i - 1], ordered[i]) > 0) {
        ordered.sort(_compareListOrder);
        break;
      }
    }
    final there = {for (final c in ordered) c.id};
    final under = <String, List<Chat>>{};
    final tops = <Chat>[];
    for (final c in ordered) {
      final parent = c.parentId;
      if (parent != null && parent != c.id && there.contains(parent)) {
        (under[parent] ??= []).add(c);
      } else {
        tops.add(c);
      }
    }
    final rank = {for (final (i, c) in ordered.indexed) c.id: i};
    final best = <String, int>{};
    int bestOf(Chat c, Set<String> seen) => best[c.id] ??= [
      rank[c.id]!,
      for (final sub in under[c.id] ?? const <Chat>[])
        if (seen.add(sub.id)) bestOf(sub, seen),
    ].reduce(min);
    for (final c in tops) {
      bestOf(c, {c.id});
    }
    tops.sort((a, b) => best[a.id]!.compareTo(best[b.id]!));
    final out = <(Chat, int)>[];
    final placed = <String>{};
    void place(Chat c, int depth) {
      if (!placed.add(c.id)) return;
      out.add((c, depth));
      for (final sub in under[c.id] ?? const <Chat>[]) {
        place(sub, depth + 1);
      }
    }

    for (final c in tops) {
      place(c, 0);
    }
    // None the server would keep, but a loop is listed, not lost.
    for (final c in ordered) {
      place(c, 0);
    }
    return out;
  }
}

/// Opens an HTTP(S) [url] in the browser.
/// False if nothing would open it.
Future<bool> openPage(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  if (onDesktop) return Desktop.open(url);
  try {
    return await const MethodChannel(
          'caldo/updates',
        ).invokeMethod<bool>('open', {'url': url}) ??
        false;
  } on PlatformException {
    return false;
  }
}

List<String> _strings(Object? list) => [
  for (final s in list as List? ?? const []) '$s',
];

/// An interrupted Create left a chat with different text or settings.
/// It is listed under its original ID, separate from the unsent draft.
class DraftChatConflict implements Exception {
  const DraftChatConflict();
}

/// The account's workers and chats, read from the server while the Agents
/// tab is on show and kept up by realtime. Saved conversations remain available
/// if the server is slow or unreachable.
class Agents extends ChangeNotifier {
  Agents._();
  static final instance = Agents._();

  List<AgentWorker> workers = const [];
  List<Chat> chats = const [];
  List<AgentRule> rules = const [];

  /// What Claude may do unasked in every chat (`agent_allows`), oldest
  /// first: Claude Code's own allow rules.
  List<String> allows = const [];

  /// Allow rules kept under a name, chosen for a chat ([AllowSet]), by
  /// name.
  List<AllowSet> allowSets = const [];

  /// What a chat is given ([AgentRole]), by name.
  List<AgentRole> roles = const [];

  /// Subscriptions kept for roles ([KeptSubscription]), by name.
  List<KeptSubscription> subscriptions = const [];
  List<AgentProject> projects = const [];
  List<AgentAccount> accounts = const [];
  bool loaded = false;
  Object? error;
  bool _checkingWorkers = false;
  bool get recheckingWorkers => _checkingWorkers;
  int _loadRevision = 0;

  /// How much of each chat is unread on this account, for the list.
  final unread = ChatUnread();

  late final taskDrafts = AgentTaskDrafts(
    AppDatabase.instance,
    () => chatCacheOwner(_client),
  );
  bool get canDraftTask => _client?.auth.currentUser != null;

  final _drafts = <String, ValueNotifier<String>>{};
  final _attachmentDrafts = <String, ValueNotifier<List<Attachment>>>{};
  final _replyDrafts = <String, ValueNotifier<ChatQuote?>>{};
  final _failedReplies = <String, ValueNotifier<List<FailedChatReply>>>{};

  /// Unsent text kept on this device while the app is open.
  ValueNotifier<String> draftOf(String chat) =>
      _drafts.putIfAbsent(chat, () => ValueNotifier(''));

  ValueNotifier<List<Attachment>> attachmentDraftOf(String chat) =>
      _attachmentDrafts.putIfAbsent(chat, () => ValueNotifier(const []));

  ValueNotifier<ChatQuote?> replyDraftOf(String chat) =>
      _replyDrafts.putIfAbsent(chat, () => ValueNotifier(null));

  ValueNotifier<List<FailedChatReply>> failedRepliesOf(String chat) =>
      _failedReplies.putIfAbsent(chat, () => ValueNotifier(const []));

  SupabaseClient? get _client => clientForTest ?? Account.instance.client;

  @visibleForTesting
  SupabaseClient? clientForTest;

  bool get signedIn => signedInForTest ?? _client != null;

  /// Lets a test draw the list of chats without a server to sign in to.
  @visibleForTesting
  bool? signedInForTest;

  /// Hears what [change] would write, for a test without a server.
  @visibleForTesting
  Future<void> Function(String chat, Map<String, Object?> fields)?
  changeForTest;

  late final _watch = AgentsWatch(
    accountChanges: Listenable.merge([
      Account.instance.email,
      Account.instance.server,
    ]),
    client: () => _client,
    refresh: ({required recheckWorkers}) {
      if (recheckWorkers && _readingAhead && _isListClient(_client)) return;
      unawaited(load(recheckWorkers: recheckWorkers));
    },
    readProjects: () => unawaited(loadProjects()),
    changed: _heardRow,
    reloadAccounts: _reloadAccounts,
    redraw: notifyListeners,
  );

  late final _taskDelivery = TaskDispatchDelivery(
    AppDatabase.instance,
    client: () => _client,
    sync: Sync.instance,
  );
  Map<String, TaskDispatch> get _taskRequests => _taskDelivery.requests;

  /// Starts only from the accepted foreground engine.
  void enableTaskDispatches() =>
      _taskDelivery.watch(Account.instance.email, _resumeTaskDispatches);

  void _resumeTaskDispatches() => unawaited(_restoreTaskDispatches());

  Future<void> _restoreTaskDispatches() => _taskDelivery.restore(
    retire: (ids) {
      for (final id in ids) {
        _unmade.remove(id);
        _chatRows.remove(id);
        _forgetChat(id);
      }
      _chatsFromRows();
      notifyListeners();
    },
    show: (request) {
      final id = request.id;
      if (!_chatRows.containsKey(id)) {
        if (request.failure case final reason?) {
          _showOpening({
            ...request.chat,
            'state': 'failed',
            'note': reason,
          }, const []);
        } else if (!request.cancelled) {
          _showOpening(request.chat, const []);
        }
      }
      if (request.failure == null && !_openings.writing(id)) _make(id);
    },
  );

  ChatOutbox? _box;
  ChatOutbox? get _outbox => _box?.active == true ? _box : null;
  bool _keepMessages = false;
  Future<void>? _restoringBox;

  void enableChatOutbox() {
    if (_keepMessages) return;
    _keepMessages = true;
    Account.instance.email.addListener(_bindMessages);
    Account.instance.server.addListener(_bindMessages);
    _bindMessages();
  }

  void _bindMessages() {
    if (_outbox == null && _client != null) unawaited(_load(ahead: true));
    if (_client == null) _retireMessages();
  }

  void _retireMessages() {
    _wakes.clear();
    _box?.close();
    _box = null;
    _restoringBox = null;
    _unmade.removeWhere(
      (_, opening) => opening.client != null && !_openings.owns(opening),
    );
  }

  @visibleForTesting
  void disableChatOutbox() {
    Account.instance.email.removeListener(_bindMessages);
    Account.instance.server.removeListener(_bindMessages);
    _keepMessages = false;
    _retireMessages();
  }

  Future<void> _restoreMessages(SupabaseClient client) async {
    final box = _box = ChatOutbox(
      client,
      () => _client,
      _retryPost,
      notifyListeners,
    );
    final savedWorkers = await box.restore();
    if (!box.active) return;
    if (workers.isEmpty && savedWorkers.isNotEmpty) {
      box.offline = true;
      _workerRows.addAll({
        for (final row in savedWorkers) row['id'] as String: row,
      });
      _workersFromRows();
    }
    for (final post in box.posts) {
      final id = post.chat;
      if (post.opening) {
        _showOpening(post.restoreOpening(), const []);
      } else {
        final title = chatTitleFromMessage(post.message);
        _sendQueue.restore(
          post,
          _uploads.references(id, post.files),
          title.isEmpty ? null : title,
        );
        final row = _chatRows[id];
        if (row != null) _replaceChat(id, _chatFromRow(row));
      }
    }
    if (chats.isNotEmpty) loaded = true;
    notifyListeners();
    box.flush();
  }

  bool canQueueOpening(AgentKind kind) =>
      _outbox != null && kind.held && kind.talks && _queuesAgent(kind.id);

  static bool _queuesAgent(String agent) =>
      agent == 'codex' || agent == 'claude';

  /// Resolve only the IDs saved on Create. A failed catalog read must
  /// leave the opening ahead of its messages for the next outbox pass.
  Future<bool> _resolvePolicy(
    ChatOutbox box,
    ChatPost post,
    PendingOpening opening,
    ChatPolicy policy,
  ) async {
    final made = {...opening.made};
    final accountId = made['account'] as String?;
    final initial = post.options;
    post.options = null;
    final (options, accountsReady) = await (
      policy.needsOptions ? initial ?? readChatOptions() : Future.value(null),
      accountId == null ? Future.value(true) : readAccounts(),
    ).wait;
    if (!box.active ||
        box.first(post.chat) != post ||
        !accountsReady ||
        options != null && !policy.ready(options)) {
      return false;
    }
    final login = account(accountId);
    if (accountId != null &&
        (login == null ||
            !login.ready ||
            login.workerId != made['worker_id'] ||
            login.agent != made['agent'])) {
      final failed = {
        ...opening.row,
        'state': 'failed',
        'note': S.current.launchChanged,
      };
      _openings.replaceRow(post.chat, failed);
      _shown(post.chat, failed);
      return false;
    }
    final picked = policy.pickRules(rules);
    final selected = policy.pickRoles(roles);
    final sets = policy.pickSets(allowSets);
    made.remove('rules');
    made.remove('roles');
    made.remove('allow_sets');
    made.addAll({
      if (picked.isNotEmpty)
        'rules': [
          for (final rule in picked) {'name': rule.name, 'body': rule.body},
        ],
      if (selected.isNotEmpty) 'roles': selected,
      if (sets.isNotEmpty) 'allow_sets': sets,
      'prompt': policy.takesPrompt
          ? firstMessage('', [
              ...picked,
              for (final rule in rulesOfRoles(selected))
                if (!picked.contains(rule)) rule,
            ])
          : '',
    });
    if (!await box.resolve(post, made)) return false;
    final row = {
      ...made,
      'created_at': opening.row['created_at'],
      'updated_at': opening.row['updated_at'],
    };
    _openings.replaceRow(post.chat, row, fields: made);
    _shown(post.chat, row);
    return true;
  }

  Future<void> _retryPost(ChatPost post) async {
    final box = _outbox;
    final id = post.chat;
    if (box == null) return;
    if (_sendQueue.pending(id) case final pending?) {
      await pending;
      if (!box.active || box.first(id) != post) return;
    }
    if (_deleting.contains(id)) return;
    if (post.opening) {
      final opening = _unmade[id];
      if (opening == null || !_openings.owns(opening)) return;
      Future<void> publish() async {
        if (post.policy case final policy?) {
          if (!await _resolvePolicy(box, post, opening, policy)) return;
        }
        final resolved = _unmade[id];
        if (!box.active || box.first(id) != post || resolved == null) return;
        try {
          final result = await _openings.publishDraft(resolved.made);
          if (!box.active || box.first(id) != post) return;
          box.offline = false;
          if (result.conflict) throw const DraftChatConflict();
          await box.remove(post);
          if (!box.active) return;
          _unmade.remove(id);
          _lines[id]?.join();
          _shown(id, result.row);
          _rememberChat(id);
        } catch (error) {
          if (!box.active) return;
          if (temporaryChatError(error)) {
            box.offline = true;
            return;
          }
          final failed = {...resolved.row, 'state': 'failed', 'note': '$error'};
          _openings.replaceRow(id, failed);
          _shown(id, failed);
          await box.remove(post);
        }
      }

      _openings.launch(id, publish, retryable: true);
      return _openings.ready(id);
    }
    try {
      await _sendLine(id, post.message, files: post.files, retry: post);
    } catch (_) {
      if (!box.active || box.first(id) == post) return;
      final failed = failedRepliesOf(id);
      failed.value = [
        ...failed.value,
        (text: post.message, quote: null, at: null, files: post.files),
      ];
    }
  }

  /// A stopped agent can wake only after the original send succeeds. A
  /// locally staged line never asks for a future Start on reconnect.
  bool queuesMessages(Chat chat) =>
      _outbox != null &&
      chat.inChat &&
      chat.talks &&
      !_taskRequests.containsKey(chat.id);

  bool canLaunch(String chat) =>
      !_deleting.contains(chat) &&
      canStartAgain(chat) &&
      _outbox?.waiting(chat) != true &&
      !(_outbox?.offline ?? false);

  // Opening the tab can join the read started by the outbox or on resume.
  bool _readingAhead = false;

  void readAhead({bool resumed = false}) {
    if (_watch.watching || _client == null) return;
    if (_isListClient(_client) && (_readingAhead || loaded && !resumed)) return;
    if (resumed) loaded = false;
    unawaited(_load(ahead: true));
  }

  /// Kept up to date while anything is looking: the tab, an open chat.
  void watch() => _watch.watch();

  void unwatch() => _watch.unwatch();

  /// The rows [chats] and [workers] were made from, by id, so a change
  /// heard by realtime is laid over the row it changes. A row's large
  /// values left as they were may not come with the change at all.
  final Map<String, Map<String, dynamic>> _chatRows = {};
  final Map<String, Map<String, dynamic>> _workerRows = {};

  // The list and the first message's Realtime echo can still be on
  // their way when Start returns. A waiting row predating that transition
  // must not put Start back on the screen.
  bool _predatesStart(ChatListRow row) {
    final state = row['state'];
    if (state != 'waiting' && state != 'ended' && state != 'failed') {
      return false;
    }
    final id = row['id'];
    final current = _chatRows[id];
    if (current == null ||
        state == current['state'] ||
        _unmade.containsKey(id)) {
      return false;
    }
    final at = DateTime.tryParse('${row['updated_at']}');
    final known = DateTime.tryParse('${current['updated_at']}');
    // Worker recovery can end a chat without changing its activity time.
    if (at == null || known == null) return state == 'waiting';
    return state == 'waiting' ? !at.isAfter(known) : at.isBefore(known);
  }

  /// A chat or worker changed, as realtime tells it: put in place from what
  /// came with it. Every change used to read every worker and two hundred
  /// whole chats again, in every app watching — on each heartbeat and each
  /// turn of each chat.
  void _changed(
    Map<String, Map<String, dynamic>> rows,
    PostgresChangePayload change,
  ) {
    if (_outbox case final box? when box.offline) {
      box.offline = false;
      box.flush();
      _announceRows();
    }
    final isChat = identical(rows, _chatRows);
    final deleted = change.eventType == PostgresChangeEvent.delete;
    final row = deleted ? change.oldRecord : change.newRecord;
    final id = row['id'];
    if (id is! String) return _watch.refreshSoon();
    try {
      final was = rows[id];
      if (deleted) {
        if (isChat) {
          _forgotDuringRead?.add(id);
          _forgetChat(id);
        }
        rows.remove(id);
      } else {
        if (isChat) {
          if (_predatesStart(row)) return;
          _history.changed(id, row);
        }
        // An update of a row not read yet may omit fields that did not change.
        if (was == null && change.eventType == PostgresChangeEvent.update) {
          if (isChat &&
              row['project_id'] is String &&
              row.containsKey('project')) {
            _history.reopen(row['project_id'] as String);
          }
          return _watch.refreshSoon();
        }
        final merged = {...?was, ...row};
        // Realtime sends the snapshot, list reads send its two aliases.
        // Keep the aliases current even when the project is cleared.
        if (isChat && row.containsKey('project')) {
          final snapshot = row['project'] as Map?;
          merged['project_name'] = snapshot?['name'];
          merged['project_colour'] = snapshot?['colour'];
        }
        // Realtime DELETE lacks the inbox key. The same transaction
        // updates the held chat even when its title stays the same.
        if (isChat &&
            (merged['state'] == 'waiting' || merged['state'] == 'new')) {
          if (row.containsKey('files') && _firstFiles.containsKey(id)) {
            _firstFiles[id] = Future.value(
              (row['files'] as List? ?? const []).whereType<Map>().toList(),
            );
          }
          for (final feed in _talking[id] ?? const <TalkFeed>{}) {
            unawaited(feed.readQueued(held: true));
          }
        }
        if (mapEquals(was, merged)) return;
        rows[id] = merged;
      }
      if (isChat) {
        final next = deleted ? null : _chatFromRow(rows[id]!);
        _replaceChat(id, next);
        if (next != null && _talking.containsKey(id)) _rememberChat(id);
        _unreadChanges.add(id);
      } else {
        workers = [
          for (final worker in workers)
            if (worker.id != id) worker,
          if (!deleted) AgentWorker.fromJson(rows[id]!),
        ]..sort((a, b) => a.name.compareTo(b.name));
      }
      _announceRows();
    } catch (_) {
      // A row this app cannot read: the whole list, read afresh, says.
      _watch.refreshSoon();
    }
  }

  /// Keep untouched chat objects and their order when a single row changes.
  void _replaceChat(String id, Chat? next) {
    final updated = [...chats];
    final old = updated.indexWhere((chat) => chat.id == id);
    if (next != null &&
        next.live &&
        (next.agent == 'shell' || next.inChat && next.talks) &&
        (old < 0 ||
            !updated[old].live ||
            next.state == ChatState.running &&
                updated[old].state != ChatState.running)) {
      _lines[id]?.local.programStarted();
    }
    if (old >= 0) {
      if (next != null && Chat._compareListOrder(updated[old], next) == 0) {
        updated[old] = next;
        chats = updated;
        return;
      }
      updated.removeAt(old);
    }
    if (next != null) {
      var low = 0;
      var high = updated.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        if (Chat._compareListOrder(updated[middle], next) < 0) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      updated.insert(low, next);
    }
    chats = updated;
  }

  final _unreadChanges = <String>{};
  bool _announcingRows = false;

  void _announceRows() {
    if (_announcingRows) return;
    _announcingRows = true;
    final client = _client;
    scheduleMicrotask(() {
      _announcingRows = false;
      final changed = {..._unreadChanges};
      _unreadChanges.clear();
      if (!_isListClient(client) || !identical(client, _client)) return;
      if (changed.isNotEmpty) {
        _publishWidgetChats();
        unawaited(
          unread.update(
            client,
            chats,
            changed: {for (final id in changed) id: chat(id)},
          ),
        );
      }
      notifyListeners();
    });
  }

  /// A change to the `chats` or `workers` table, as realtime would hand it.
  @visibleForTesting
  void heard(String table, PostgresChangePayload change) =>
      _heardRow(table, change);

  void _heardRow(String table, PostgresChangePayload change) =>
      _changed(table == 'chats' ? _chatRows : _workerRows, change);

  void _workersFromRows() =>
      workers = [for (final r in _workerRows.values) AgentWorker.fromJson(r)]
        ..sort((a, b) => a.name.compareTo(b.name));

  void _chatsFromRows() => chats = Chat.listOrder([
    for (final r in _chatRows.values) _chatFromRow(r),
  ]);

  Chat _chatFromRow(Map<String, dynamic> row) {
    final id = row['id'] as String;
    final chat = Chat.fromJson(row);
    _sendQueue.observe(id, chat._statusMark);
    if (ChatOverview(row).firstMessageExcerpt.trim().isNotEmpty) {
      _sendQueue.confirmFirstTitle(id);
    } else if (_sendQueue.firstTitle(id) case final title?) {
      return Chat.fromJson({...row, 'first_message_excerpt': title});
    }
    return chat;
  }

  void _publishWidgetChats() {
    final client = _client;
    final user = client?.auth.currentUser?.id;
    bool current() => _isListClient(client) && identical(client, _client);
    if (user == null || !current()) return;
    unawaited(
      TodayWidget.publishChats(
        user: user,
        current: current,
        chats: chats.map((chat) => (id: chat.id, title: chat.name)),
      ),
    );
  }

  SupabaseClient? _listClient;
  ChatListSource? _listSource;
  String? _listAccount;
  var _history = ChatListHistory();
  Future<List<ChatListRow>>? _cacheListRead;
  bool _cacheListLoaded = false;
  final _savedChats = <String, ChatListRow>{};
  final _forgotWhileRestoring = <String>{};
  Set<String>? _forgotDuringRead;

  bool openedPull(String chat) => switch (_chatRows[chat]?['chat_pulls']) {
    final List rows => rows.isNotEmpty,
    _ => false,
  };

  bool get loadingOlderChats => _history.loading;

  bool _isListClient(SupabaseClient? client) =>
      identical(_listClient, client) &&
      _listAccount == client?.auth.currentUser?.id;

  bool hasOlderChats({String? project}) =>
      _isListClient(_client) && _history.hasOlder(project);

  ChatMessageSearch? searchMessages(
    String query,
    String? project,
    VoidCallback changed,
  ) {
    final client = _client;
    if (client == null || query.isEmpty) return null;
    return ChatMessageSearch(client, query, project, changed);
  }

  bool ownsSearch(ChatMessageSearch search) =>
      identical(search.client, _client) && search.current;

  /// A message can belong to a chat outside every loaded list page.
  /// Only add that chat to the list when the reader chooses the result.
  Future<Chat?> chatForMessage(ChatMessageSearch search, String id) =>
      readChat(id, search: search);

  final _chatLookups = <Object, String>{};

  /// A notification or a task can also open a chat outside the list.
  Future<Chat?> readChat(String id, {ChatMessageSearch? search}) async {
    final client = _client;
    final history = _history;
    bool current() =>
        identical(history, _history) &&
        identical(client, _client) &&
        !_deleting.contains(id) &&
        (search == null || ownsSearch(search));
    if (client == null || !current()) return null;
    final known = chat(id);
    if (known != null) return known;
    if (!_isListClient(client)) return null;
    final lookup = Object();
    _chatLookups[lookup] = id;
    late final List<ChatListRow> rows;
    try {
      rows = await ChatListSource(client).readHistory([id]);
      if (!current() ||
          !_isListClient(client) ||
          !_chatLookups.containsKey(lookup)) {
        return null;
      }
    } finally {
      _chatLookups.remove(lookup);
    }
    if (chat(id) case final newer?) return newer;
    if (rows.isEmpty) return null;
    final row = rows.single;
    final found = _chatFromRow(row);
    _chatRows[id] = row;
    _history.visit(id);
    _replaceChat(id, found);
    _unreadChanges.add(id);
    _announceRows();
    return found;
  }

  /// Fetches one page from a stable key, keeping already displayed chats
  /// while the normal list refresh continues to read the head of the list.
  Future<void> loadOlderChats({String? project}) async {
    if (!hasOlderChats(project: project)) return;
    final history = _history;
    final request = history.begin(project);
    if (request == null) return;
    final client = _listClient!;
    notifyListeners();
    try {
      final rows = await ChatListSource(client).readOlder(request);
      if (!identical(history, _history) || !_isListClient(_client)) return;
      final page = history.accept(request, rows);
      final added = <String, Chat>{};
      for (final row in page) {
        final merged = request.reconcile(row);
        if (merged == null) continue;
        final id = row['id'] as String;
        if (!_chatRows.containsKey(id)) {
          added[id] = _chatFromRow(merged);
          _chatRows[id] = merged;
        }
        history.visit(id);
      }
      if (added.isNotEmpty) {
        chats = Chat.listOrder([...chats, ...added.values]);
        unawaited(unread.update(client, chats, changed: added));
      }
    } finally {
      history.finish(request);
      if (identical(history, _history)) notifyListeners();
    }
  }

  void _forgetChat(String id) {
    _chatLookups.removeWhere((_, chat) => chat == id);
    _cancelWake(id);
    if (_prepared.remove(id) case final line?) _release(id, line);
    _lines[id]?.local.close();
    _sendQueue.forget(id);
    if (_outbox case final box? when box.has(id)) unawaited(box.forget(id));
    _history.forget(id);
    _savedChats.remove(id);
    if (ChatHistoryCache.instance.enabled && !_cacheListLoaded) {
      _forgotWhileRestoring.add(id);
    }
    final client = _listClient;
    if (client == null || !_isListClient(_client)) return;
    for (final feed in _talking[id] ?? const <TalkFeed>{}) {
      feed.retireCache();
    }
    TalkFeed.forgetCached(client, id);
  }

  void _rememberChat(String id) {
    if (!ChatHistoryCache.instance.enabled ||
        !_isListClient(_client) ||
        _unmade.containsKey(id)) {
      return;
    }
    final owner = chatCacheOwner(_listClient);
    final row = _chatRows[id];
    if (owner != null && row != null) {
      // Reopening offline should keep an accepted title, never an upload
      // preview. Leave the live row untouched until the server confirms it.
      final title = _sendQueue.firstTitle(id, savedOnly: true);
      final saved = title != null && chatTitleFromRow(row).isEmpty
          ? {...row, 'first_message_excerpt': title}
          : row;
      unawaited(ChatHistoryCache.instance.rememberChat(owner, id, saved));
    }
  }

  Future<void> _restoreChatList(
    SupabaseClient client,
    bool Function() current,
  ) async {
    if (_cacheListLoaded) return;
    final owner = chatCacheOwner(client);
    if (owner == null) return;
    final rows = await (_cacheListRead ??= ChatHistoryCache.instance.readChats(
      owner,
    ));
    if (!current()) return;
    _cacheListLoaded = true;
    _cacheListRead = null;
    for (final row in rows) {
      final id = row['id'];
      if (id is! String ||
          _chatRows.containsKey(id) ||
          _forgotWhileRestoring.contains(id)) {
        continue;
      }
      try {
        Chat.fromJson(row);
        chatListKey(row);
      } on TypeError {
        continue;
      }
      // Each saved row dates from the last time that particular chat
      // was open. Check its ID without publishing a partial list.
      _savedChats[id] = row;
      _history.visit(id);
    }
    _forgotWhileRestoring.clear();
  }

  void _showSavedChats() {
    if (_savedChats.isEmpty) return;
    for (final MapEntry(:key, :value) in _savedChats.entries) {
      _chatRows.putIfAbsent(key, () => value);
    }
    _savedChats.clear();
    _chatsFromRows();
  }

  Future<void> load({bool recheckWorkers = false}) =>
      _load(recheckWorkers: recheckWorkers);

  Future<void> _load({bool recheckWorkers = false, bool ahead = false}) async {
    final revision = ++_loadRevision;
    _readingAhead = ahead;
    final client = _client;
    final account = client?.auth.currentUser?.id;
    if (!_isListClient(client)) {
      prepareShells(const []);
      _sendQueue.retireOtherAccounts();
      _retireMessages();
      error = null;
      for (final line in _lines.values) {
        if (!identical(line.client, client) || !line.sameAccount) {
          line.local.close();
        }
      }
      if (_listClient != null) {
        final owner = _taskDelivery.scope?.owner;
        _chatRows.removeWhere(
          (id, _) => owner == null || _taskRequests[id]?.owner != owner,
        );
      }
      if (_listAccount != null &&
          (_listAccount != account ||
              _listClient?.storage.url != client?.storage.url)) {
        chats = const [];
        workers = const [];
        accounts = const [];
        rules = const [];
        roles = const [];
        allowSets = const [];
        subscriptions = const [];
        projects = const [];
        _workerRows.clear();
      }
      if (chats.isEmpty) loaded = false;
      _deleting = {};
      _indexedChats = null;
      _listClient = client;
      _listSource = client == null ? null : ChatListSource(client);
      _listAccount = account;
      unread.bind(client);
      _history = ChatListHistory();
      _cacheListRead = null;
      _cacheListLoaded = false;
      _savedChats.clear();
      _forgotWhileRestoring.clear();
    }
    if (client == null) {
      unawaited(unread.update(null, const []));
      _checkingWorkers = false;
      loaded = true;
      // Watching begins while a screen is built, as below: a form opened
      // from a screen listening already marked that one mid-build.
      scheduleMicrotask(notifyListeners);
      return;
    }
    if ((recheckWorkers || !loaded) && !_checkingWorkers) {
      _checkingWorkers = true;
      // A screen can start watching while it is being built.
      scheduleMicrotask(() {
        if (_checkingWorkers) notifyListeners();
      });
    }
    bool current() => revision == _loadRevision && _isListClient(_client);
    if (_keepMessages && account != null) {
      try {
        await (_restoringBox ??= _restoreMessages(client));
      } catch (failure) {
        if (!current()) return;
        _retireMessages();
        _readingAhead = false;
        error = failure;
        _checkingWorkers = false;
        loaded = true;
        notifyListeners();
        return;
      }
      if (!current()) return;
    }
    // Begun here and not on the server as the read begins: it may answer
    // from before their rows went up, though they are there by the time it
    // does.
    final begun = {..._unmade.keys};
    // The workers are a row or two: whether each chat's computer is there
    // is said as soon as they are read, not once every chat is.
    Future<void> readWorkers() async {
      late final List<Map<String, dynamic>> rows;
      try {
        rows = await AgentCatalogSource(client).readWorkerRows();
      } catch (error) {
        if (current() && temporaryChatError(error)) _outbox?.offline = true;
        rethrow;
      }
      if (!current()) return;
      _outbox?.offline = false;
      _workerRows
        ..clear()
        ..addAll({for (final r in rows) r['id'] as String: r});
      _workersFromRows();
      _outbox?.rememberWorkers(rows).ignore();
      if (_checkingWorkers) {
        _checkingWorkers = false;
        notifyListeners();
      }
    }

    final listSource = _listSource!;

    // A reconnect may have missed updates or deletions in older pages.
    // Recheck one slice per refresh, rotating by insertion order.
    final checked = <String, ChatListRow?>{};
    ChatListRow? known(String id) => _chatRows[id] ?? _savedChats[id];
    // Private feeds can outlive their page in the list. Check those rows by
    // ID before treating their absence as a deletion.
    Iterable<String> openChats() => _lines.keys.where((id) {
      final line = _lines[id]!;
      final prepared = identical(line, _prepared[id]) ? 1 : 0;
      return line.holders > prepared && _chatRows.containsKey(id);
    });
    Timer? fallback;
    Future<List<Map<String, dynamic>>?> readHistory() async {
      if (ChatHistoryCache.instance.enabled) {
        await _restoreChatList(client, current);
      }
      if (!current()) return null;
      // A stalled connection must not lock people out of offline chats.
      if (ahead || !loaded || _savedChats.isNotEmpty) {
        fallback = Timer(const Duration(seconds: 3), () {
          if (!current()) return;
          _readingAhead = false;
          if (_savedChats.isEmpty && (loaded || chats.isEmpty)) return;
          _showSavedChats();
          loaded = true;
          notifyListeners();
        });
      }
      final ids = {
        ...openChats().where((id) => !_unmade.containsKey(id)),
        ..._history.nextRefresh,
      };
      for (final id in ids.take(ChatListHistory.pageSize)) {
        checked[id] = known(id);
      }
      if (checked.isEmpty) return null;
      try {
        return await listSource.readHistory(checked.keys.toList());
      } catch (_) {
        // A refresh of the visible head can still succeed.
        return null;
      }
    }

    // A reply from before a committed delete can arrive after it.
    final forgotten = _forgotDuringRead = <String>{};
    final accountRead = readAccounts();
    try {
      final (_, rows, history) = await (
        readWorkers(),
        listSource.readHead(),
        readHistory(),
      ).wait;
      if (!current()) return;
      ChatListRow latest(ChatListRow row) =>
          _predatesStart(row) ? _chatRows[row['id']]! : row;
      final head = {
        for (final row in [...rows.recent, ...rows.open])
          if (!forgotten.contains(row['id'])) row['id'] as String: latest(row),
      };
      final found = {
        for (final row in history ?? const <ChatListRow>[])
          row['id'] as String: latest(row),
      };
      for (final MapEntry(key: id, value: was) in checked.entries) {
        if (forgotten.contains(id)) continue;
        // A live update since the reads began wins over both.
        if (!identical(known(id), was) || _unmade.containsKey(id)) {
          if (_chatRows[id] case final newer?) head[id] = newer;
          continue;
        }
        if (history == null) continue;
        if (head[id] ?? found[id] case final row?) {
          _chatRows[id] = row;
          _history.revisit(id);
          if (_talking.containsKey(id)) _rememberChat(id);
        } else {
          _forgetChat(id);
          _chatRows.remove(id);
        }
      }
      _history.advanceHead(rows.recent);
      // A chat begun here may not have reached the server when this read
      // started. Include feeds opened during the read, too.
      for (final id in {
        ...begun,
        ..._unmade.keys,
        ..._history.visited,
        ...openChats(),
      }) {
        if (_chatRows[id] case final row?) head.putIfAbsent(id, () => row);
      }
      _chatRows
        ..clear()
        ..addAll(head);
      // Keep unchecked older conversations available for offline use
      // until their turn in the bounded history refresh.
      _savedChats.removeWhere((id, _) => _chatRows.containsKey(id));
      _chatsFromRows();
      _publishWidgetChats();
      unawaited(unread.update(client, chats, live: true));
      error = null;
      _outbox?.flush();
    } catch (e) {
      if (!current()) return;
      error = e;
      _showSavedChats();
    } finally {
      fallback?.cancel();
      if (identical(_forgotDuringRead, forgotten)) _forgotDuringRead = null;
    }
    _readingAhead = false;
    _checkingWorkers = false;
    loaded = true;
    notifyListeners();
    await accountRead;
  }

  /// Read again after an account changed, even if a previous snapshot was
  /// already on its way when the worker published the change.
  Future<void> _reloadAccounts(bool Function() current) async {
    final client = _client;
    final owner = client?.auth.currentUser?.id;
    final reading = _readingAccounts;
    if (reading != null &&
        identical(reading.client, client) &&
        reading.owner == owner) {
      await reading.future;
    }
    if (current()) {
      await readAccounts();
    }
  }

  ({SupabaseClient client, String? owner, Future<bool> future})?
  _readingAccounts;

  /// A form confirming its chosen account can share the list's pending read.
  Future<bool> readAccounts() {
    final client = _client;
    if (client == null) return Future.value(false);
    final owner = client.auth.currentUser?.id;
    final reading = _readingAccounts;
    if (reading != null &&
        identical(reading.client, client) &&
        reading.owner == owner) {
      return reading.future;
    }
    late final Future<bool> future;
    future = _fetchAccounts(client, owner).whenComplete(() {
      if (identical(_readingAccounts?.future, future)) _readingAccounts = null;
    });
    _readingAccounts = (client: client, owner: owner, future: future);
    return future;
  }

  Future<bool> _fetchAccounts(SupabaseClient client, String? owner) async {
    bool current() =>
        identical(_client, client) && client.auth.currentUser?.id == owner;
    try {
      final snapshot = await AgentCatalogSource(client).readAccounts();
      if (!current()) return false;
      accounts = snapshot;
    } catch (_) {
      return false;
    }
    notifyListeners();
    return true;
  }

  AgentAccount? account(String? id) =>
      accounts.where((a) => a.id == id).firstOrNull;

  /// The accounts [worker] runs [agent] under, its own first.
  List<AgentAccount> accountsOf(String? worker, String agent) => [
    for (final a in accounts)
      if (a.workerId == worker && a.agent == agent) a,
  ];

  /// The account [chat] runs under: the one chosen, else its worker's
  /// own.
  AgentAccount? accountOf(Chat chat) =>
      account(chat.account) ??
      accountsOf(chat.workerId, chat.agent).where((a) => a.main).firstOrNull;

  /// A new account of [agent] on [worker], signed into there: the worker
  /// begins at once, and the row says where to sign in.
  Future<AgentAccount> addAccount({
    required String worker,
    required String agent,
    String name = '',
  }) async {
    final row = await _client!
        .from('agent_accounts')
        .insert({'worker_id': worker, 'agent': agent, 'name': name.trim()})
        .select()
        .single();
    final made = AgentAccount.fromJson(row);
    accounts = [...accounts, made];
    notifyListeners();
    return made;
  }

  Future<void> _changeAccount(String id, Map<String, Object?> fields) async {
    final row = await _client!
        .from('agent_accounts')
        .update(fields)
        .eq('id', id)
        .select()
        .single();
    final changed = AgentAccount.fromJson(row);
    accounts = [
      for (final a in accounts)
        if (a.id == id) changed else a,
    ];
    notifyListeners();
  }

  Future<void> renameAccount(String id, String name) =>
      _changeAccount(id, {'name': name.trim()});

  /// Claude's code from the sign-in page, for its worker to type in.
  Future<void> loginCode(String id, String code) =>
      _changeAccount(id, {'login_code': code.trim()});

  /// Signed into afresh: after a failure, or once signed out.
  Future<void> signInAgain(String id) => _changeAccount(id, {
    'state': 'new',
    'note': null,
    'login_url': null,
    'login_hint': null,
  });

  /// Gone here and, signed out of, from its worker; its chats go on under
  /// the worker's own.
  Future<void> removeAccount(String id) async {
    await _client!.from('agent_accounts').delete().eq('id', id);
    accounts = [
      for (final a in accounts)
        if (a.id != id) a,
    ];
    notifyListeners();
  }

  /// Read the catalogs when configuring a chat so other tabs can load separately.
  Future<ChatOptions> readChatOptions() async {
    final (rules, allowSets, roles) = await (
      loadRules(),
      loadAllowSets(),
      loadRoles(),
    ).wait;
    return (rules: rules, allowSets: allowSets, roles: roles);
  }

  /// Read when configuring chats and kept by this device's own edits: rules
  /// change seldom, and never on their own.
  Future<bool> loadRules() async {
    final client = _client;
    if (client == null) return false;
    try {
      final owner = client.auth.currentUser?.id;
      final snapshot = await AgentCatalogSource(client).readRules();
      if (!identical(_client, client) || client.auth.currentUser?.id != owner) {
        return false;
      }
      rules = snapshot;
      notifyListeners();
      return true;
    } catch (_) {
      // The form can retry without losing the last displayed choices.
      return false;
    }
  }

  AgentRule? rule(String id) => rules.where((r) => r.id == id).firstOrNull;

  /// [name] and [body] as rule [id], or as a new rule without one.
  Future<void> saveRule({
    String? id,
    required String name,
    required String body,
    String opening = '',
  }) async {
    final fields = {
      'name': name,
      'body': body,
      // Left out unless there is or was one, so a server without the
      // column still keeps rules that have none.
      if (opening.isNotEmpty || (rule(id ?? '')?.opening ?? '').isNotEmpty)
        'opening': opening,
    };
    final query = id == null
        ? _client!.from('agent_rules').insert(fields)
        : _client!.from('agent_rules').update(fields).eq('id', id);
    final saved = AgentRule.fromJson(await query.select().single());
    rules = [
      for (final r in rules)
        if (r.id != saved.id) r,
      saved,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    notifyListeners();
  }

  Future<void> removeRule(String id) async {
    await _client!.from('agent_rules').delete().eq('id', id);
    rules = [
      for (final r in rules)
        if (r.id != id) r,
    ];
    notifyListeners();
  }

  /// Read when watching begins and kept by this device's own edits.
  Future<void> loadProjects() async {
    final client = _client;
    if (client == null) return;
    try {
      final owner = client.auth.currentUser?.id;
      final rows = await AgentCatalogSource(client).readProjects();
      if (!identical(client, _client) || client.auth.currentUser?.id != owner) {
        return;
      }
      projects = _byName(rows);
      notifyListeners();
    } catch (_) {
      // A server without the table yet: no projects to choose.
    }
  }

  AgentProject? project(String? id) =>
      id == null ? null : projects.where((p) => p.id == id).firstOrNull;

  /// Project edits from other devices aren't streamed. After a worker
  /// round trip, refresh just this project without overwriting a concurrent edit.
  Future<bool> refreshProject(String id) async {
    final client = _client;
    if (client == null) return false;
    final owner = client.auth.currentUser?.id;
    final before = project(id);
    try {
      final current = await AgentCatalogSource(client).readProject(id);
      if (!identical(_client, client) ||
          client.auth.currentUser?.id != owner ||
          !identical(before, project(id))) {
        return false;
      }
      projects = _byName([
        for (final p in projects)
          if (p.id != id) p,
        ?current,
      ]);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The server finds the whole family, including parents or children
  /// beyond the pages on this device. Keep newer status and title edits.
  Future<void> setChatProject(String chat, AgentProject? project) async {
    final client = _client!;
    final owner = client.auth.currentUser?.id;
    bool current() =>
        identical(client, _client) && client.auth.currentUser?.id == owner;
    await _madeFirst(chat);
    if (!current()) return;
    final Map<String, dynamic> result;
    try {
      result = await client.rpc<Map<String, dynamic>>(
        'set_chat_project',
        params: {
          'p_chat': chat,
          'p_project': project?.id,
          'p_sources': project?.sources,
        },
      );
    } on PostgrestException catch (error) {
      // Retry with fresh folder choices after a remote edit or deletion.
      if (current() && error.code == '22023' && project != null) {
        await refreshProject(project.id);
      }
      rethrow;
    }
    if (!current()) return;
    final ids = (result['ids'] as List).cast<String>();
    final fields = <String, dynamic>{
      'project_id': project?.id,
      'project_name': result['name'],
      'project_colour': result['colour'],
    };
    final changed = <String, Chat>{};
    for (final id in ids) {
      _history.changed(id, {'project': null, ...fields});
      final row = _chatRows[id] ?? _savedChats[id];
      if (row == null) {
        if (project != null) _history.reopen(project.id);
        continue;
      }
      final updated = {...row, ...fields}..remove('project');
      if (_savedChats.containsKey(id)) _savedChats[id] = updated;
      if (_chatRows.containsKey(id)) {
        _chatRows[id] = updated;
        changed[id] = _chatFromRow(updated);
        if (_talking.containsKey(id)) _rememberChat(id);
      }
    }
    chats = [for (final c in chats) changed[c.id] ?? c];
    notifyListeners();
  }

  /// The current project's words for the local preview only. Openings
  /// carry its ID so neither the server nor the outbox gets another copy.
  Map<String, Object?> snapshotOf(AgentProject project) {
    final parts = projectContextParts(
      name: project.name,
      instructions: project.instructions,
      info: project.context,
    );
    return {
      'name': parts.name,
      'colour': project.colour,
      if (parts.instructions.isNotEmpty) 'instructions': parts.instructions,
      'context': parts.sections,
      'sources': ProjectSources.of(project),
    };
  }

  /// What [chat] is told at each start ([contextText]), as this device
  /// has it: its project's words, the chats it is part of and its own.
  /// Only the project file's path is left out, a few words of the
  /// worker's.
  String? startContextOf(Chat chat) {
    final project = this.project(chat.projectId);
    final parents = <Map<String, Object?>>[];
    final seen = {chat.id};
    var up = this.chat(chat.parentId ?? '');
    while (up != null && seen.add(up.id) && parents.length < 20) {
      parents.insert(0, {
        'id': up.id,
        'title': up.title,
        'context': up.context,
        'notes': up.notes,
      });
      up = this.chat(up.parentId ?? '');
    }
    return contextText(
      project == null ? null : snapshotOf(project),
      parents,
      chat.context,
      chat.notes,
    );
  }

  /// [projects] as the list shows them: by name.
  static List<AgentProject> _byName(List<AgentProject> projects) =>
      projects
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// An open form may outlive several agent edits. Skip untouched info
  /// and guard an intentional replacement with the version on screen.
  Future<AgentProject> saveProject({
    AgentProject? original,
    required String name,
    String? colour,
    String context = '',
    String? instructions,
    List<String> sources = const [],
    String by = 'app',
  }) async {
    final fields = {
      'name': name,
      'colour': colour,
      if (original == null || original.context.trim() != context)
        'context': context,
      'instructions': ?instructions,
      'sources': sources,
      'changed_by': by,
    };
    return _writeProject(original, fields);
  }

  Future<AgentProject> _writeProject(
    AgentProject? original,
    Map<String, Object?> fields,
  ) async {
    final client = _client!;
    final owner = client.auth.currentUser?.id;
    final table = client.from('agent_projects');
    final Map<String, dynamic>? row;
    if (original == null) {
      row = await table.insert(fields).select().single();
    } else {
      var update = table.update(fields).eq('id', original.id);
      if (fields.containsKey('context')) {
        update = update.eq('version', original.version);
      }
      row = (await update.select()).singleOrNull;
    }
    if (!identical(client, _client) || client.auth.currentUser?.id != owner) {
      throw StateError('The account changed.');
    }
    if (row == null) {
      await refreshProject(original!.id);
      throw StateError(S.current.launchChanged);
    }
    final saved = AgentProject.fromJson(row);
    projects = _byName([
      for (final p in projects)
        if (p.id != saved.id) p,
      saved,
    ]);
    notifyListeners();
    return saved;
  }

  /// Project [project]'s info written as [info]: every chat in it is told
  /// it from its next start, and those running are started again with it
  /// once their turn is done, as with changed settings.
  Future<void> setProjectInfo(
    AgentProject project,
    String info, {
    String by = 'app',
  }) async {
    await _writeProject(project, {'context': info.trim(), 'changed_by': by});
    await retuneProject(project.id);
  }

  /// Project [project]'s instructions, the user's own, written as [text]:
  /// told to its chats as its info is.
  Future<void> setProjectInstructions(AgentProject project, String text) async {
    // Only them: its info may have been changed by an agent since read.
    await _writeProject(project, {'instructions': text.trim()});
    await retuneProject(project.id);
  }

  /// Project [id]'s last versions, the latest first.
  Future<List<ProjectVersion>> projectVersions(String id) async {
    return AgentCatalogSource(_client!).readProjectVersions(id);
  }

  /// [project]'s info made [version]'s words again, as a new version.
  Future<void> restoreProject(AgentProject project, ProjectVersion version) =>
      setProjectInfo(project, version.context, by: 'restore');

  /// The running chats of project [id] started again with its info as it
  /// is now, once their turn is done.
  Future<void> retuneProject(String id) => _retuneAll([
    for (final c in chats)
      if (c.projectId == id && c.live) c.id,
  ]);

  /// [chat]'s own context written as [text]; its program, and those of
  /// its subchats, which have all it has, started again with it.
  Future<void> setContext(Chat chat, String text) async {
    await change(chat.id, {'context': text.trim()});
    await _retuneAll([
      for (final c in subchatsOf(chat.id))
        if (c.live) c.id,
    ]);
  }

  /// Read when the allow rules are shown and kept by this device's edits.
  Future<void> loadAllows() async {
    final client = _client;
    if (client == null) return;
    try {
      allows = await AgentCatalogSource(client).readAllows();
      notifyListeners();
    } catch (_) {
      // A server without the table yet, or offline: as they were.
    }
  }

  /// [rule] allowed to every Claude chat from its next start. Allowed
  /// from a command [chat] was refused, that chat is started again with
  /// it once its turn is done and told to try again.
  Future<void> allow(String rule, {String? chat, TalkFeed? over}) async {
    rule = rule.trim();
    if (rule.isEmpty) return;
    if (!allows.contains(rule)) {
      try {
        await _client!.from('agent_allows').insert({'rule': rule});
      } on PostgrestException catch (e) {
        // Allowed already, from another device.
        if (e.code != '23505') rethrow;
      }
      allows = [...allows, rule];
      notifyListeners();
    }
    if (chat == null) return;
    await _in(chat, 'settings');
    await line(chat, 'I allowed `$rule` for you. Try it again.', over: over);
  }

  Future<void> disallow(String rule) async {
    await _client!.from('agent_allows').delete().eq('rule', rule);
    allows = [
      for (final a in allows)
        if (a != rule) a,
    ];
    notifyListeners();
  }

  /// Read as [allows] are.
  Future<bool> loadAllowSets() async {
    final client = _client;
    if (client == null) return false;
    try {
      final owner = client.auth.currentUser?.id;
      final snapshot = _setsByName(
        await AgentCatalogSource(client).readAllowSets(),
      );
      if (!identical(_client, client) || client.auth.currentUser?.id != owner) {
        return false;
      }
      allowSets = snapshot;
      notifyListeners();
      return true;
    } catch (_) {
      // A server without the table yet, or offline: as they were.
      return false;
    }
  }

  AllowSet? allowSet(String id) =>
      allowSets.where((a) => a.id == id).firstOrNull;

  /// [name] and [rules] as set [id], or as a new set without one. Chats
  /// that have it are given its rules from their next start.
  Future<AllowSet> saveAllowSet({
    String? id,
    required String name,
    required List<String> rules,
  }) async {
    final fields = {
      'name': name.trim(),
      'rules': [
        for (final r in rules.map((r) => r.trim()).toSet())
          if (r.isNotEmpty) r,
      ],
    };
    final query = id == null
        ? _client!.from('agent_allow_sets').insert(fields)
        : _client!.from('agent_allow_sets').update(fields).eq('id', id);
    final saved = AllowSet.fromJson(await query.select().single());
    allowSets = _setsByName([
      for (final a in allowSets)
        if (a.id != saved.id) a,
      saved,
    ]);
    notifyListeners();
    return saved;
  }

  Future<void> removeAllowSet(String id) async {
    await _client!.from('agent_allow_sets').delete().eq('id', id);
    allowSets = [
      for (final a in allowSets)
        if (a.id != id) a,
    ];
    notifyListeners();
  }

  static List<AllowSet> _setsByName(List<AllowSet> sets) =>
      sets
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Roles and the subscriptions kept for them, read as [allowSets] are.
  Future<bool> loadRoles() async {
    final client = _client;
    if (client == null) return false;
    try {
      final owner = client.auth.currentUser?.id;
      final snapshot = await AgentCatalogSource(client).readRoles();
      if (!identical(_client, client) || client.auth.currentUser?.id != owner) {
        return false;
      }
      roles = snapshot.roles;
      subscriptions = _keptByName(snapshot.subscriptions);
      notifyListeners();
      return true;
    } catch (_) {
      // A server without the tables yet, or offline: as they were.
      return false;
    }
  }

  AgentRole? role(String id) => roles.where((r) => r.id == id).firstOrNull;

  KeptSubscription? keptSubscription(String id) =>
      subscriptions.where((k) => k.id == id).firstOrNull;

  /// The rules of [ids]' roles, each once, as the worker tells them.
  List<AgentRule> rulesOfRoles(Iterable<String> ids) => [
    for (final rule in rules)
      if (ids.any((id) => role(id)?.rules.contains(rule.id) ?? false)) rule,
  ];

  /// Role [id] as given, or a new one without one. Chats that have it are
  /// given its rules and sets from their next start, its subscriptions at
  /// once (by the server).
  Future<AgentRole> saveRole({
    String? id,
    required String name,
    required List<String> rules,
    required List<String> allowSets,
    required List<String> subscriptions,
  }) async {
    final fields = {
      'name': name.trim(),
      'rules': rules,
      'allow_sets': allowSets,
      'subscriptions': subscriptions,
    };
    final query = id == null
        ? _client!.from('agent_roles').insert(fields)
        : _client!.from('agent_roles').update(fields).eq('id', id);
    final saved = AgentRole.fromJson(await query.select().single());
    roles = [
      for (final r in roles)
        if (r.id != saved.id) r,
      saved,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    notifyListeners();
    return saved;
  }

  Future<void> removeRole(String id) async {
    await _client!.from('agent_roles').delete().eq('id', id);
    roles = [
      for (final r in roles)
        if (r.id != id) r,
    ];
    notifyListeners();
  }

  /// Kept subscription [id] as given, or a new one without one.
  Future<KeptSubscription> saveKeptSubscription({
    String? id,
    required String name,
    String? target,
    required List<String> events,
    String note = '',
  }) async {
    final fields = {
      'name': name.trim(),
      'target': target,
      'events': events,
      'note': note.trim().isEmpty ? null : note.trim(),
    };
    final query = id == null
        ? _client!.from('agent_subscriptions').insert(fields)
        : _client!.from('agent_subscriptions').update(fields).eq('id', id);
    final saved = KeptSubscription.fromJson(await query.select().single());
    subscriptions = _keptByName([
      for (final k in subscriptions)
        if (k.id != saved.id) k,
      saved,
    ]);
    notifyListeners();
    return saved;
  }

  Future<void> removeKeptSubscription(String id) async {
    await _client!.from('agent_subscriptions').delete().eq('id', id);
    subscriptions = [
      for (final k in subscriptions)
        if (k.id != id) k,
    ];
    notifyListeners();
  }

  static List<KeptSubscription> _keptByName(List<KeptSubscription> kept) =>
      kept
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// [chat]'s notes, its agent's own, written as [text]: told to it, and
  /// to its subchats, from their next start.
  Future<void> setNotes(Chat chat, String text) async {
    await change(chat.id, {'notes': text.trim()});
    await _retuneAll([
      for (final c in subchatsOf(chat.id))
        if (c.live) c.id,
    ]);
  }

  Future<void> _retuneAll(List<String> ids) async {
    for (final id in ids) {
      try {
        await _in(id, 'settings');
      } on PostgrestException catch (e) {
        // A server not yet taking the word: told at its next start.
        if (e.code != '23514') rethrow;
      }
    }
  }

  /// Project [id] deleted; its chats keep what they were told.
  Future<void> removeProject(String id) async {
    await _client!.from('agent_projects').delete().eq('id', id);
    projects = [
      for (final p in projects)
        if (p.id != id) p,
    ];
    notifyListeners();
  }

  Future<List<ProjectFolder>> projectFolders(
    String worker,
    AgentProject project, {
    Map<String, Object?>? choices,
  }) async {
    final row = await _askWorker(
      worker,
      ProjectSources.request(project, choices: choices),
      timeout: choices == null
          ? const Duration(seconds: 30)
          : const Duration(minutes: 12),
    );
    return ProjectFolder.decode(project, row['files']);
  }

  Future<FolderListing> browseProjectFolder(
    String worker,
    AgentProject project,
    String source,
    String path,
  ) async {
    final row = await _askWorker(
      worker,
      ProjectSources.request(project, browse: {'source': source, 'path': path}),
    );
    return FolderListing.decode(source, row['files']);
  }

  /// The `CLAUDE.md` and memory files on [worker] for [project]'s folders,
  /// offered as starting material for project info.
  Future<List<ContextFile>> readContext(
    String worker,
    AgentProject project,
  ) async {
    final mapped =
        this.worker(worker)?.projectSources != null ||
        project.sources.any((s) => !ProjectSources.legacy(s));
    final row = await _askWorker(worker, {
      'kind': 'read',
      'sources': mapped
          ? [
              for (final folder in await projectFolders(worker, project))
                if (folder.ready) folder.path,
            ]
          : ProjectSources.of(project),
    });
    return [
      for (final f in row['files'] as List? ?? const [])
        ContextFile.fromJson(f as Map),
    ];
  }

  /// [fields] asked of [worker], and the row it answered on: what is
  /// asked is on its disk, so it is asked on a row of its own, as its
  /// accounts are. Throws a [TimeoutException] if it doesn't answer.
  Future<Map<String, dynamic>> _askWorker(
    String worker,
    Map<String, Object?> fields, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final client = _client!;
    final ask = await client
        .from('agent_context_asks')
        .insert({'worker_id': worker, ...fields})
        .select('id')
        .single();
    final id = ask['id'] as String;
    try {
      // Answered in well under a second by a worker that is there; one
      // whose realtime dropped it finds it at its next look, 15s on.
      final until = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(until)) {
        await Future<void>.delayed(
          timeout > const Duration(minutes: 1)
              ? const Duration(seconds: 1)
              : const Duration(milliseconds: 250),
        );
        final row = await client
            .from('agent_context_asks')
            .select('files, error, done_at')
            .eq('id', id)
            .maybeSingle();
        if (row == null) break;
        if (row['done_at'] == null) continue;
        return switch (row['error']) {
          final String error => throw StateError(error),
          _ => row,
        };
      }
      throw TimeoutException('No answer from the worker');
    } finally {
      unawaited(_putAway(id));
    }
  }

  Future<void> _putAway(String ask) async {
    try {
      await _client?.from('agent_context_asks').delete().eq('id', ask);
    } catch (_) {
      // Its worker puts it away, a minute on.
    }
  }

  /// The latest chat a task was done in, if any.
  Future<String?> chatOfTask(String taskUuid) async {
    final owner = _taskDelivery.scope?.owner;
    for (final request in _taskRequests.values) {
      if (request.owner == owner &&
          request.task == taskUuid &&
          !request.cancelled &&
          request.failure == null &&
          _chatRows.containsKey(request.id)) {
        return request.id;
      }
    }
    final rows = await _client
        ?.from('chats')
        .select('id')
        .eq('task_uuid', taskUuid)
        .order('created_at', ascending: false)
        .limit(1);
    return rows == null || rows.isEmpty ? null : rows.first['id'] as String;
  }

  // Keep live rows for the outgoing route and for rollback. Hide them from
  // lists even as a refresh or a worker update replaces the underlying rows.
  var _deleting = <String>{};
  bool deletingChat(String? id) => _deleting.contains(id);

  List<Chat> _listed = const [];
  List<Chat> get listedChats {
    if (_deleting.isEmpty) return chats;
    _indexChats();
    return _listed;
  }

  List<Chat>? _indexedChats;
  var _chatsById = <String, Chat>{};
  var _childrenById = <String, List<Chat>>{};

  void _indexChats() {
    if (identical(_indexedChats, chats)) return;
    _indexedChats = chats;
    _chatsById = {for (final chat in chats) chat.id: chat};
    _listed = _deleting.isEmpty
        ? chats
        : chats.where((chat) => !_deleting.contains(chat.id)).toList();
    _childrenById = {};
    for (final chat in _listed) {
      if (chat.parentId case final parent?) {
        (_childrenById[parent] ??= []).add(chat);
      }
    }
  }

  Chat? chat(String id) {
    _indexChats();
    return _chatsById[id];
  }

  List<Chat> childrenOf(String id) {
    _indexChats();
    return _childrenById[id] ?? const [];
  }

  AgentWorker? worker(String? id) =>
      workers.where((w) => w.id == id).firstOrNull;

  /// Whether this chat's computer has an agent that can start subchats.
  bool canStartSubchat(Chat? chat) =>
      worker(chat?.workerId)?.agents.any((agent) => agent.subchats) ?? false;

  /// A cached heartbeat can go stale while the app is out of view.
  bool checkingWorker(Chat chat) =>
      _checkingWorkers &&
      chat.workerId != null &&
      _tracksWorker(chat) &&
      worker(chat.workerId)?.online != true;

  bool _tracksWorker(Chat chat) =>
      chat.state != ChatState.ended && chat.state != ChatState.failed;

  /// [chat]'s computer, if it has stopped saying it is there: its chat
  /// then shows as offline rather than as it last stood — a chat left
  /// "Working" by a worker that died took messages that went nowhere and
  /// said nothing. An ended chat stays as it ended.
  AgentWorker? away(Chat chat) {
    if (!_tracksWorker(chat) || _checkingWorkers) return null;
    final w = worker(chat.workerId);
    return w == null || w.online ? null : w;
  }

  Future<Chat> start({
    required String worker,
    required String agent,
    String title = '',
    String? model,
    String? effort,
    String? dir,
    AgentProject? project,
    bool ownFolder = false,
    String? permission,
    List<String>? plugins,
    List<String> skills = const [],
    List<AgentRule> rules = const [],
    List<String> allowSets = const [],
    List<String> roles = const [],
    String prompt = '',
    String? task,
    Task? selectedTask,
    AgentTaskDraft? offlineTask,
    ChatPolicy? pendingPolicy,
    Future<ChatOptions>? options,
    String? taskAgentLabel,
    bool waitForTaskDate = false,
    String? account,
    int cols = 80,
    int rows = 24,
    bool inChat = false,
    bool waiting = false,
    String? preface,
    String? parent,
    List<Attachment> files = const [],
  }) async {
    // Named here, not by the server: the chat opens at once, and its row,
    // its photos and files before it, goes up behind it ([_make]).
    final id = offlineTask?.id ?? Sealing.uuid();
    final made = <String, Object?>{
      'id': id,
      'mode': inChat ? 'chat' : 'terminal',
      'worker_id': worker,
      'agent': agent,
      'title': title,
      'model': model,
      'effort': effort,
      'dir': dir,
      // Its own folder on its worker, made there, with its project's
      // folders in it; left out for the rest, so a server without the
      // columns still starts them.
      if (ownFolder) 'workspace': <String, Object?>{},
      'project_id': ?project?.id,
      'permission': permission,
      'plugins': plugins,
      'skills': skills,
      // Left out when none, so a server without the column still
      // starts a chat.
      if (rules.isNotEmpty)
        'rules': [
          for (final r in rules) {'name': r.name, 'body': r.body},
        ],
      // Its permission sets, read by its worker as it starts: left out
      // when none, as rules are.
      if (allowSets.isNotEmpty) 'allow_sets': allowSets,
      if (roles.isNotEmpty) 'roles': roles,
      'prompt': offlineTask == null
          ? prompt
          : [
              if (prompt.trim().isNotEmpty) prompt,
              offlineTask.message,
            ].join('\n\n'),
      // A task sent from Schedule or the calendar: the list marks the
      // chat as its task's, and the task's form opens it.
      'task_uuid': ?task,
      // A task chat can wait for its due date. Without a task, it waits
      // until started by hand ([startNow]).
      if (waiting) 'state': 'waiting',
      if (selectedTask != null && waitForTaskDate) 'wait_for_task_date': true,
      // Opening instructions for a task chat. Its worker can put the
      // task as it is at launch after these words.
      'preface': ?preface,
      // A subchat: its worker places it in its parent's folder and begins
      // it from what was said there.
      'parent_id': ?parent,
      // Left out for the worker's own, so a server without the column
      // still starts a chat.
      'account': ?account,
      // The worker titles the chat in it, not in the message's.
      'language': S.current.code,
      'cols': cols.clamp(10, 500),
      'rows': rows.clamp(5, 300),
    };
    if (offlineTask != null) {
      taskDrafts.checkOwner(offlineTask);
      final kind = this
          .worker(worker)
          ?.agents
          .where((a) => a.id == agent)
          .firstOrNull;
      if (!waiting ||
          kind?.takesDraftTask != true ||
          task != null ||
          selectedTask != null ||
          parent != null ||
          files.isNotEmpty ||
          offlineTask.message.trim().isEmpty) {
        throw StateError('Choose an agent that can wait for Start.');
      }
      final (:row, :conflict) = await _openings.publishDraft(made);
      taskDrafts.checkOwner(offlineTask);
      final created = _chatFromRow(row);
      _chatRows[id] = row;
      _history.visit(id);
      _replaceChat(id, created);
      _rememberChat(id);
      notifyListeners();
      if (conflict) throw const DraftChatConflict();
      await taskDrafts.remove(offlineTask);
      taskDrafts.checkOwner(offlineTask);
      return created;
    }
    if (selectedTask != null) {
      final scope = _taskDelivery.scope;
      if (scope == null) throw StateError('Sign in before assigning a task.');
      final request = await _taskDelivery.db.queueTaskDispatch(
        owner: scope.owner,
        selected: selectedTask,
        label: taskAgentLabel!,
        chat: made,
      );
      if (scope != _taskDelivery.scope) {
        throw StateError('The account changed before task dispatch.');
      }
      _taskRequests[request.id] = request;
      final shown = chat(request.id) ?? _showOpening(request.chat, const []);
      if (!_openings.writing(request.id)) _make(request.id);
      return shown;
    }
    final box = _outbox;
    if (box != null &&
        waiting &&
        inChat &&
        _queuesAgent(agent) &&
        task == null &&
        files.isEmpty) {
      await box.save(ChatPost.waiting(made, pendingPolicy, options));
      if (!box.active) throw StateError('The account changed.');
      final shown = _showOpening(made, files, project: project);
      box.flush();
      return shown;
    }
    if (pendingPolicy != null) throw StateError('The account changed.');
    final shown = _showOpening(made, files, project: project);
    _make(id);
    return shown;
  }

  Chat _showOpening(
    Map<String, Object?> made,
    List<Attachment> files, {
    AgentProject? project,
  }) {
    final id = made['id'] as String;
    final row = _openings.stage(made, files);
    if (project != null) {
      row['project_name'] = project.name;
      row['project_colour'] = project.colour;
    }
    // Known here, none or some: its opening shows the moment its chat
    // opens, not a read later — by which its worker may have begun it,
    // and an opening begun is no longer shown as held. Named as
    // [ChatFiles.upload] names them.
    _firstFiles[id] = Future.value(_uploads.references(id, files));
    _chatRows[id] = row;
    final chat = _chatFromRow(row);
    chats = Chat.listOrder([chat, ...chats.where((c) => c.id != id)]);
    notifyListeners();
    return chat;
  }

  late final _uploads = appChatUploads(() => _client);
  late final _openings = ChatOpenings(
    currentClient: () => _client,
    uploads: _uploads,
  );
  Map<String, PendingOpening> get _unmade => _openings.pending;
  final _cancelledOpenings = <String>{};

  void _make(String chat) => _openings.launch(
    chat,
    () => _send(chat),
    retryable: _taskRequests.containsKey(chat),
  );

  Future<void> _sendTask(TaskDispatch original) async {
    final id = original.id;
    final shown = _unmade[id]?.row;
    final scope = _taskDelivery.scope;
    if (scope == null ||
        scope.owner != original.owner ||
        original.failure != null) {
      return;
    }
    try {
      final row = await _taskDelivery.deliver(original, scope);
      _taskRequests.remove(id);
      if (scope != _taskDelivery.scope) return;
      _unmade.remove(id);
      if (row != null) _lines[id]?.join();
      if (shown != null && identical(_chatRows[id], shown)) {
        _shown(
          id,
          row ??
              {
                ...shown,
                'state': 'ended',
                'note': 'The task changed before it could be sent.',
              },
        );
      }
      _taskDelivery.refreshSync(scope);
      if (await _taskDelivery.db.taskDispatch(original.owner, id) != null) {
        // A cancellation could have been committed while the create was
        // in flight. Let this send clear its slot, then settle the cancel.
        Timer.run(_resumeTaskDispatches);
      }
    } on TaskDispatchRefused catch (error) {
      final db = _taskDelivery.db;
      await db.rejectTaskDispatch(original, error.reason);
      final failed = await db.taskDispatch(original.owner, id);
      if (scope != _taskDelivery.scope) return;
      if (failed == null) {
        _taskRequests.remove(id);
      } else {
        _taskRequests[id] = failed;
        if (shown != null && identical(_chatRows[id], shown)) {
          _shown(id, {...shown, 'state': 'failed', 'note': error.reason});
        }
      }
    } catch (error) {
      if (scope == _taskDelivery.scope && shown != null) {
        final request = _unmade[id];
        if (request != null) {
          final failed = {...shown, 'state': 'failed', 'note': '$error'};
          _openings.replaceRow(id, failed);
          _shown(id, failed);
        }
      }
      rethrow;
    }
  }

  Future<void> _send(String chat) async {
    if (_taskRequests[chat] case final request?) return _sendTask(request);
    final unmade = _unmade[chat];
    if (unmade == null) return;
    final shown = unmade.row;
    Map<String, dynamic> row;
    try {
      row = await _openings.publish(
        chat,
        unmade,
        cancelled: () =>
            _cancelledOpenings.contains(chat) ||
            (_deleting.contains(chat) && unmade.made['state'] != 'waiting'),
      );
    } catch (error) {
      if (_openings.owns(unmade) && identical(_unmade[chat]?.row, shown)) {
        final failed = {...shown, 'state': 'failed', 'note': '$error'};
        _openings.replaceRow(chat, failed);
        _shown(chat, failed);
      }
      rethrow;
    }
    if (identical(_unmade[chat]?.row, shown)) _unmade.remove(chat);
    _uploads.release(unmade.files);
    if (!_openings.owns(unmade)) return;
    _lines[chat]?.join();
    if (identical(_chatRows[chat], shown)) _shown(chat, row);
  }

  void _shown(String chat, Map<String, dynamic> row) {
    final prior = _chatRows[chat];
    if (prior == null) return;
    if (row['project_id'] != null &&
        row['project_id'] == prior['project_id'] &&
        !row.containsKey('project') &&
        !row.containsKey('project_name')) {
      row['project_name'] = prior['project_name'];
      row['project_colour'] = prior['project_colour'];
    }
    _chatRows[chat] = row;
    if (_talking.containsKey(chat)) _rememberChat(chat);
    final changed = _chatFromRow(row);
    chats = Chat.listOrder([
      for (final c in chats)
        if (c.id == chat) changed else c,
    ]);
    notifyListeners();
  }

  /// Once [chat]'s row is on the server, if it was begun here: throws what
  /// kept it from going.
  Future<void> _madeFirst(String chat) async {
    await _openings.ready(chat);
    if (_outbox?.first(chat)?.opening == true ||
        (_outbox != null && _unmade[chat]?.row['state'] == 'failed')) {
      throw StateError('The chat is waiting for a connection.');
    }
    if (_taskRequests[chat]?.failure case final reason?) {
      throw StateError(reason);
    }
  }

  /// [ids]' rows on the server, those that could go.
  Future<void> _madeAll(Iterable<String> ids) => _openings.settled(ids);

  /// Keys as the terminal puts them out.
  Future<void> keys(String chat, String data) => _in(chat, 'keys', data: data);

  /// A message: pasted, then Enter — or, to a chat [over] its feed, said
  /// there at once as well as kept. The worker receives the message only
  /// after its [files] are uploaded.
  /// [onLocalMessage] receives the ID when the local echo is inserted.
  Future<void> line(
    String chat,
    String text, {
    TalkFeed? over,
    ReplyTarget? replyTo,
    List<Attachment> files = const [],
    ValueChanged<String>? onLocalMessage,
    bool releaseFiles = false,
    bool wakeAfterSend = false,
  }) async {
    await _sendLine(
      chat,
      text,
      over: over,
      replyTo: replyTo,
      files: files,
      releaseFiles: releaseFiles,
      wakeAfterSend: wakeAfterSend,
      onLocalMessage: onLocalMessage,
    );
  }

  Future<void> _sendLine(
    String chat,
    String text, {
    TalkFeed? over,
    ReplyTarget? replyTo,
    required List<Attachment> files,
    ValueChanged<String>? onLocalMessage,
    ChatPost? retry,
    bool releaseFiles = true,
    bool wakeAfterSend = false,
  }) async {
    final current = this.chat(chat);
    final box = _outbox;
    final post =
        retry ??
        (current != null && queuesMessages(current)
            ? ChatPost(
                chat,
                replyTo?.key(_key()) ?? _key(),
                text,
                files,
                DateTime.now(),
              )
            : null);
    final client = _client!;
    if (wakeAfterSend &&
        post != null &&
        retry == null &&
        pendingStart(chat) == null) {
      _wakes.add(post);
    }
    final copies = _uploads.remember(client, chat, files);
    final sent = _in(
      chat,
      'line',
      key: post?.key ?? replyTo?.key(_key()),
      post: post,
      retry: retry != null,
      data: text,
      over: over,
      onLocalMessage: onLocalMessage,
      files: _uploads.references(chat, files),
      prepare: files.isEmpty
          ? null
          : (uploaded) => _uploads.upload(
              client,
              chat,
              files,
              copies: copies,
              progress: uploaded,
            ),
    );
    _uploads.sending(client, chat, files, sent);
    try {
      await sent;
    } finally {
      if (post != null && _wakes.remove(post) && post.accepted && box!.active) {
        _wakeOnce(current!);
      }
    }
    if (releaseFiles && (post == null || !box!.contains(post))) {
      _uploads.release(files);
    }
    if (post != null && box!.active && box.has(chat)) notifyListeners();
  }

  // Only an original online send owns a wake. Explicit Start or Stop
  // supersedes all outstanding sends, including those from a closed route.
  final _wakes = <ChatPost>{};

  void _cancelWake(String chat) =>
      _wakes.removeWhere((post) => post.chat == chat);

  void _wakeOnce(Chat before) {
    final id = before.id;
    final current = chat(id);
    if (current == null ||
        current.state != before.state ||
        !current.inChat ||
        current.reportsStateAfter(before) ||
        pendingStart(id) != null ||
        !canLaunch(id)) {
      return;
    }
    if (current.state == ChatState.ended) {
      again(id, key: Sealing.uuid()).ignore();
    } else if (current.state == ChatState.waiting && current.taskUuid != null) {
      startNow(id).ignore();
    }
  }

  Future<void> deleteQueued(Chat chat, List<ChatItem> messages, TalkFeed over) {
    final client = _client!;
    final id = chat.id;
    final opening = messages.any(
      (item) => TalkFeed.pending(item) && item.id == 'u${Wire.openingKey}',
    );
    return _sendQueue.deleteQueued(
      id,
      messages,
      over: over,
      prompt: chat.prompt,
      preface: chat.preface,
      onSaved: (result) {
        _discardFiles(client, id, [
          for (final item in messages.where(TalkFeed.pending))
            ...(item.body['files'] as List? ?? const []).whereType<Map>(),
        ]);
        if (opening) _firstFiles[id] = Future.value(const []);
        final row = _chatRows[id];
        if (row == null || this.chat(id)?.canEditFirstMessage != true) return;
        final updated = {
          ...row,
          if (opening) ...{
            'prompt': result['prompt'],
            'preface': result['preface'],
            'files': null,
          },
          'first_message_excerpt': result['first_message_excerpt'],
        };
        _chatRows[id] = updated;
        _replaceChat(id, _chatFromRow(updated));
        _rememberChat(id);
        notifyListeners();
      },
    );
  }

  void _discardFiles(SupabaseClient client, String chat, Iterable<Map> files) {
    final user = client.auth.currentUser?.id;
    if (user == null) return;
    final gone = [
      for (final file in files)
        if (ChatFiles.objectId(chat, file['key']) != null)
          '$user/${file['key']}',
    ];
    if (gone.isNotEmpty) {
      unawaited(
        client.storage
            .from(ChatFiles.bucket)
            .remove(gone)
            .then((_) {}, onError: (Object _) {}),
      );
    }
  }

  Future<bool> editQueued(String chat, ChatItem item, String text) =>
      _sendQueue.editQueued(
        chat,
        item,
        text,
        onExcerpt: (excerpt) {
          final row = _chatRows[chat];
          if (row == null || row['first_message_seq'] != null) return;
          final updated = {...row, 'first_message_excerpt': excerpt};
          _chatRows[chat] = updated;
          _replaceChat(chat, _chatFromRow(updated));
          _rememberChat(chat);
          notifyListeners();
        },
      );

  /// [item], a message of the user's, edited to [text]: shown so at once
  /// [over] the chat's feed; its worker keeps the new words and tells the
  /// agent of the edit.
  Future<void> edit(
    String chat,
    ChatItem item,
    String text, {
    TalkFeed? over,
  }) async {
    if (text.trim().isEmpty || text == item.text) return;
    over?.edited(item.id, text);
    await _in(chat, 'edit', data: '${item.id} $text');
  }

  /// The most a file sent to a chat may be: the bucket's own limit.
  static const largestFile = ChatFiles.largestFile;

  /// [text] left for [chat]'s worker to say at [at]; [carryOn] if it is
  /// the chat carrying on after the usage limit, which its worker takes
  /// back if a turn goes through first.
  Future<LaterLine> later(
    String chat,
    String text,
    DateTime at, {
    ReplyTarget? replyTo,
    bool carryOn = false,
  }) async {
    await _madeFirst(chat);
    final row = await _client!
        .from('chat_later')
        .insert({
          'chat_id': chat,
          'data': text,
          'send_at': at.toUtc().toIso8601String(),
          'key':
              replyTo?.key(_key()) ?? '${carryOn ? CarryOn.key : ''}${_key()}',
        })
        .select('id, data, send_at, key')
        .single();
    return LaterLine.fromJson(row);
  }

  /// What is left for [chat] and not yet said, soonest first.
  Future<List<LaterLine>> laterOf(String chat) async {
    final rows = await _client!
        .from('chat_later')
        .select('id, data, send_at, key')
        .eq('chat_id', chat)
        .order('send_at', ascending: true);
    return [for (final row in rows) LaterLine.fromJson(row)];
  }

  /// [line] taken back; false if the worker has said it already.
  Future<bool> takeBack(LaterLine line) async {
    final gone = await _client!
        .from('chat_later')
        .delete()
        .eq('id', line.id)
        .select('id');
    return gone.isNotEmpty;
  }

  /// The pull requests [chat] opened (`chat_pulls`), newest first.
  Future<List<ChatPull>> pullsOf(String chat) async {
    final client = _client;
    if (client == null) return const [];
    final rows = await client
        .from('chat_pulls')
        .select('repo, number, url, created_at')
        .eq('chat_id', chat)
        .order('created_at', ascending: false);
    return [
      for (final row in rows)
        (
          repo: row['repo'] as String,
          number: row['number'] as int,
          url: row['url'] as String?,
          at: DateTime.tryParse('${row['created_at']}')?.toLocal(),
        ),
    ];
  }

  /// What [chat] is subscribed to, oldest first.
  Future<List<Subscription>> subscriptionsOf(String chat) async {
    final rows = await _client!
        .from('chat_subscriptions')
        .select()
        .eq('chat_id', chat)
        .order('id', ascending: true);
    return [for (final row in rows) Subscription.fromJson(row)];
  }

  /// [chat] subscribed to [repo]'s pull requests (null for all project repos), or
  /// subscription [id] changed — its repository with it, which starts
  /// what it has seen afresh.
  Future<void> subscribe(
    String chat, {
    int? id,
    String? repo,
    required List<String> events,
    String? note,
  }) async {
    final fields = {
      'target': repo,
      'events': events,
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
    };
    final table = _client!.from('chat_subscriptions');
    if (id == null) {
      await _madeFirst(chat);
      await table.insert({'chat_id': chat, ...fields});
      return;
    }
    final was = await table.select('target').eq('id', id).maybeSingle();
    await table
        .update({
          ...fields,
          if (was != null && was['target'] != repo) ...{
            'seen': null,
            'error': null,
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        })
        .eq('id', id);
  }

  Future<void> unsubscribe(int id) async =>
      _client!.from('chat_subscriptions').delete().eq('id', id);

  Future<void> resize(String chat, int cols, int rows) =>
      _in(chat, 'size', cols: cols.clamp(10, 500), rows: rows.clamp(5, 300));

  Future<void> stop(String chat) {
    _cancelWake(chat);
    return _in(chat, 'stop');
  }

  /// Cancels an opening that is still pending. If the worker already took
  /// it, a startup stop can be read before the program is launched.
  /// Returns whether the worker still has a Stop to process.
  Future<bool> stopStarting(
    String chat, {
    Future<bool>? startWrite,
    String? restartKey,
  }) async {
    _cancelWake(chat);
    final client = _client!;
    final owner = client.auth.currentUser?.id;
    bool active() =>
        identical(client, _client) && client.auth.currentUser?.id == owner;

    final opening = _unmade[chat];
    final targeted = restartKey != null && opening == null;
    final stopKey = _key();
    final stopData = targeted
        ? Wire.stopStartupOf(restartKey)
        : Wire.startupStop;
    Future<void> requestStop() {
      if (!active()) throw StateError('The account changed.');
      // A file upload ahead of ordinary input must not hold up this stop.
      return SupabaseChats(client).enqueue(
        ChatInput(chat: chat, kind: 'stop', key: stopKey, data: stopData),
      );
    }

    if (targeted) {
      _sendQueue.stopRestart(chat, restartKey);
      // A restart command may commit before its reply reaches the app.
      // Keep this cancellation out of ordinary inbox order so it cannot
      // be consumed ahead of the start it targets.
      final cancellationKey = _key();
      var cancellationSaved = false;
      try {
        await client.from('chat_in').insert({
          ...ChatInput(
            chat: chat,
            kind: 'stop',
            key: cancellationKey,
            data: stopData,
          ).toJson(),
          'delivery_issue': Wire.startupStop,
        });
        cancellationSaved = true;
      } on PostgrestException catch (error) {
        if ((error.code != 'PGRST204' && error.code != '42703') ||
            !error.message.contains('delivery_issue')) {
          rethrow;
        }
        // The legacy inbox only supports a Stop ordered after Start.
      }
      try {
        await startWrite;
      } catch (_) {
        // A lost response can conceal a committed start. Keep its saved
        // cancellation, or send an ordinary Stop on the legacy inbox.
        if (cancellationSaved) return false;
      }
      await requestStop();
      // The ordinary Stop now carries the same cancellation.
      if (cancellationSaved && active()) {
        await client
            .from('chat_in')
            .delete()
            .eq('chat_id', chat)
            .eq('key', cancellationKey);
      }
      return true;
    }

    final cancelInsert =
        opening != null &&
        _openings.owns(opening) &&
        !_taskRequests.containsKey(chat) &&
        opening.made['state'] != 'waiting';
    if (cancelInsert) _cancelledOpenings.add(chat);
    try {
      // A held Start already in flight can be claimed before its response
      // reaches the app. Leave the stop where the worker can see it first.
      final earlyStop =
          startWrite != null &&
          !cancelInsert &&
          this.chat(chat)?.state == ChatState.waiting;
      if (earlyStop) await requestStop();
      await startWrite?.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await _madeFirst(chat);
      if (!active()) throw StateError('The account changed.');
      // Once Start has settled, the server can cancel or enqueue under
      // the worker's claim lock. Never duplicate an early Stop.
      if (!earlyStop) {
        try {
          final result = await client.rpc<Map<String, dynamic>>(
            'stop_chat_opening',
            params: {'p_chat': chat, 'p_key': stopKey},
          );
          final current = _chatRows[chat];
          if (result['cancelled_at'] case final String at
              when active() && current != null && current['state'] == 'new') {
            _shown(chat, {...current, 'state': 'ended', 'updated_at': at});
          }
          return result['queued'] == true;
        } on PostgrestException catch (error) {
          if (error.code != 'PGRST202') rethrow;
          if (!active()) throw StateError('The account changed.');
        }
      }
      final rows = await client
          .from('chats')
          .update({'state': 'ended'})
          .eq('id', chat)
          .eq('state', 'new')
          .select();
      if (rows.firstOrNull case final cancelled?) {
        if (active() && _chatRows[chat]?['state'] == 'new') {
          _shown(chat, cancelled);
        }
        return false;
      }

      final row = await client
          .from('chats')
          .select('state')
          .eq('id', chat)
          .maybeSingle();
      final state = ChatState.fromWire(row?['state'] as String?);
      if (state == null || !Chat._isLive(state)) {
        if (earlyStop && row?['state'] == 'waiting' && active()) {
          await client
              .from('chat_in')
              .delete()
              .eq('chat_id', chat)
              .eq('key', stopKey);
        }
        return false;
      }
      if (!earlyStop) await requestStop();
      return true;
    } finally {
      if (cancelInsert) _cancelledOpenings.remove(chat);
    }
  }

  bool canStartAgain(String chat) => _taskRequests[chat]?.failure == null;

  /// Started again; begun here and never sent, sent again ([_make]).
  Future<void> again(String chat, {String? key}) async {
    _cancelWake(chat);
    if (!canLaunch(chat)) return;
    final unmade = _unmade[chat];
    if (unmade == null) {
      final restart = key ?? _key();
      await _sendQueue.start(
        chat,
        () => _in(chat, 'start', key: restart).then((_) => true),
        restartKey: restart,
        before: this.chat(chat)?._statusMark,
      );
      return;
    }
    if (_openings.writing(chat) &&
        (_taskRequests.containsKey(chat) || unmade.row['state'] != 'failed')) {
      return _madeFirst(chat);
    }
    final row = {
      ...unmade.row,
      'state': unmade.made['state'] ?? 'new',
      'note': null,
    };
    _openings.replaceRow(chat, row);
    _shown(chat, row);
    _make(chat);
    return _madeFirst(chat);
  }

  Future<bool>? pendingStart(String chat) => _sendQueue.pendingStart(chat);
  String? pendingRestartKey(String chat) => _sendQueue.pendingRestartKey(chat);

  /// A chat left waiting — for its task's day, or for the user — started
  /// now: asked of its worker as a new one is. Returns whether the server
  /// accepted the transition from waiting.
  Future<bool> startNow(String chat) {
    _cancelWake(chat);
    return _sendQueue.start(chat, () => _startNow(chat));
  }

  Future<bool> _startNow(String chat) async {
    final client = _client!;
    final owner = client.auth.currentUser?.id;
    bool active() =>
        identical(client, _client) && client.auth.currentUser?.id == owner;

    // Let the worker find the messages already sent when it claims the chat.
    final pending = _sendQueue.pending(chat);
    if (!canLaunch(chat)) return false;
    await _madeFirst(chat);
    if (pending != null) await pending;
    if (!canLaunch(chat) || _outbox?.has(chat) == true) return false;
    if (!active()) throw StateError('The account changed.');
    // Keep the opening and any newer Realtime edits already on this device.
    final known = _chatRows[chat];
    ChatListRow? saved;
    try {
      final rows = await client
          .from('chats')
          .update({'state': 'new'})
          .eq('id', chat)
          .eq('state', 'waiting')
          .select(known == null ? '*' : 'state, updated_at');
      saved = rows.firstOrNull;
    } catch (error) {
      if (!temporaryChatError(error)) rethrow;
    }
    // A lost reply or another device starting first can leave us with
    // no acknowledgement. Check the row without replaying Start.
    if (saved == null &&
        active() &&
        this.chat(chat)?.state == ChatState.waiting) {
      saved = await client
          .from('chats')
          .select(known == null ? '*' : 'state, updated_at, session, note')
          .eq('id', chat)
          .maybeSingle();
    }
    // Realtime may have already shown the worker claiming the chat.
    final current = this.chat(chat);
    if (!active() || current == null) return saved != null;
    if (current.state == ChatState.waiting) {
      if (saved == null || saved['state'] == 'waiting') return false;
      final row = {...?_chatRows[chat] ?? known, ...saved};
      _chatRows[chat] = row;
      _replaceChat(chat, _chatFromRow(row));
    }
    _history.visit(chat);
    _rememberChat(chat);
    if (current.state == ChatState.waiting) notifyListeners();
    return true;
  }

  /// Saves the first message only while the worker can still claim the
  /// chat; with [files] — those [kept] of what it had, and [added] copies
  /// on this device, which go up first — if they were changed.
  Future<bool> editFirstMessage(
    Chat chat,
    String text, {
    List<Map>? kept,
    List<Attachment> added = const [],
  }) async {
    if (!chat.canEditFirstMessage) return false;
    await _madeFirst(chat.id);
    final files = kept == null && added.isEmpty
        ? null
        : [...?kept, ...await _uploads.upload(_client!, chat.id, added)];
    final had = files == null ? null : await firstFiles(chat.id);
    final rows = await _client!
        .from('chats')
        .update({
          'prompt': chat.promptWith(text),
          if (chat.preface != null) 'preface': text.trim(),
          if (files != null) 'files': files.isEmpty ? null : files,
        })
        .eq('id', chat.id)
        .inFilter('state', ['waiting', 'new'])
        .select();
    final row = rows.firstOrNull;
    if (row == null) return false;
    if (files != null) {
      _firstFiles[chat.id] = Future.value(files);
      // Those left out are no one's now.
      final left = {for (final f in files) f['key']};
      _discardFiles(_client!, chat.id, [
        for (final f in had ?? const <Map>[])
          if (!left.contains(f['key'])) f,
      ]);
    }
    final changed = _chatFromRow(row);
    // Realtime may have already shown the worker claiming the chat.
    if (this.chat(chat.id)?.state != changed.state) return true;
    _chatRows[changed.id] = row;
    chats = Chat.listOrder([
      for (final c in chats)
        if (c.id == chat.id) changed else c,
    ]);
    notifyListeners();
    return true;
  }

  /// The photos and files said with [chat]'s first message, as its row
  /// names them (`chats.files`): read apart from the list, whose named
  /// columns a server without this one would refuse. None if unread.
  Future<List<Map>> firstFiles(String chat) =>
      _firstFiles[chat] ??= _readFirstFiles(chat);

  final _firstFiles = <String, Future<List<Map>>>{};

  Future<List<Map>> _readFirstFiles(String chat) async {
    try {
      final row = await _client!
          .from('chats')
          .select('files')
          .eq('id', chat)
          .maybeSingle();
      return [
        for (final f in row?['files'] as List? ?? const [])
          if (f is Map) f,
      ];
    } catch (_) {
      _firstFiles.remove(chat);
      return const [];
    }
  }

  /// [choice] — `allow`, `always` or `deny`, or `answer` with [answers]
  /// by each question's words — for the question [item].
  Future<void> answer(
    String chat,
    String item,
    String choice, {
    Map<String, String> answers = const {},
  }) => _in(
    chat,
    'answer',
    data: answers.isEmpty
        ? '$choice $item'
        : '$choice $item ${jsonEncode(answers)}',
  );

  /// The turn under way cut short; the chat stays.
  Future<void> interrupt(String chat) => _in(chat, 'interrupt');

  /// What the chat's agent was told forgotten, as `/clear` does, once its
  /// turn under way ends; what was said stays on screen.
  Future<void> clear(String chat) => _in(chat, 'clear');

  /// What the chat's agent was told summed up, as `/compact` does, once
  /// its turn under way ends: the session goes on, shorter.
  Future<void> compact(String chat) => _in(chat, 'compact');

  /// The chat moved to its terminal, or back to its chat.
  Future<void> move(String chat, {required bool toChat}) async {
    _chatRows[chat]?['mode'] = toChat ? 'chat' : 'terminal';
    chats = [
      for (final c in chats)
        if (c.id == chat) Chat._moved(c, toChat) else c,
    ];
    notifyListeners();
    await _in(chat, 'mode', data: toChat ? 'chat' : 'terminal');
  }

  /// [fields] of [chat]'s row changed — its title, model, effort,
  /// permission, plugins, skills or rules — and, if any but the title,
  /// its worker told to start its program again with them.
  Future<void> change(String chat, Map<String, Object?> fields) async {
    if (fields.isEmpty) return;
    if (changeForTest case final hear?) return hear(chat, fields);
    // Moved to another agent: its worker is told which it was, for a chat
    // with no program running to be taken up as the new one.
    final from = fields.containsKey('agent') ? this.chat(chat)?.agent : null;
    await _madeFirst(chat);
    final row = await _client!
        .from('chats')
        .update(fields)
        .eq('id', chat)
        .select()
        .single();
    _chatRows[chat] = row;
    final changed = _chatFromRow(row);
    chats = Chat.listOrder([
      for (final c in chats)
        if (c.id == chat) changed else c,
    ]);
    notifyListeners();
    // Neither is told to its program: carrying on is its worker's doing.
    if (fields.keys.every((k) => k == 'title' || k == 'carry_on')) return;
    try {
      await _in(chat, 'settings', data: from);
    } on PostgrestException catch (e) {
      // A server not yet taking the word (its check refuses it): the row
      // is changed, and the chat starts with it when it starts again.
      if (e.code != '23514') rethrow;
    }
  }

  Future<void> remove(String chat) => removeAll([chat]);

  /// [chat]'s subchats, and theirs, as far as they go.
  List<Chat> subchatsOf(String chat) {
    final out = <Chat>[];
    final seen = {chat};
    for (var i = -1; i < out.length; i++) {
      final id = i < 0 ? chat : out[i].id;
      for (final c in childrenOf(id)) {
        if (seen.add(c.id)) out.add(c);
      }
    }
    return out;
  }

  /// [ids] deleted in one go, from a selection in the list; their
  /// subchats with them, as the server would.
  Future<void> removeAll(Iterable<String> ids) async {
    final gone = ids.toSet()..removeAll(_deleting);
    final queue = gone.toList();
    for (var i = 0; i < queue.length; i++) {
      for (final child in childrenOf(queue[i])) {
        if (gone.add(child.id)) queue.add(child.id);
      }
    }
    if (gone.isEmpty) return;
    final deleting = _deleting;
    deleting.addAll(gone);
    _indexedChats = null;
    notifyListeners();
    try {
      await _removeChats(gone);
    } finally {
      deleting.removeAll(gone);
      _indexedChats = null;
      notifyListeners();
    }
  }

  Future<void> _removeChats(Set<String> gone) async {
    final client = _client;
    final owner = client?.auth.currentUser?.id;
    void checkAccount() {
      if (!identical(client, _client) ||
          client?.auth.currentUser?.id != owner) {
        throw StateError('The account changed.');
      }
    }

    // One begun here is deleted once it is there; one that never went,
    // here alone.
    final queued = <String>{};
    final failed = <String>{};
    for (final chat in gone) {
      final request = _taskRequests[chat];
      if (request == null) continue;
      final db = _taskDelivery.db;
      if (await db.cancelTaskDispatch(request.owner, chat, removeChat: true)) {
        queued.add(chat);
      } else if (await db.removeFailedTaskDispatch(request)) {
        _taskRequests.remove(chat);
        failed.add(chat);
      }
    }
    // A refused remote delete must not restore a cancellation already
    // committed in the local task outbox.
    final local = {...queued, ...failed};
    if (local.isNotEmpty) {
      checkAccount();
      _retireChats(local, failed);
      if (queued.isNotEmpty) _resumeTaskDispatches();
    }
    final remote = gone.difference(local);
    if (remote.isEmpty) return;
    await _madeAll(remote);
    checkAccount();
    await client!.from('chats').delete().inFilter('id', [...remote]);
    checkAccount();
    _retireChats(remote, const {});
  }

  void _retireChats(Set<String> gone, Set<String> failed) {
    _forgotDuringRead?.addAll(gone);
    for (final chat in gone) {
      _uploads.release(_unmade.remove(chat)?.files ?? const []);
      _drafts.remove(chat);
      _uploads.release(_attachmentDrafts.remove(chat)?.value ?? const []);
      _replyDrafts.remove(chat);
      for (final reply
          in _failedReplies.remove(chat)?.value ?? const <FailedChatReply>[]) {
        _uploads.release(reply.files);
      }
      _forgetChat(chat);
      _chatRows.remove(chat);
      if (!failed.contains(chat)) unawaited(_unput(chat));
    }
    chats = [
      for (final c in chats)
        if (!gone.contains(c.id)) c,
    ];
  }

  /// [ids] pinned to the top of the list, or let go of. A pin is the
  /// row's, so every device lists them alike; it doesn't move the chat's
  /// `updated_at` (`chats_touch` stamps only news).
  Future<void> pin(Iterable<String> ids, {required bool pinned}) async {
    final picked = ids.toSet();
    if (picked.isEmpty) return;
    final at = pinned ? DateTime.now() : null;
    await _madeAll(picked);
    await _client!
        .from('chats')
        .update({'pinned_at': at?.toUtc().toIso8601String()})
        .inFilter('id', [...picked]);
    for (final id in picked) {
      _chatRows[id]?['pinned_at'] = at?.toUtc().toIso8601String();
    }
    chats = Chat.listOrder([
      for (final c in chats)
        if (picked.contains(c.id) && c.pinned != pinned)
          Chat._pinned(c, at)
        else
          c,
    ]);
    notifyListeners();
  }

  /// [ids] muted, or heard again: the row's, so the push function, which
  /// tells every phone, reads it.
  Future<void> mute(Iterable<String> ids, {required bool muted}) async {
    final picked = ids.toSet();
    if (picked.isEmpty) return;
    await _madeAll(picked);
    await _client!.from('chats').update({'muted': muted}).inFilter('id', [
      ...picked,
    ]);
    for (final id in picked) {
      _chatRows[id]?['muted'] = muted;
    }
    chats = [
      for (final c in chats)
        if (picked.contains(c.id) && c.muted != muted)
          Chat._muted(c, muted)
        else
          c,
    ];
    notifyListeners();
  }

  /// Every one of [ids] whose program is running told to stop.
  Future<void> stopAll(Iterable<String> ids) async {
    final live = {
      for (final c in chats)
        if (c.live) c.id,
    };
    await Future.wait([
      for (final id in ids)
        if (live.contains(id)) stop(id),
    ]);
  }

  Future<void> _unput(String chat) async {
    final client = _client;
    if (client != null) {
      await _uploads.remove(client, client.auth.currentUser?.id, chat);
    }
  }

  /// Input for the program itself, which it waits on as it is typed.
  static const _typed = {'keys', 'line', 'answer', 'interrupt', 'edit'};

  late final _sendQueue = ChatSendQueue(
    currentClient: () => _client,
    ready: _madeFirst,
    openFeeds: (chat) => _talking[chat] ?? const [],
    firstTitleSaved: _rememberChat,
    firstTitleChanged: (id) {
      final row = _chatRows[id];
      if (row == null) return;
      _replaceChat(id, _chatFromRow(row));
      notifyListeners();
    },
  );

  Listenable get sendChanges => _sendQueue.changes;

  ChatUpload? uploadOf(String chat, String itemId) =>
      _sendQueue.uploadOf(chat, itemId);

  ChatSendStatus? sendStatus(Chat chat) {
    if (!chat.inChat ||
        !const {
          ChatState.idle,
          ChatState.finished,
          ChatState.yourTurn,
        }.contains(chat.state)) {
      return null;
    }
    return _sendQueue.status(chat.id, chat._statusMark);
  }

  Future<void> _in(
    String chat,
    String kind, {
    String? key,
    String? data,
    int? cols,
    int? rows,
    TalkFeed? over,
    ValueChanged<String>? onLocalMessage,
    List<Map<String, Object?>> files = const [],
    PrepareChatFiles? prepare,
    ChatPost? post,
    bool retry = false,
  }) {
    final line = _lines[chat];
    final box = _outbox;
    final direct =
        post != null &&
        !retry &&
        files.isEmpty &&
        box?.has(chat) == false &&
        line?.local.connected == true;
    final before = kind == 'line' ? this.chat(chat) : null;
    final row = _chatRows[chat];
    final firstTitle =
        before?.inChat == true &&
            before!.talks &&
            row != null &&
            chatTitleFromRow(row).isEmpty
        ? chatTitleFromMessage(data ?? '')
        : '';
    return _sendQueue.send(
      ChatInput(
        chat: chat,
        kind: kind,
        key: key ?? _key(),
        data: data,
        cols: cols,
        rows: rows,
        files: files,
      ),
      submission: post == null
          ? null
          : ChatSubmission(box!, post, retry: retry, direct: direct),
      before: before?.inChat == true ? before!._statusMark : null,
      firstTitle: firstTitle.isEmpty ? null : firstTitle,
      over: over,
      onLocalMessage: onLocalMessage,
      prepare: prepare,
      deliver: (input, enqueue) async {
        final held = _lines[chat];
        if ((post == null || direct) &&
            held != null &&
            identical(held.client, _client) &&
            held.sameAccount &&
            this.chat(chat)?.live == true) {
          return held.local.deliver(input, enqueue);
        }
        await enqueue();
        return false;
      },
      broadcast: _typed.contains(kind) ? line?.cast : null,
    );
  }

  static final _random = Random();

  static String _key() => [
    for (var i = 0; i < 12; i++)
      'abcdefghijklmnopqrstuvwxyz0123456789'[_random.nextInt(36)],
  ].join();

  /// What [chat]'s terminal has written, from its latest snapshot on, then
  /// each piece as it comes. A piece is handed over once, in order; a
  /// snapshot after the first is the screen as it already is, and skipped.
  ChatFeed feed(String chat, void Function(String data) onData) {
    final line = _hold(chat);
    return ChatFeed(_client!, chat, onData, line, () => _release(chat, line));
  }

  /// What [chat] has said as a chat, kept up as it says more.
  TalkFeed talk(String chat, {Future<void>? showHistoryAfter}) {
    if (talksForTest?.call(chat) case final feed?) return feed;
    _rememberChat(chat);
    late final TalkFeed feed;
    final line = _hold(chat);
    feed = TalkFeed(
      _client!,
      chat,
      line.channel,
      () {
        final feeds = _talking[chat];
        feeds?.remove(feed);
        if (feeds?.isEmpty ?? false) _talking.remove(chat);
        _release(chat, line);
      },
      local: line.local,
      photoReady: () => _madeFirst(chat),
      hasUnread: unread.unreadOf(chat) > 0,
      held: this.chat(chat)?.canEditFirstMessage == true,
      showHistoryAfter: showHistoryAfter,
      writtenBack: (key) => _sendQueue.acknowledge(chat, key),
      deliveryFailed: (key) => _sendQueue.deliveryFailed(chat, key),
    );
    (_talking[chat] ??= {}).add(feed);
    _sendQueue.replay(chat, feed);
    return feed;
  }

  /// Each chat's open feeds: a line kept by the server is shown in each,
  /// one opened while it was being sent (having read the queue without
  /// it) too.
  final _talking = <String, Set<TalkFeed>>{};

  /// A chat's feed made by a test, in place of the server's.
  @visibleForTesting
  TalkFeed Function(String chat)? talksForTest;

  // The list holds a small number of private lines without fetching
  // terminal history. Opening the shell adds a holder on the same line.
  final _prepared = <String, ChatLine>{};

  void prepareShells(Iterable<Chat> listed) {
    final client = _client;
    final wanted = <String>{};
    if (client != null &&
        _isListClient(client) &&
        client.auth.currentUser != null) {
      for (final shell in listed) {
        if (shell.agent != 'shell' ||
            shell.inChat ||
            !shell.live ||
            !identical(chat(shell.id), shell) ||
            _unmade.containsKey(shell.id) ||
            worker(shell.workerId)?.online != true) {
          continue;
        }
        wanted.add(shell.id);
        if (wanted.length == 2) break;
      }
    }
    for (final id in _prepared.keys.toList()) {
      if (!wanted.contains(id)) _release(id, _prepared.remove(id)!);
    }
    for (final id in wanted) {
      _prepared.putIfAbsent(id, () => _hold(id));
    }
  }

  /// Each open chat's private channel, shared by its feeds: of two joins
  /// to one topic from one socket, the server keeps only the later.
  final _lines = <String, ChatLine>{};

  ChatLine _hold(String chat) {
    final client = _client!;
    final old = _lines[chat];
    if (old != null &&
        (!identical(old.client, client) ||
            client.auth.currentUser != null && !old.sameAccount)) {
      _lines.remove(chat);
      old.close();
    }
    final line = _lines[chat] ??= ChatLine(
      client,
      chat,
      shell: this.chat(chat)?.agent == 'shell',
      current: () => identical(_client, client),
    );
    // A chat begun here joins once its row is on the server ([_send]):
    // the server lets a device in by that row, and a join it refuses is
    // never tried again, so the newly opened chat heard nothing live.
    if (!_unmade.containsKey(chat)) line.join();
    line.holders++;
    return line;
  }

  /// Whether [chat]'s private channel has been joined: for tests.
  @visibleForTesting
  bool? lineJoined(String chat) => _lines[chat]?.joined;

  void _release(String chat, ChatLine line) {
    if (!identical(_lines[chat], line) || --line.holders > 0) return;
    _lines.remove(chat);
    line.close();
  }
}

/// A pull request a chat opened, as its worker saw `gh pr create` go by.
typedef ChatPull = ({String repo, int number, String? url, DateTime? at});
