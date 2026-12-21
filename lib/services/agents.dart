import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:caldo_chat/caldo_chat.dart' show ChatItem, ChatTranscript;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path/path.dart' as p;
import 'package:supabase/supabase.dart';

import '../db/database.dart';
import '../db/task_dispatch.dart';
import '../l10n/strings.dart';
import '../mcp/context_files.dart';
import '../mcp/subscriptions.dart' show Subscription;
import '../mcp/usage.dart';
import '../mcp/workspace.dart' show bigContext, contextText, roughTokens;
import '../models/task.dart';
import '../utils/chat_title.dart';
import '../utils/platform.dart';
import 'account.dart';
import 'attachments.dart';
import 'chat_files.dart';
import 'chat_photos.dart';
import 'chat_unread.dart';
import 'desktop.dart';
import 'sealing.dart' show Sealing;
import 'sync.dart';
import 'task_dispatch.dart';
import 'today_widget.dart';

export 'package:caldo_chat/caldo_chat.dart' show ChatItem;

/// One kind of agent a worker can run, as it says (`lib/mcp/agents.dart`).
@immutable
class AgentKind {
  final String id;
  final String label;
  final List<String> models;
  final Map<String, String> modelLabels;
  final String? defaultModel;
  final List<String> efforts;
  final List<String> permissions;
  final List<String> plugins;
  final List<String> pluginsOn;
  final List<String> skills;

  /// How a first message reaches it: 'arg', 'type' or 'none'.
  final String prompt;

  /// Whether it can be a chat drawn here, not only a terminal.
  final bool talks;

  /// Whether the rules chosen for a chat reach it.
  final bool rules;

  /// Whether its worker says messages left for later.
  final bool later;

  /// Whether its worker takes files sent with a message.
  final bool files;

  /// Whether its worker starts a chat again with settings changed here.
  final bool settings;

  /// Whether its worker signs in to accounts asked for here, and runs a
  /// chat under the one chosen.
  final bool accounts;

  /// Whether its worker watches what a chat is subscribed to and tells it
  /// (`chat_subscriptions`).
  final bool events;

  /// Whether its worker clears a chat's context when asked (`clear`).
  final bool clears;

  /// Whether its worker compacts a chat's context when asked (`compact`).
  final bool compacts;

  /// Whether its worker starts a task's chat left to wait for the task,
  /// and says on the task where its chat stands.
  final bool tasks;

  /// Whether its worker leaves a chat made waiting with no task until it
  /// is started by hand.
  final bool held;

  /// Whether its worker begins a subchat with it, in its parent's folder,
  /// knowing what was said there.
  final bool subchats;

  /// Whether its worker moves a chat to it from another agent, or from it
  /// to another, telling the new one what was said.
  final bool switches;

  const AgentKind({
    required this.id,
    required this.label,
    this.models = const [],
    this.modelLabels = const {},
    this.defaultModel,
    this.efforts = const [],
    this.permissions = const [],
    this.plugins = const [],
    this.pluginsOn = const [],
    this.skills = const [],
    this.prompt = 'arg',
    this.talks = false,
    this.rules = false,
    this.later = false,
    this.files = false,
    this.settings = false,
    this.accounts = false,
    this.events = false,
    this.clears = false,
    this.compacts = false,
    this.tasks = false,
    this.held = false,
    this.subchats = false,
    this.switches = false,
  });

  factory AgentKind.fromJson(Map json) => AgentKind(
    id: json['id'] as String,
    label: json['label'] as String? ?? json['id'] as String,
    models: _strings(json['models']),
    modelLabels: {
      if (json['model_labels'] case final Map labels)
        for (final entry in labels.entries)
          if (entry case MapEntry(
            key: final String id,
            value: final String label,
          ))
            id: label,
    },
    defaultModel: json['default_model'] as String?,
    efforts: _strings(json['efforts']),
    permissions: _strings(json['permissions']),
    plugins: _strings(json['plugins']),
    pluginsOn: _strings(json['plugins_on']),
    skills: _strings(json['skills']),
    prompt: json['prompt'] as String? ?? 'arg',
    talks: json['talks'] == true,
    rules: json['rules'] == true,
    later: json['later'] == true,
    files: json['files'] == true,
    settings: json['settings'] == true,
    accounts: json['accounts'] == true,
    events: json['events'] == true,
    clears: json['clears'] == true,
    compacts: json['compacts'] == true,
    tasks: json['tasks'] == true,
    held: json['held'] == true,
    subchats: json['subchats'] == true,
    switches: json['switches'] == true,
  );
}

enum AccountState { asked, signingIn, ready, signedOut, failed }

/// A Claude or Codex login a worker runs chats under: its own (`main`),
/// or one signed into from here, each kept on the worker in a folder of
/// its own. Its limits are the worker's last look at them, every few
/// minutes and whenever a chat on it hears them.
@immutable
class AgentAccount {
  final String id;
  final String workerId;
  final String agent;
  final bool main;
  final String name;
  final String? email;
  final String? plan;
  final AccountState state;
  final String? note;

  /// While signing in: the page to sign in on, and Codex's code to type
  /// there.
  final String? loginUrl;
  final String? loginHint;

  /// Its limits (`ChatUsage` with only those set); null before they are
  /// first read.
  final ChatUsage? usage;
  final DateTime created;

  const AgentAccount({
    required this.id,
    required this.workerId,
    required this.agent,
    required this.state,
    required this.created,
    this.main = false,
    this.name = '',
    this.email,
    this.plan,
    this.note,
    this.loginUrl,
    this.loginHint,
    this.usage,
  });

  bool get ready => state == AccountState.ready;

  static AccountState _stateOf(String? s) => switch (s) {
    'signing_in' => AccountState.signingIn,
    'ready' => AccountState.ready,
    'signed_out' => AccountState.signedOut,
    'failed' => AccountState.failed,
    _ => AccountState.asked,
  };

  factory AgentAccount.fromJson(Map json) => AgentAccount(
    id: json['id'] as String,
    workerId: json['worker_id'] as String,
    agent: json['agent'] as String,
    main: json['main'] == true,
    name: json['name'] as String? ?? '',
    email: json['email'] as String?,
    plan: json['plan'] as String?,
    state: _stateOf(json['state'] as String?),
    note: json['note'] as String?,
    loginUrl: json['login_url'] as String?,
    loginHint: json['login_hint'] as String?,
    usage: ChatUsage.of(json['usage']),
    created:
        DateTime.tryParse(json['created_at'] as String? ?? '')?.toLocal() ??
        DateTime.now(),
  );
}

/// Standing instructions for agents, written here once and chosen for each
/// chat as it starts; the chat keeps its own copy of their words.
@immutable
class AgentRule {
  final String id;
  final String name;
  final String body;

  /// Said as a chat's first message when none is written on the form, so
  /// a rule that holds the whole errand starts the chat by itself; empty
  /// for most.
  final String opening;

  const AgentRule({
    required this.id,
    required this.name,
    required this.body,
    this.opening = '',
  });

  factory AgentRule.fromJson(Map json) => AgentRule(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    body: json['body'] as String? ?? '',
    opening: json['opening'] as String? ?? '',
  );
}

/// Claude Code allow rules kept under a name (`agent_allow_sets`) and
/// chosen for a chat, so a chat that will build and test is not asked
/// about each command. Read afresh by the worker at each start.
@immutable
class AllowSet {
  final String id;
  final String name;
  final List<String> rules;

  const AllowSet({required this.id, required this.name, this.rules = const []});

  factory AllowSet.fromJson(Map json) => AllowSet(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    rules: _strings(json['rules']),
  );
}

/// A subscription kept for roles (`agent_subscriptions`): a repository's
/// pull requests, which events of them, and what to do with each. Each
/// chat given a role that has it is subscribed so, its own row written by
/// the server (`chat_subscriptions.from_role`).
@immutable
class KeptSubscription {
  final String id;
  final String name;

  /// "owner/name"; null for the repository of each chat's folder.
  final String? target;

  /// Of `Subscription.kinds`.
  final List<String> events;
  final String note;

  const KeptSubscription({
    required this.id,
    required this.name,
    this.target,
    this.events = const ['opened'],
    this.note = '',
  });

  factory KeptSubscription.fromJson(Map json) => KeptSubscription(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    target: json['target'] as String?,
    events: _strings(json['events']),
    note: json['note'] as String? ?? '',
  );
}

/// What a chat is given (asked 2026-12-01: "precisely role i will attach
/// on the chats, other 3 entities will be under the hood"): rules, by id,
/// permission sets and kept subscriptions. Read afresh by the worker at
/// each start, so a role changed reaches every chat that has it.
@immutable
class AgentRole {
  final String id;
  final String name;
  final List<String> rules;
  final List<String> allowSets;
  final List<String> subscriptions;

  const AgentRole({
    required this.id,
    required this.name,
    this.rules = const [],
    this.allowSets = const [],
    this.subscriptions = const [],
  });

  factory AgentRole.fromJson(Map json) => AgentRole(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    rules: _strings(json['rules']),
    allowSets: _strings(json['allow_sets']),
    subscriptions: _strings(json['subscriptions']),
  );
}

/// A new chat's first message: what was [written], else the openings of
/// the chosen [rules], one after another.
String firstMessage(String written, Iterable<AgentRule> rules) {
  if (written.trim().isNotEmpty) return written.trim();
  return [
    for (final r in rules)
      if (r.opening.trim().isNotEmpty) r.opening.trim(),
  ].join('\n\n');
}

/// What chats are about, written here once: a name, a colour the list
/// wears its chats in, the words its agents are told — the user's
/// [instructions], and the info its agents keep ([context]) — and the
/// folders on a worker they work on ([sources], from `~`). Projects sit side
/// by side, none under another: what a piece of the work needs to be told of
/// the whole is the task's to say (a subtask is told its parents'). A chat
/// keeps a copy of all that as it began ([Agents.snapshotOf]).
@immutable
class AgentProject {
  final String id;
  final String name;

  /// A palette id or `#RRGGBB`, as a task's (`ListStyle.byId`); null for
  /// none.
  final String? colour;

  /// Its info, kept by its chats' agents as much as by the user: synced
  /// with its file on each computer, with a history.
  final String context;

  /// The user's own words for every chat in it, which agents are told and
  /// never change.
  final String instructions;
  final List<String> sources;

  /// Which change of [context] this is, counted by the server: a worker
  /// saves an edit of the project's file only on the version it saw.
  final int version;

  const AgentProject({
    required this.id,
    required this.name,
    this.colour,
    this.context = '',
    this.instructions = '',
    this.sources = const [],
    this.version = 1,
  });

  factory AgentProject.fromJson(Map json) => AgentProject(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    colour: json['colour'] as String?,
    context: json['context'] as String? ?? '',
    instructions: json['instructions'] as String? ?? '',
    sources: _strings(json['sources']),
    version: (json['version'] as num?)?.toInt() ?? 1,
  );
}

/// How big a project's info is (asked 2026-11-29: "how many lines in
/// file, so it's so big we can brief it"): every chat in the project is
/// told it whole at each start, so its size is taken from every chat's
/// context. Tokens as the chat's start context counts them
/// ([roughTokens]).
@immutable
class InfoSize {
  final int lines;
  final int tokens;

  const InfoSize(this.lines, this.tokens);

  factory InfoSize.of(String text) {
    final words = text.trim();
    if (words.isEmpty) return const InfoSize(0, 0);
    return InfoSize('\n'.allMatches(words).length + 1, roughTokens(words));
  }

  /// Past either, the app suggests briefing it: half of [bigContext], as
  /// the info is one part of what a chat is told.
  static const longLines = 250;
  static const longTokens = bigContext ~/ 2;

  bool get isEmpty => lines == 0;
  bool get long => lines > longLines || tokens > longTokens;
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

/// One of the last versions of a project's info (`agent_project_versions`),
/// to look back on and restore.
@immutable
class ProjectVersion {
  final int id;
  final int version;
  final String context;

  /// Who made it: `app`, `restore`, `assistant`, `computer:<name>` (its
  /// file edited there) or `chat:<id>`.
  final String by;

  /// An edit of the file that could not be merged with a change made in
  /// Caldo meanwhile: kept here, never the info.
  final bool unmerged;
  final DateTime at;

  const ProjectVersion({
    required this.id,
    required this.version,
    required this.context,
    required this.by,
    required this.at,
    this.unmerged = false,
  });

  factory ProjectVersion.fromJson(Map json) => ProjectVersion(
    id: (json['id'] as num).toInt(),
    version: (json['version'] as num).toInt(),
    context: json['context'] as String? ?? '',
    by: json['changed_by'] as String? ?? 'app',
    unmerged: json['unmerged'] == true,
    at: DateTime.parse(json['created_at'] as String).toLocal(),
  );
}

/// A computer that runs agents: one running `caldo-mcp watch`.
@immutable
class AgentWorker {
  final String id;
  final String name;
  final String? home;
  final List<AgentKind> agents;
  final List<String> dirs;
  final DateTime seenAt;
  final WorkerResources? _resources;

  const AgentWorker({
    required this.id,
    required this.name,
    required this.agents,
    required this.dirs,
    required this.seenAt,
    this.home,
    WorkerResources? resources,
  }) : _resources = resources;

  /// It says it is there every half minute.
  bool get online =>
      DateTime.now().difference(seenAt) < const Duration(seconds: 90);

  WorkerResources? get resources => online ? _resources : null;

  factory AgentWorker.fromJson(Map json) {
    final seenAt = DateTime.parse(json['seen_at'] as String);
    return AgentWorker(
      id: json['id'] as String,
      name: json['name'] as String,
      home: json['home'] as String?,
      agents: [
        for (final a in json['agents'] as List? ?? const [])
          AgentKind.fromJson(a as Map),
      ],
      dirs: _strings(json['dirs']),
      seenAt: seenAt.toLocal(),
      resources: WorkerResources._fromHeartbeat(json['resources'], seenAt),
    );
  }
}

/// The host readings reported with the latest worker heartbeat.
@immutable
class WorkerResources {
  final int? cpuPercent;
  final int? ramUsedBytes;
  final int? ramTotalBytes;
  final int? gpuPercent;

  const WorkerResources._({
    this.cpuPercent,
    this.ramUsedBytes,
    this.ramTotalBytes,
    this.gpuPercent,
  });

  static WorkerResources? _fromHeartbeat(Object? data, DateTime seenAt) {
    if (data is! Map) return null;
    final sampledAt = data['sampled_at'];
    // A heartbeat from an older worker can leave an earlier sample in place.
    if (sampledAt is! String ||
        DateTime.tryParse(sampledAt)?.isAtSameMomentAs(seenAt) != true) {
      return null;
    }

    int? percent(Object? value) =>
        value is int && value >= 0 && value <= 100 ? value : null;
    final used = data['ram_used_bytes'];
    final total = data['ram_total_bytes'];
    final hasRam =
        used is int && total is int && total > 0 && used >= 0 && used <= total;
    return WorkerResources._(
      cpuPercent: percent(data['cpu_percent']),
      ramUsedBytes: hasRam ? used : null,
      ramTotalBytes: hasRam ? total : null,
      gpuPercent: percent(data['gpu_percent']),
    );
  }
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
  failed,
}

enum ChatSendStatus { sending, queued }

/// A rule as a chat keeps it: its words when it was chosen for the chat.
typedef ChatRule = ({String name, String body});

typedef FailedChatReply = ({String text, String? quote, DateTime? at});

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

  /// The project it was begun in, while that is still there.
  final String? projectId;

  /// Its project's name and colour as it began, for one since deleted.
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
  bool get live =>
      state == ChatState.running ||
      state == ChatState.asking ||
      state == ChatState.idle ||
      state == ChatState.finished ||
      state == ChatState.yourTurn ||
      state == ChatState.limited;

  String get automaticTitle => chatTitleFromMessage(
    prompt.trim().isEmpty ? firstMessageExcerpt : prompt,
  );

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

  static ChatState _stateOf(String? s) => switch (s) {
    'waiting' => ChatState.waiting,
    'running' => ChatState.running,
    'asking' => ChatState.asking,
    'idle' => ChatState.idle,
    'finished' => ChatState.finished,
    'your_turn' => ChatState.yourTurn,
    'limited' => ChatState.limited,
    'ended' => ChatState.ended,
    'failed' => ChatState.failed,
    _ => ChatState.asked,
  };

  factory Chat.fromJson(Map json) => Chat(
    id: json['id'] as String,
    workerId: json['worker_id'] as String?,
    agent: json['agent'] as String,
    title: json['title'] as String? ?? '',
    model: json['model'] as String?,
    effort: json['effort'] as String?,
    dir: json['dir'] as String?,
    permission: json['permission'] as String?,
    plugins: json['plugins'] == null ? null : _strings(json['plugins']),
    skills: _strings(json['skills']),
    rules: [
      for (final r in json['rules'] as List? ?? const [])
        if (r is Map) (name: '${r['name'] ?? ''}', body: '${r['body'] ?? ''}'),
    ],
    allowSets: _strings(json['allow_sets']),
    roles: _strings(json['roles']),
    prompt: json['prompt'] as String? ?? '',
    preface: json['preface'] as String?,
    firstMessageExcerpt: json['first_message_excerpt'] as String? ?? '',
    taskUuid: json['task_uuid'] as String?,
    state: _stateOf(json['state'] as String?),
    note: json['note'] as String?,
    cols: json['cols'] as int? ?? 80,
    rows: json['rows'] as int? ?? 24,
    session: json['session'] as String?,
    updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
    createdAt: switch (json['created_at']) {
      final String at => DateTime.parse(at).toLocal(),
      _ => null,
    },
    inChat: json['mode'] == 'chat',
    usage: ChatUsage.of(json['usage']),
    account: json['account'] as String?,
    pinnedAt: switch (json['pinned_at']) {
      final String at => DateTime.parse(at).toLocal(),
      _ => null,
    },
    muted: json['muted'] == true,
    carryOn: json['carry_on'] == true,
    projectId: json['project_id'] as String?,
    // The list reads only these two of the project (`_chatColumns`).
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
    parentId: json['parent_id'] as String?,
    context: json['context'] as String? ?? '',
    notes: json['notes'] as String? ?? '',
  );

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

// Keep the full database timestamp, including its fractional precision.
typedef _ChatKey = ({String updatedAt, String id});

/// A span skipped when the refreshed head has moved entirely past the old
/// one. Keep its walk separate from the already loaded history below it.
class _ChatHistoryGap {
  final _ChatKey start;
  final _ChatKey end;
  final _after = <String?, _ChatKey?>{};

  _ChatHistoryGap(this.start, this.end);

  _ChatKey? next(String? project) =>
      _after.containsKey(project) ? _after[project] : _after[null] ?? start;
}

class _TaskDispatchRefused implements Exception {
  final String reason;

  const _TaskDispatchRefused(this.reason);
}

/// The account's workers and chats, read from the server while the Agents
/// tab is on show and kept up by realtime; nothing of it is stored here.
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

  /// How much of each chat is unread on this device, for the list.
  final unread = ChatUnread();

  final _drafts = <String, ValueNotifier<String>>{};
  final _replyDrafts = <String, ValueNotifier<String?>>{};
  final _failedReplies = <String, ValueNotifier<List<FailedChatReply>>>{};

  /// Unsent text kept on this device while the app is open.
  ValueNotifier<String> draftOf(String chat) =>
      _drafts.putIfAbsent(chat, () => ValueNotifier(''));

  ValueNotifier<String?> replyDraftOf(String chat) =>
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

  RealtimeChannel? _channel;
  RealtimeChannel? _accountsChannel;
  RealtimeChannel? _pullsChannel;
  AppLifecycleListener? _lifecycle;
  Timer? _every;
  int _watching = 0;

  final _taskDelivery = TaskDispatchDelivery(AppDatabase.instance);
  final _taskRequests = <String, TaskDispatch>{};
  bool _dispatchEnabled = false;
  bool _readingDispatches = false;

  /// Starts only from the accepted foreground engine. The outbox can drain
  /// while the user is on any tab, including after a restart.
  void enableTaskDispatches() {
    if (_dispatchEnabled) return;
    _dispatchEnabled = true;
    Account.instance.email.addListener(_resumeTaskDispatches);
    Timer.periodic(const Duration(seconds: 20), (_) => _resumeTaskDispatches());
    _resumeTaskDispatches();
  }

  ({SupabaseClient client, SyncServer server, String owner})?
  _dispatchAccount() {
    final client = _client;
    final server = Sync.instance.server;
    final user = client?.auth.currentUser?.id;
    if (client == null ||
        server == null ||
        user == null ||
        server.account != user) {
      return null;
    }
    return (client: client, server: server, owner: server.keyFor(user));
  }

  void _resumeTaskDispatches() => unawaited(_restoreTaskDispatches());

  Future<void> _restoreTaskDispatches() async {
    if (_readingDispatches) return;
    _readingDispatches = true;
    try {
      final scope = _dispatchAccount();
      final stale = _taskRequests.values
          .where((request) => scope?.owner != request.owner)
          .toList();
      for (final request in stale) {
        _taskRequests.remove(request.id);
        _unmade.remove(request.id);
        _chatRows.remove(request.id);
        _forgetChat(request.id);
      }
      if (stale.isNotEmpty) {
        _chatsFromRows();
        notifyListeners();
      }
      if (scope == null) return;
      final requests = await _taskDelivery.db.taskDispatches(scope.owner);
      if (scope != _dispatchAccount()) return;
      for (final request in requests) {
        final id = request.id;
        _taskRequests[id] = request;
        if (request.failure case final reason?) {
          if (!_chatRows.containsKey(id)) {
            _showOpening({
              ...request.chat,
              'state': 'failed',
              'note': reason,
            }, const []);
          }
          continue;
        }
        if (!request.cancelled && !_chatRows.containsKey(id)) {
          _showOpening(request.chat, const []);
        }
        if (!_making.containsKey(id)) _make(id);
      }
    } catch (error) {
      debugPrint('Task dispatch outbox: $error');
    } finally {
      _readingDispatches = false;
    }
  }

  /// The list read once ahead of being looked at, as the app opens: the
  /// tab, first opened, then shows it at once rather than a spinner.
  void readAhead() {
    if (loaded || _watching > 0 || _client == null) return;
    unawaited(load());
  }

  /// Kept up to date while anything is looking: the tab, an open chat.
  void watch() {
    if (_watching++ > 0) return;
    unawaited(load(recheckWorkers: true));
    unawaited(loadProjects());
    final client = _client;
    if (client == null) return;
    final user = client.auth.currentUser?.id;
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(load(recheckWorkers: true)),
    );
    _channel = client
        .channel('caldo-agents')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chats',
          callback: (change) {
            if (identical(client, _client) &&
                client.auth.currentUser?.id == user) {
              _changed(_chatRows, change);
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'workers',
          callback: (change) => _changed(_workerRows, change),
        )
        .subscribe();
    // A channel of its own, so a server without the table yet costs only
    // this.
    _accountsChannel = client
        .channel('caldo-agent-accounts')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'agent_accounts',
          callback: (_) {
            _accountsLater?.cancel();
            _accountsLater = Timer(
              const Duration(milliseconds: 250),
              () => unawaited(_reloadAccounts()),
            );
          },
        )
        .subscribe();
    _pullsChannel = client
        .channel('caldo-agent-pulls')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_pulls',
          callback: (_) => _soon(),
        )
        .subscribe();
    // Whether a worker is there is told by time passing, not by a change:
    // the list is drawn again as it passes, and read again now and then in
    // case realtime dropped a change.
    var ticks = 0;
    _every = Timer.periodic(const Duration(seconds: 30), (_) {
      if (++ticks % 4 == 0) {
        unawaited(load());
      } else {
        notifyListeners();
      }
    });
  }

  void unwatch() {
    if (--_watching > 0) return;
    _every?.cancel();
    _every = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    for (final channel in [_channel, _accountsChannel, _pullsChannel]) {
      if (channel != null) unawaited(_client?.removeChannel(channel));
    }
    _channel = null;
    _accountsChannel = null;
    _pullsChannel = null;
  }

  /// The rows [chats] and [workers] were made from, by id, so a change
  /// heard by realtime is laid over the row it changes. A row's large
  /// values left as they were may not come with the change at all.
  final Map<String, Map<String, dynamic>> _chatRows = {};
  final Map<String, Map<String, dynamic>> _workerRows = {};

  /// A chat or worker changed, as realtime tells it: put in place from what
  /// came with it. Every change used to read every worker and two hundred
  /// whole chats again, in every app watching — on each heartbeat and each
  /// turn of each chat.
  void _changed(
    Map<String, Map<String, dynamic>> rows,
    PostgresChangePayload change,
  ) {
    final isChat = identical(rows, _chatRows);
    final deleted = change.eventType == PostgresChangeEvent.delete;
    final row = deleted ? change.oldRecord : change.newRecord;
    final id = row['id'];
    if (id is! String) return _soon();
    try {
      final was = rows[id];
      if (deleted) {
        if (isChat) _forgetChat(id);
        rows.remove(id);
      } else {
        if (isChat && _historyChanges != null) {
          final changes = _historyChanges!;
          changes[id] = {...?changes[id], ...row};
        }
        // An update of a row not read yet may omit fields that did not change.
        if (was == null && change.eventType == PostgresChangeEvent.update) {
          return _soon();
        }
        final merged = {...?was, ...row};
        if (mapEquals(was, merged)) return;
        rows[id] = merged;
      }
      if (isChat) {
        final next = deleted ? null : Chat.fromJson(rows[id]!);
        _replaceChat(id, next);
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
      _soon();
    }
  }

  /// Keep untouched chat objects and their order when a single row changes.
  void _replaceChat(String id, Chat? next) {
    final updated = [...chats];
    final old = updated.indexWhere((chat) => chat.id == id);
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
      _changed(table == 'chats' ? _chatRows : _workerRows, change);

  void _workersFromRows() =>
      workers = [for (final r in _workerRows.values) AgentWorker.fromJson(r)]
        ..sort((a, b) => a.name.compareTo(b.name));

  void _chatsFromRows() => chats = Chat.listOrder([
    for (final r in _chatRows.values) Chat.fromJson(r),
  ]);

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

  Timer? _later;

  /// A few changes at once — a worker setting a chat's state as it starts
  /// — make one read.
  void _soon() {
    _later?.cancel();
    _later = Timer(const Duration(milliseconds: 250), load);
  }

  /// The chats' columns the app reads. The project a chat began in is
  /// kept whole in its row, its info and instructions too — tens of
  /// kilobytes a chat, nineteen in twenty of what reading every column
  /// brought, each time the tab was opened — of which the list shows only
  /// the name and colour.
  static const _chatColumns =
      'id, worker_id, agent, title, model, effort, dir, permission, plugins, '
      'skills, rules, prompt, preface, task_uuid, state, note, cols, rows, '
      'session, created_at, updated_at, mode, usage, account, pinned_at, muted, '
      'carry_on, project_id, project_name:project->>name, '
      'project_colour:project->>colour, parent_id, context, notes, '
      'allow_sets, roles, chat_pulls(chat_id)';

  static const _listed = 200;
  static const _historyPage = 100;

  SupabaseClient? _listClient;
  String? _listAccount;
  _ChatKey? _historyStart;
  _ChatKey? _recentNewest;
  final _historyGaps = <_ChatHistoryGap>[];
  // A null cursor here means that this filter's history was exhausted.
  final _olderAfter = <String?, _ChatKey?>{};
  final _historyChats = <String>{};
  var _recentChats = <String>{};
  Map<String, Map<String, dynamic>?>? _historyChanges;

  bool openedPull(String chat) => switch (_chatRows[chat]?['chat_pulls']) {
    final List rows => rows.isNotEmpty,
    _ => false,
  };

  bool get loadingOlderChats => _historyChanges != null;

  bool _isListClient(SupabaseClient? client) =>
      identical(_listClient, client) &&
      _listAccount == client?.auth.currentUser?.id;

  _ChatHistoryGap? _nextHistoryGap(String? project) =>
      _historyGaps.where((gap) => gap.next(project) != null).firstOrNull;

  bool hasOlderChats({String? project}) =>
      _isListClient(_client) &&
      (_nextHistoryGap(project) != null ||
          (_historyStart != null &&
              (!_olderAfter.containsKey(null) || _olderAfter[null] != null) &&
              (!_olderAfter.containsKey(project) ||
                  _olderAfter[project] != null)));

  static bool _newerThan(_ChatKey a, _ChatKey b) {
    final time = DateTime.parse(
      a.updatedAt,
    ).compareTo(DateTime.parse(b.updatedAt));
    return time > 0 || (time == 0 && a.id.compareTo(b.id) < 0);
  }

  static _ChatKey _chatKey(Map<String, dynamic> row) =>
      (updatedAt: row['updated_at'] as String, id: row['id'] as String);

  Future<List<Map<String, dynamic>>> _readChatPage(
    SupabaseClient client, {
    required int limit,
    _ChatKey? before,
    _ChatKey? until,
    bool open = false,
    String? project,
  }) => readWithFirstMessage((excerpt) async {
    var query = client.from('chats').select('$_chatColumns$excerpt');
    if (open) query = query.not('state', 'in', '(ended,failed)');
    if (project != null) query = query.eq('project_id', project);
    if (before != null) {
      final older =
          'updated_at.lt.${before.updatedAt},'
          'and(updated_at.eq.${before.updatedAt},id.gt.${before.id})';
      if (until == null) {
        query = query.or(older);
      } else {
        final newer =
            'updated_at.gt.${until.updatedAt},'
            'and(updated_at.eq.${until.updatedAt},id.lt.${until.id})';
        query = query.or('and(or($older),or($newer))');
      }
    }
    return await query
        .order('updated_at', ascending: false)
        .order('id', ascending: true)
        .limit(1, referencedTable: 'chat_pulls')
        .limit(limit);
  });

  /// Fetches one page from a stable key, keeping already displayed chats
  /// while the normal list refresh continues to read the head of the list.
  Future<void> loadOlderChats({String? project}) async {
    if (loadingOlderChats || !hasOlderChats(project: project)) return;
    final client = _listClient!;
    final gap = _nextHistoryGap(project);
    final before = gap?.next(project) ?? _olderAfter[project] ?? _historyStart!;
    final changes = <String, Map<String, dynamic>?>{};
    _historyChanges = changes;
    notifyListeners();
    try {
      final rows = await _readChatPage(
        client,
        limit: _historyPage + 1,
        before: before,
        until: gap?.end,
        project: project,
      );
      if (!identical(changes, _historyChanges) || !_isListClient(_client)) {
        return;
      }
      final page = rows.take(_historyPage);
      final next = rows.length > _historyPage ? _chatKey(page.last) : null;
      if (gap == null) {
        _olderAfter[project] = next;
      } else if (project == null && next == null) {
        _historyGaps.remove(gap);
      } else {
        gap._after[project] = next;
      }
      final added = <String, Chat>{};
      for (final row in page) {
        final id = row['id'] as String;
        if (changes.containsKey(id) && changes[id] == null) continue;
        if (!_chatRows.containsKey(id)) {
          final merged = {...row, ...?changes[id]};
          added[id] = Chat.fromJson(merged);
          _chatRows[id] = merged;
        }
        _historyChats.add(id);
      }
      if (added.isNotEmpty) {
        chats = Chat.listOrder([...chats, ...added.values]);
        unawaited(unread.update(client, chats, changed: added));
      }
    } finally {
      if (identical(changes, _historyChanges)) {
        _historyChanges = null;
        notifyListeners();
      }
    }
  }

  void _forgetChat(String id) {
    _historyChanges?[id] = null;
    _historyChats.remove(id);
    _recentChats.remove(id);
  }

  Future<void> load({bool recheckWorkers = false}) async {
    final revision = ++_loadRevision;
    final client = _client;
    final account = client?.auth.currentUser?.id;
    if (!_isListClient(client)) {
      if (_listClient != null) {
        final owner = _dispatchAccount()?.owner;
        _chatRows.removeWhere(
          (id, _) => owner == null || _taskRequests[id]?.owner != owner,
        );
      }
      if (_listAccount != null && _listAccount != account) {
        chats = const [];
        loaded = false;
      }
      _listClient = client;
      _listAccount = account;
      _historyStart = null;
      _recentNewest = null;
      _historyGaps.clear();
      _olderAfter.clear();
      _historyChats.clear();
      _recentChats.clear();
      _historyChanges = null;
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
    // Begun here and not on the server as the read begins: it may answer
    // from before their rows went up, though they are there by the time it
    // does.
    final begun = {..._unmade.keys};
    // The workers are a row or two: whether each chat's computer is there
    // is said as soon as they are read, not once every chat is.
    Future<void> readWorkers() async {
      final rows = await client
          .from('workers')
          .select()
          .order('name', ascending: true);
      if (!current()) return;
      _workerRows
        ..clear()
        ..addAll({for (final r in rows) r['id'] as String: r});
      _workersFromRows();
      if (_checkingWorkers) {
        _checkingWorkers = false;
        notifyListeners();
      }
    }

    // Keep an extra page for older live chats so they can be reached from
    // the first screenful of data. History beyond those two reads is on demand.
    Future<
      ({List<Map<String, dynamic>> recent, List<Map<String, dynamic>> open})
    >
    readChats() async {
      final recent = await _readChatPage(client, limit: _listed);
      final open = recent.length < _listed
          ? const <Map<String, dynamic>>[]
          : await _readChatPage(
              client,
              limit: _listed,
              before: _chatKey(recent.last),
              open: true,
            );
      return (recent: recent, open: open);
    }

    // A reconnect may have missed updates or deletions in older pages.
    // Recheck one slice per refresh, rotating by insertion order.
    final checked = {
      for (final id in _historyChats.take(_historyPage)) id: _chatRows[id],
    };
    Future<List<Map<String, dynamic>>?> readHistory() async {
      if (checked.isEmpty) return null;
      try {
        return await readWithFirstMessage(
          (excerpt) async => client
              .from('chats')
              .select('$_chatColumns$excerpt')
              .inFilter('id', checked.keys.toList())
              .limit(1, referencedTable: 'chat_pulls'),
        );
      } catch (_) {
        // A refresh of the visible head can still succeed.
        return null;
      }
    }

    final accountRead = readAccounts();
    try {
      final (_, rows, history) = await (
        readWorkers(),
        readChats(),
        readHistory(),
      ).wait;
      if (!current()) return;
      if (history != null) {
        final found = {for (final row in history) row['id'] as String: row};
        for (final MapEntry(key: id, value: was) in checked.entries) {
          if (!identical(_chatRows[id], was)) continue;
          _historyChats.remove(id);
          if (found[id] case final row?) {
            _chatRows[id] = row;
            _historyChats.add(id);
          } else {
            _forgetChat(id);
            _chatRows.remove(id);
          }
        }
      }
      final tail = rows.recent.length == _listed
          ? _chatKey(rows.recent.last)
          : null;
      if (_olderAfter.isEmpty &&
          _historyChanges == null &&
          _historyGaps.isEmpty) {
        _historyStart = tail;
      } else {
        // A refresh can jump over a span of unseen chats while we were
        // away. Walk that span before resuming the older, saved cursor.
        final previous = _recentNewest;
        if (tail != null && previous != null && _newerThan(tail, previous)) {
          _historyGaps.insert(0, _ChatHistoryGap(tail, previous));
        }
        // Keep the already visited head even when none of it is still
        // among the latest rows.
        _historyChats.addAll(_recentChats);
      }
      _recentNewest = rows.recent.isEmpty ? null : _chatKey(rows.recent.first);
      _recentChats = {for (final row in rows.recent) row['id'] as String};
      _historyChats.removeAll(_recentChats);
      // A chat begun here may not have reached the server when this read
      // started. Older pages are kept alongside the refreshed head.
      final kept = {
        for (final id in {...begun, ..._unmade.keys, ..._historyChats})
          id: ?_chatRows[id],
      };
      _chatRows
        ..clear()
        ..addAll({
          for (final row in [...rows.recent, ...rows.open])
            row['id'] as String: row,
        });
      for (final MapEntry(:key, :value) in kept.entries) {
        _chatRows.putIfAbsent(key, () => value);
      }
      _chatsFromRows();
      _publishWidgetChats();
      unawaited(unread.update(client, chats, live: true));
      error = null;
    } catch (e) {
      if (!current()) return;
      error = e;
    }
    _checkingWorkers = false;
    loaded = true;
    notifyListeners();
    await accountRead;
  }

  /// Read again after an account changed, even if a previous snapshot was
  /// already on its way when the worker published the change.
  Future<void> _reloadAccounts() async {
    final client = _client;
    final owner = client?.auth.currentUser?.id;
    final reading = _readingAccounts;
    if (reading != null &&
        identical(reading.client, client) &&
        reading.owner == owner) {
      await reading.future;
    }
    if (identical(client, _client) && client?.auth.currentUser?.id == owner) {
      await readAccounts();
    }
  }

  Timer? _accountsLater;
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
      final rows = await client
          .from('agent_accounts')
          .select()
          .order('main', ascending: false)
          .order('created_at', ascending: true);
      if (!current()) return false;
      accounts = [for (final row in rows) AgentAccount.fromJson(row)];
    } on PostgrestException catch (error) {
      // Older servers have no catalog. A failed read on a newer server
      // does not establish that the chosen account is gone.
      if (!current() || error.code != 'PGRST205' && error.code != '42P01') {
        return false;
      }
      accounts = const [];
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
  Future<({bool rules, bool allowSets, bool roles})> readChatOptions() async {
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
      final r = await client
          .from('agent_rules')
          .select()
          .order('name', ascending: true);
      rules = [for (final row in r) AgentRule.fromJson(row)];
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
      final r = await client.from('agent_projects').select();
      projects = _byName([for (final row in r) AgentProject.fromJson(row)]);
      notifyListeners();
    } catch (_) {
      // A server without the table yet: no projects to choose.
    }
  }

  AgentProject? project(String? id) =>
      id == null ? null : projects.where((p) => p.id == id).firstOrNull;

  /// What a chat begun in [project] keeps of it: its name, colour, the
  /// words written on it and its folders.
  Map<String, Object?> snapshotOf(AgentProject project) => {
    'name': project.name.trim(),
    'colour': project.colour,
    if (project.instructions.trim().isNotEmpty)
      'instructions': project.instructions.trim(),
    'context': [
      if (project.context.trim().isNotEmpty)
        {'name': project.name.trim(), 'body': project.context.trim()},
    ],
    'sources': {
      for (final s in project.sources)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList(),
  };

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

  /// Project [id] saved as given, or a new one without [id].
  Future<AgentProject> saveProject({
    String? id,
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
      'context': context,
      // Left out unless given: a server from before has no such column.
      'instructions': ?instructions,
      'sources': sources,
      // Kept with the version if [context] changed; else the server keeps
      // who changed it last.
      'changed_by': by,
    };
    final query = id == null
        ? _client!.from('agent_projects').insert(fields)
        : _client!.from('agent_projects').update(fields).eq('id', id);
    final saved = AgentProject.fromJson(await query.select().single());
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
    await saveProject(
      id: project.id,
      name: project.name,
      colour: project.colour,
      context: info.trim(),
      sources: project.sources,
      by: by,
    );
    await retuneProject(project.id);
  }

  /// Project [project]'s instructions, the user's own, written as [text]:
  /// told to its chats as its info is.
  Future<void> setProjectInstructions(AgentProject project, String text) async {
    // Only them: its info may have been changed by an agent since read.
    final row = await _client!
        .from('agent_projects')
        .update({'instructions': text.trim()})
        .eq('id', project.id)
        .select()
        .single();
    final saved = AgentProject.fromJson(row);
    projects = _byName([
      for (final p in projects)
        if (p.id != saved.id) p,
      saved,
    ]);
    notifyListeners();
    await retuneProject(project.id);
  }

  /// Project [id]'s last versions, the latest first.
  Future<List<ProjectVersion>> projectVersions(String id) async {
    final rows = await _client!
        .from('agent_project_versions')
        .select()
        .eq('project_id', id)
        .order('id', ascending: false);
    return [for (final r in rows) ProjectVersion.fromJson(r)];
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
      final r = await client
          .from('agent_allows')
          .select('rule')
          .order('created_at')
          .order('rule');
      allows = [for (final row in r) '${row['rule']}'];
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
      final r = await client.from('agent_allow_sets').select().order('name');
      allowSets = _setsByName([for (final row in r) AllowSet.fromJson(row)]);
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
      final r = await client.from('agent_roles').select().order('name');
      final k = await client.from('agent_subscriptions').select();
      roles = [for (final row in r) AgentRole.fromJson(row)];
      subscriptions = _keptByName([
        for (final row in k) KeptSubscription.fromJson(row),
      ]);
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

  /// The `CLAUDE.md` and memory files on [worker] for [project]'s folders
  /// ([ContextFiles]): what its info can be begun from, as chats no longer
  /// read them.
  Future<List<ContextFile>> readContext(
    String worker,
    AgentProject project,
  ) async {
    final row = await _askWorker(worker, {
      'kind': 'read',
      'sources': snapshotOf(project)['sources'],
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
    Map<String, Object?> fields,
  ) async {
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
      final until = DateTime.now().add(const Duration(seconds: 30));
      while (DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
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
    final owner = _dispatchAccount()?.owner;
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

  List<Chat>? _indexedChats;
  var _chatsById = <String, Chat>{};
  var _childrenById = <String, List<Chat>>{};

  void _indexChats() {
    if (identical(_indexedChats, chats)) return;
    _indexedChats = chats;
    _chatsById = {for (final chat in chats) chat.id: chat};
    _childrenById = {};
    for (final chat in chats) {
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
    final id = Sealing.uuid();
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
      if (project != null) ...{
        'project_id': project.id,
        'project': snapshotOf(project),
      },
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
      'prompt': prompt,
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
    if (selectedTask != null) {
      final scope = _dispatchAccount();
      if (scope == null) throw StateError('Sign in before assigning a task.');
      final request = await _taskDelivery.db.queueTaskDispatch(
        owner: scope.owner,
        selected: selectedTask,
        label: taskAgentLabel!,
        chat: made,
      );
      if (scope != _dispatchAccount()) {
        throw StateError('The account changed before task dispatch.');
      }
      _taskRequests[request.id] = request;
      final shown = chat(request.id) ?? _showOpening(request.chat, const []);
      if (!_making.containsKey(request.id)) _make(request.id);
      return shown;
    }
    final shown = _showOpening(made, files);
    _make(id);
    return shown;
  }

  Chat _showOpening(Map<String, Object?> made, List<Attachment> files) {
    final id = made['id'] as String;
    final at = DateTime.now().toUtc().toIso8601String();
    final row = <String, dynamic>{
      ...made,
      'state': made['state'] ?? 'new',
      'created_at': at,
      'updated_at': at,
    };
    _unmade[id] = (made: made, files: files, row: row);
    // Known here, none or some: its opening shows the moment its chat
    // opens, not a read later — by which its worker may have begun it,
    // and an opening begun is no longer shown as held. Named as
    // [ChatFiles.upload] names them.
    _firstFiles[id] = Future.value(_fileReferences(id, files));
    _chatRows[id] = row;
    final chat = Chat.fromJson(row);
    chats = Chat.listOrder([chat, ...chats.where((c) => c.id != id)]);
    notifyListeners();
    return chat;
  }

  /// Chats begun here whose rows are on their way to the server, by id:
  /// what is asked of one meanwhile goes once it is there ([_madeFirst]).
  /// One that could not go stays, failed, until it does.
  final _making = <String, Future<void>>{};

  /// Of those, what each was begun with, to send again; [row] is what is
  /// listed until the server's own comes.
  final _unmade =
      <
        String,
        ({
          Map<String, Object?> made,
          List<Attachment> files,
          Map<String, dynamic> row,
        })
      >{};

  /// [chat]'s row sent, after its photos and files: Save waited on both,
  /// seconds with photos or a slow line, before the chat even opened.
  void _make(String chat) {
    final making = _making[chat] = _send(chat);
    // Its error is told to whoever waits on it, and shown on the chat.
    unawaited(
      making.then(
        (_) {
          if (identical(_making[chat], making)) _making.remove(chat);
        },
        onError: (Object _) {
          if (_taskRequests.containsKey(chat) &&
              identical(_making[chat], making)) {
            _making.remove(chat);
          }
        },
      ),
    );
  }

  Future<void> _sendTask(TaskDispatch original) async {
    final id = original.id;
    final shown = _unmade[id]?.row;
    final scope = _dispatchAccount();
    if (scope == null ||
        scope.owner != original.owner ||
        original.failure != null) {
      return;
    }
    final (:client, :server, owner: _) = scope;
    try {
      final row = await _taskDelivery.send(
        original,
        sync: () async {
          await Sync.instance.run();
          if (scope != _dispatchAccount() || !Sync.instance.reachedServer) {
            throw Sync.instance.error.value ??
                StateError('Task sync was interrupted.');
          }
        },
        publish: (request) async {
          if (scope != _dispatchAccount()) {
            throw StateError('The account changed before task dispatch.');
          }
          try {
            final result = await client.rpc(
              'dispatch_task_chat',
              params: {
                'p_chat': request.chat,
                'p_label': request.label,
                'p_completed_at': request.completedAt,
                'p_tick_mark': request.tickMark,
                'p_reopen_mark': request.reopenMark,
                'p_cancel': request.cancelled,
                'p_remove': request.removeChat,
              },
            );
            return (result as Map?)?.cast<String, dynamic>();
          } on PostgrestException catch (error) {
            if (error.code != '22023' || request.cancelled) rethrow;
            throw _TaskDispatchRefused(error.message);
          }
        },
      );
      _taskRequests.remove(id);
      if (scope != _dispatchAccount()) return;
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
      if (identical(server, Sync.instance.server)) Sync.instance.soon();
      if (await _taskDelivery.db.taskDispatch(original.owner, id) != null) {
        // A cancellation could have been committed while the create was
        // in flight. Let this send clear its slot, then settle the cancel.
        Timer.run(_resumeTaskDispatches);
      }
    } on _TaskDispatchRefused catch (error) {
      final db = _taskDelivery.db;
      await db.rejectTaskDispatch(original, error.reason);
      final failed = await db.taskDispatch(original.owner, id);
      if (scope != _dispatchAccount()) return;
      if (failed == null) {
        _taskRequests.remove(id);
      } else {
        _taskRequests[id] = failed;
        if (shown != null && identical(_chatRows[id], shown)) {
          _shown(id, {...shown, 'state': 'failed', 'note': error.reason});
        }
      }
    } catch (error) {
      if (scope == _dispatchAccount() && shown != null) {
        final request = _unmade[id];
        if (request != null) {
          final failed = {...shown, 'state': 'failed', 'note': '$error'};
          _unmade[id] = (made: request.made, files: request.files, row: failed);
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
    final (:made, :files, row: shown) = unmade;
    Future<Map<String, dynamic>> insert(Map<String, Object?> fields) =>
        _client!.from('chats').insert(fields).select().single();
    Map<String, dynamic> row;
    try {
      final put = await _put(chat, files);
      // Left out when none, so a server without the column still starts
      // a chat.
      final fields = {...made, if (put.isNotEmpty) 'files': put};
      try {
        row = await insert(fields);
      } on PostgrestException catch (e) {
        // A server without the column yet (PostgREST's "no such column")
        // still starts the chat, titled in the message's language.
        if (e.code != 'PGRST204' || !e.message.contains('language')) rethrow;
        row = await insert({...fields}..remove('language'));
      }
    } catch (e) {
      unawaited(_unput(chat));
      // Shown failed, and why, in place of the chat that never began:
      // Again sends it once more ([again]).
      if (_unmade.containsKey(chat)) {
        final failed = {...shown, 'state': 'failed', 'note': '$e'};
        _unmade[chat] = (made: made, files: files, row: failed);
        _shown(chat, failed);
      }
      rethrow;
    }
    _unmade.remove(chat);
    _lines[chat]?.join();
    // Gone up with it: the copies here are no one's now.
    _letGo(files);
    // The server's row, unless realtime brought a later one first.
    if (identical(_chatRows[chat], shown)) _shown(chat, row);
  }

  /// [files], copies on this device a new chat was handed, deleted.
  static void _letGo(List<Attachment> files) {
    for (final a in files) {
      final folder = Attachments.instance.fileOf(a)?.parent;
      if (folder == null) continue;
      unawaited(
        folder.delete(recursive: true).then((_) {}, onError: (Object _) {}),
      );
    }
  }

  void _shown(String chat, Map<String, dynamic> row) {
    if (!_chatRows.containsKey(chat)) return;
    _chatRows[chat] = row;
    final changed = Chat.fromJson(row);
    chats = Chat.listOrder([
      for (final c in chats)
        if (c.id == chat) changed else c,
    ]);
    notifyListeners();
  }

  /// Once [chat]'s row is on the server, if it was begun here: throws what
  /// kept it from going.
  Future<void> _madeFirst(String chat) async {
    if (_making[chat] case final making?) await making;
    if (_taskRequests[chat]?.failure case final reason?) {
      throw StateError(reason);
    }
  }

  /// [ids]' rows on the server, those that could go.
  Future<void> _madeAll(Iterable<String> ids) => Future.wait([
    for (final id in ids)
      if (_making[id] case final making?)
        making.then((_) {}, onError: (Object _) {}),
  ]);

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
    List<Attachment> files = const [],
    ValueChanged<String>? onLocalMessage,
  }) async {
    final client = _client!;
    final user = client.auth.currentUser?.id;
    final copies = _keepPhotos(chat, files);
    final sent = _in(
      chat,
      'line',
      data: text,
      over: over,
      onLocalMessage: onLocalMessage,
      files: _fileReferences(chat, files),
      prepare: files.isEmpty ? null : () => _put(chat, files, copies: copies),
    );
    if (user != null) {
      for (final file in files.where((file) => file.isImage)) {
        ChatPhotos.instance.sending(client, user, _fileKey(chat, file), sent);
      }
    }
    await sent;
  }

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

  /// [files], copies on this device, put on the server for [chat]'s worker
  /// to take down, and named as a message names them. Keyed by each
  /// copy's own folder, a uuid: the server takes no other letters than
  /// Latin in a key, and the name goes beside it.
  Future<List<Map<String, Object?>>> _put(
    String chat,
    List<Attachment> files, {
    Future<void>? copies,
  }) async {
    if (files.isEmpty) return const [];
    final client = _client!;
    final kept = copies ?? _keepPhotos(chat, files);
    try {
      return [
        for (final a in files)
          if (Attachments.instance.fileOf(a) case final file?)
            await ChatFiles.upload(
              client,
              _fileKey(chat, a),
              file,
              name: a.name,
              mime: a.mime,
              size: a.size,
              upsert: true,
            ),
      ];
    } finally {
      // The compose flow can delete its picked copies as soon as we return.
      await kept;
    }
  }

  static String _fileKey(String chat, Attachment file) =>
      '$chat/${p.dirname(file.file)}';

  static List<Map<String, Object?>> _fileReferences(
    String chat,
    List<Attachment> files,
  ) => [
    for (final a in files)
      if (Attachments.instance.fileOf(a) != null)
        {
          'key': _fileKey(chat, a),
          'name': a.name,
          'mime': a.mime,
          'size': a.size,
        },
  ];

  Future<void> _keepPhotos(String chat, List<Attachment> files) async {
    final client = _client;
    final user = client?.auth.currentUser?.id;
    if (client == null || user == null) return;
    await Future.wait([
      for (final a in files)
        if (a.isImage)
          if (Attachments.instance.fileOf(a) case final file?)
            ChatPhotos.instance.remember(client, user, _fileKey(chat, a), file),
    ]);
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
    bool carryOn = false,
  }) async {
    await _madeFirst(chat);
    final row = await _client!
        .from('chat_later')
        .insert({
          'chat_id': chat,
          'data': text,
          'send_at': at.toUtc().toIso8601String(),
          'key': '${carryOn ? CarryOn.key : ''}${_key()}',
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

  /// [chat] subscribed to [repo]'s pull requests (null: its folder's), or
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

  Future<void> stop(String chat) => _in(chat, 'stop');

  bool canStartAgain(String chat) => _taskRequests[chat]?.failure == null;

  /// The worker picks up a saved `new` row when it next scans for chats.
  bool startQueued(String chat) =>
      _chatRows[chat]?['state'] == 'new' && !_unmade.containsKey(chat);

  /// Started again; begun here and never sent, sent again ([_make]).
  Future<void> again(String chat) async {
    if (!canStartAgain(chat)) return;
    final unmade = _unmade[chat];
    if (unmade == null) return _in(chat, 'start');
    if (_making.containsKey(chat) &&
        (_taskRequests.containsKey(chat) || unmade.row['state'] != 'failed')) {
      return _madeFirst(chat);
    }
    final row = {
      ...unmade.row,
      'state': unmade.made['state'] ?? 'new',
      'note': null,
    };
    _unmade[chat] = (made: unmade.made, files: unmade.files, row: row);
    _shown(chat, row);
    _make(chat);
    return _madeFirst(chat);
  }

  /// A chat left waiting — for its task's day, or for the user — started
  /// now: asked of its worker as a new one is. Returns whether the server
  /// accepted the transition from waiting.
  Future<bool> startNow(String chat) async {
    await _madeFirst(chat);
    final rows = await _client!
        .from('chats')
        .update({'state': 'new'})
        .eq('id', chat)
        .eq('state', 'waiting')
        .select();
    final row = rows.firstOrNull;
    if (row == null) return false;
    final started = Chat.fromJson(row);
    // Realtime may have already shown the worker claiming the chat.
    if (this.chat(chat)?.state != ChatState.waiting) return true;
    _chatRows[chat] = row;
    chats = Chat.listOrder([
      for (final c in chats)
        if (c.id == chat) started else c,
    ]);
    notifyListeners();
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
        : [...?kept, ...await _put(chat.id, added)];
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
      final user = _client!.auth.currentUser?.id;
      final gone = [
        for (final f in had ?? const <Map>[])
          if (!left.contains(f['key']) &&
              ChatFiles.objectId(chat.id, f['key']) != null)
            '$user/${f['key']}',
      ];
      if (user != null && gone.isNotEmpty) {
        unawaited(
          _client!.storage
              .from(ChatFiles.bucket)
              .remove(gone)
              .then((_) {}, onError: (Object _) {}),
        );
      }
    }
    final changed = Chat.fromJson(row);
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
    final changed = Chat.fromJson(row);
    _chatRows[chat] = row;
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
    final gone = {
      ...ids,
      for (final id in ids) ...subchatsOf(id).map((c) => c.id),
    };
    if (gone.isEmpty) return;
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
    final remote = gone.difference({...queued, ...failed});
    if (remote.isNotEmpty) {
      await _madeAll(remote);
      await _client!.from('chats').delete().inFilter('id', [...remote]);
    }
    for (final chat in gone) {
      _letGo(_unmade.remove(chat)?.files ?? const []);
      _drafts.remove(chat);
      _replyDrafts.remove(chat);
      _failedReplies.remove(chat);
      _unheard.remove(chat);
      _forgetChat(chat);
      _chatRows.remove(chat);
      if (!failed.contains(chat)) unawaited(_unput(chat));
    }
    chats = [
      for (final c in chats)
        if (!gone.contains(c.id)) c,
    ];
    notifyListeners();
    if (queued.isNotEmpty) _resumeTaskDispatches();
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

  /// Photos and any undelivered files are removed with the chat.
  Future<void> _unput(String chat) async {
    try {
      final client = _client!;
      final folder = '${client.auth.currentUser!.id}/$chat';
      final bucket = client.storage.from(ChatFiles.bucket);
      const limit = 100;
      while (true) {
        final left = await bucket.list(
          path: folder,
          searchOptions: const SearchOptions(limit: limit),
        );
        if (left.isEmpty) return;
        final removed = await bucket.remove([
          for (final f in left) '$folder/${f.name}',
        ]);
        if (left.length < limit || removed.isEmpty) return;
      }
    } catch (_) {
      // Offline, or a server without the bucket: they wait there.
    }
  }

  /// Input for the program itself, which it waits on as it is typed.
  static const _typed = {'keys', 'line', 'answer', 'interrupt', 'edit'};

  final _inputSends = <String, Future<void>>{};
  final _savingLines = <(SupabaseClient, String?, String), int>{};
  final _sendChanges = ValueNotifier(0);

  Listenable get sendChanges => _sendChanges;

  ChatSendStatus? sendStatus(Chat chat) {
    if (!chat.inChat ||
        !const {
          ChatState.idle,
          ChatState.finished,
          ChatState.yourTurn,
        }.contains(chat.state)) {
      return null;
    }
    final client = _client;
    if (client == null) return null;
    final owner = (client, client.auth.currentUser?.id, chat.id);
    if (_savingLines.containsKey(owner)) return ChatSendStatus.sending;
    final previous = (chat.state, chat.updatedAt);
    if (_unheard[chat.id]?.values.any(
          (line) => line.owner == owner && line.previous == previous,
        ) ??
        false) {
      return ChatSendStatus.queued;
    }
    return null;
  }

  /// Keep input in invocation order for each chat. The broadcast can wake
  /// its worker sooner, but can carry a command only after the row commits.
  Future<void> _in(
    String chat,
    String kind, {
    String? data,
    int? cols,
    int? rows,
    TalkFeed? over,
    ValueChanged<String>? onLocalMessage,
    List<Map<String, Object?>> files = const [],
    Future<List<Map<String, Object?>>> Function()? prepare,
  }) {
    final line = _lines[chat];
    final key = _key();
    final kept = kind == 'line';
    final client = _client!;
    final user = client.auth.currentUser?.id;
    final owner = (client, user, chat);
    final before = kept ? this.chat(chat) : null;
    final showStatus =
        kept &&
        before?.inChat == true &&
        (data?.trim().isNotEmpty == true || files.isNotEmpty);
    if (showStatus) {
      _savingLines.update(owner, (count) => count + 1, ifAbsent: () => 1);
      _sendChanges.value++;
    }
    if (kept && over != null) {
      over.said(data ?? '', key, files: files);
      onLocalMessage?.call('u$key');
    }
    final saved = (_inputSends[chat] ?? Future<void>.value()).then((_) async {
      List<Map<String, Object?>> sentFiles;
      try {
        await _madeFirst(chat);
        if (!identical(client, _client) ||
            client.auth.currentUser?.id != user) {
          throw StateError('The account changed.');
        }
        sentFiles = prepare == null ? files : await prepare();
        if (!identical(client, _client) ||
            client.auth.currentUser?.id != user) {
          throw StateError('The account changed.');
        }
        await client.from('chat_in').insert({
          'chat_id': chat,
          'kind': kind,
          'data': ?data,
          'cols': ?cols,
          'rows': ?rows,
          'key': key,
          if (sentFiles.isNotEmpty) 'files': sentFiles,
        });
      } catch (_) {
        if (kept) over?.unsaid(key);
        rethrow;
      }
      if (kept) {
        final feeds = {?over, ...?_talking[chat]};
        // The worker can echo the message before its insert response returns.
        if (!feeds.any((feed) => feed._transcript.confirmed('u$key'))) {
          (_unheard[chat] ??= {})[key] = (
            text: data ?? '',
            files: sentFiles,
            at: DateTime.now(),
            owner: owner,
            previous: showStatus ? (before!.state, before.updatedAt) : null,
          );
          for (final feed in feeds) {
            feed
              ..said(data ?? '', key, files: sentFiles)
              ..queued(key);
          }
        }
      }
      if (_typed.contains(kind)) {
        line?.cast({
          'kind': kind,
          'data': data,
          'key': key,
          if (sentFiles.isNotEmpty) 'files': sentFiles,
        });
      }
    });
    final sent = showStatus
        ? saved.whenComplete(() {
            final remaining = _savingLines[owner]! - 1;
            if (remaining == 0) {
              _savingLines.remove(owner);
            } else {
              _savingLines[owner] = remaining;
            }
            _sendChanges.value++;
          })
        : saved;
    final settled = _inputSends[chat] = sent.then(
      (_) {},
      onError: (Object _) {},
    );
    unawaited(
      settled.then((_) {
        if (identical(_inputSends[chat], settled)) _inputSends.remove(chat);
      }),
    );
    return sent;
  }

  static final _random = Random();

  static String _key() => [
    for (var i = 0; i < 12; i++)
      'abcdefghijklmnopqrstuvwxyz0123456789'[_random.nextInt(36)],
  ].join();

  /// What [chat]'s terminal has written, from its latest snapshot on, then
  /// each piece as it comes. A piece is handed over once, in order; a
  /// snapshot after the first is the screen as it already is, and skipped.
  ChatFeed feed(String chat, void Function(String data) onData) =>
      ChatFeed._(_client!, chat, onData, _hold(chat), () => _release(chat));

  /// What [chat] has said as a chat, kept up as it says more.
  TalkFeed talk(String chat, {Future<void>? showHistoryAfter}) {
    if (talksForTest?.call(chat) case final feed?) return feed;
    late final TalkFeed feed;
    feed = TalkFeed._(
      _client!,
      chat,
      _hold(chat),
      () {
        final feeds = _talking[chat];
        feeds?.remove(feed);
        if (feeds?.isEmpty ?? false) _talking.remove(chat);
        _release(chat);
      },
      showHistoryAfter: showHistoryAfter,
      writtenBack: (key) {
        final lines = _unheard[chat];
        if (lines?.remove(key) case final line?) {
          if (lines!.isEmpty) _unheard.remove(chat);
          if (line.previous != null) _sendChanges.value++;
        }
      },
    );
    (_talking[chat] ??= {}).add(feed);
    for (final MapEntry(:key, :value) in [...?_unheard[chat]?.entries]) {
      feed
        ..said(value.text, key, files: value.files, at: value.at)
        ..queued(key);
    }
    return feed;
  }

  /// Lines kept for each chat, by key, that no feed has yet heard its
  /// worker write back: shown in a feed opened meanwhile. Left before its
  /// row was kept, a chat had none of them to keep, and its worker may
  /// have taken the row before it was opened again — while it woke its
  /// program, seconds — so the queue read then had it neither: the
  /// message was gone until written back.
  final _unheard =
      <
        String,
        Map<
          String,
          ({
            String text,
            List<Map<String, Object?>> files,
            DateTime at,
            (SupabaseClient, String?, String) owner,
            (ChatState, DateTime)? previous,
          })
        >
      >{};

  /// Each chat's open feeds: a line kept by the server is shown in each,
  /// one opened while it was being sent (having read the queue without
  /// it) too.
  final _talking = <String, Set<TalkFeed>>{};

  /// A chat's feed made by a test, in place of the server's.
  @visibleForTesting
  TalkFeed Function(String chat)? talksForTest;

  /// Each open chat's private channel, shared by its feeds: of two joins
  /// to one topic from one socket, the server keeps only the later.
  final _lines = <String, _ChatLine>{};

  RealtimeChannel _hold(String chat) {
    final line = _lines[chat] ??= _ChatLine(_client!, chat);
    // A chat begun here joins once its row is on the server ([_send]):
    // the server lets a device in by that row, and a join it refuses is
    // never tried again, so the chat opened at Save heard nothing live.
    if (!_unmade.containsKey(chat)) line.join();
    line.holders++;
    return line.channel;
  }

  /// Whether [chat]'s private channel has been joined: for tests.
  @visibleForTesting
  bool? lineJoined(String chat) => _lines[chat]?.joined;

  void _release(String chat) {
    final line = _lines[chat];
    if (line == null || --line.holders > 0) return;
    _lines.remove(chat);
    unawaited(line.client.removeChannel(line.channel));
  }
}

/// A chat's private channel, `chat:<id>`: what the worker says as it
/// happens comes on it, and typed input goes on it ahead of its row.
class _ChatLine {
  final SupabaseClient client;
  final RealtimeChannel channel;
  int holders = 0;
  bool joined = false;

  _ChatLine(this.client, String chat)
    : channel = client.channel(
        'chat:$chat',
        opts: const RealtimeChannelConfig(private: true),
      );

  /// Joined once: broadcasts need no binding at the join, so the feeds
  /// holding it add theirs after. What is cast before waits for it.
  void join() {
    if (joined) return;
    joined = true;
    channel.subscribe();
  }

  /// Input heard by the worker at once — a copy: the client writes its own
  /// keys into the map it is given.
  void cast(Map<String, dynamic> input) => unawaited(
    channel
        .sendBroadcastMessage(event: 'in', payload: {...input})
        .then((_) {}, onError: (Object _) {}),
  );
}

/// A broadcast's own payload, whether or not it comes wrapped.
Map<String, dynamic> _payloadOf(Map<String, dynamic> message) =>
    message['payload'] is Map
    ? Map<String, dynamic>.from(message['payload'] as Map)
    : message;

/// A chat's output as it is read back and comes in.
class ChatFeed {
  final SupabaseClient _client;
  final String chat;
  final TermOrder _order;
  final VoidCallback _release;

  RealtimeChannel? _channel;

  /// Rows heard while the past is read wait in [_early].
  bool _caughtUp = false;
  final _early = <Map<String, dynamic>>[];
  bool _closed = false;
  Timer? _poll;

  ChatFeed._(
    this._client,
    this.chat,
    void Function(String data) onData,
    RealtimeChannel line,
    this._release,
  ) : _order = TermOrder(onData) {
    line.onBroadcast(
      event: 'out',
      callback: (message) {
        if (!_closed) _order.piece(_payloadOf(message));
      },
    );
    _channel = _client
        .channel('caldo-chat-$chat')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chat_out',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) => _heard(change.newRecord),
        )
        .subscribe();
    unawaited(_catchUp());
    // Realtime can drop a piece, or the channel; a read now and then
    // fills the gap.
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _fill());
  }

  Future<void> _catchUp() async {
    final snaps = await _client
        .from('chat_out')
        .select('seq')
        .eq('chat_id', chat)
        .eq('snap', true)
        .order('seq', ascending: false)
        .limit(1);
    final from = snaps.isEmpty ? 0 : snaps.first['seq'] as int;
    await _read(from, snapsToo: true);
    _caughtUp = true;
    final early = [..._early]..sort((a, b) => _seq(a).compareTo(_seq(b)));
    _early.clear();
    for (final row in early) {
      _heard(row);
    }
  }

  Future<void> _read(int from, {bool snapsToo = false}) async {
    var next = from;
    while (!_closed) {
      final rows = await _client
          .from('chat_out')
          .select('seq, data, snap')
          .eq('chat_id', chat)
          .gte('seq', next)
          .order('seq', ascending: true)
          .limit(200);
      for (final row in rows) {
        _hand(row, snapsToo: snapsToo && _order.last < 0);
      }
      if (rows.length < 200) break;
      next = _seq(rows.last) + 1;
    }
  }

  void _heard(Map<String, dynamic> row) {
    if (_closed) return;
    if (!_caughtUp) {
      _early.add(row);
      return;
    }
    if (_seq(row) > _order.last + 1) {
      // One missed: read from where it was, which brings this one too.
      unawaited(_fill());
      return;
    }
    _hand(row);
  }

  bool _filling = false;

  Future<void> _fill() async {
    if (!_caughtUp || _filling || _closed) return;
    _filling = true;
    try {
      await _read(_order.last + 1);
    } catch (_) {
      // Offline; the next poll tries again.
    } finally {
      _filling = false;
    }
  }

  void _hand(Map<String, dynamic> row, {bool snapsToo = false}) {
    if (_closed) return;
    _order.row(
      _seq(row),
      row['data'] as String,
      snap: row['snap'] == true,
      snapsToo: snapsToo,
    );
  }

  static int _seq(Map row) => row['seq'] as int;

  void close() {
    if (_closed) return;
    _closed = true;
    _poll?.cancel();
    final channel = _channel;
    if (channel != null) unawaited(_client.removeChannel(channel));
    _release();
  }
}

/// A terminal's output put in order from the two ways it comes: rows of
/// `chat_out`, the record, a few times a second and heard through Postgres
/// changes a quarter of a second or so late; and pieces broadcast as the
/// worker reads them, heard within milliseconds. A piece says where in
/// the worker's run of output it starts and where its row does, so
/// whichever brings a stretch first draws it and the other is passed over.
class TermOrder {
  final void Function(String data) onData;

  TermOrder(this.onData);

  /// The last row taken.
  int last = -1;

  /// The worker's run the places below count in: a worker started again
  /// counts from nothing.
  Object? _life;

  /// Where rows not yet taken start in the run, as pieces and rows tell.
  final _starts = <int, int>{};

  /// How far into the run is drawn; null until a piece has placed it.
  int? _drawn;

  /// Pieces not drawn yet, by where they start.
  final _held = SplayTreeMap<int, String>();

  /// A row, in order. The first may be a snapshot, which draws the screen
  /// from nothing ([snapsToo]); one after it is a picture of what is drawn
  /// already.
  void row(int seq, String data, {bool snap = false, bool snapsToo = false}) {
    if (seq <= last) return;
    final start = seq == last + 1 ? _starts[seq] : null;
    last = seq;
    _starts.removeWhere((s, _) => s <= seq);
    if (snap) {
      // A worker taken up again snaps first, counting afresh.
      _forget();
      if (snapsToo) onData(data);
      return;
    }
    final drawn = _drawn;
    if (start == null || drawn == null) {
      onData(data);
    } else if (start + data.length > drawn) {
      onData(data.substring(max(0, drawn - start)));
    }
    if (start == null) {
      _drawn = null;
    } else {
      _drawn = max(drawn ?? 0, start + data.length);
      _starts[seq + 1] = start + data.length;
    }
    _drain();
  }

  /// A broadcast piece: `life`, `seq` and `start` of its row, `at` where
  /// it starts itself, and its `data`.
  void piece(Map<String, dynamic> p) {
    final seq = p['seq'], start = p['start'], at = p['at'], data = p['data'];
    if (seq is! int || start is! int || at is! int || data is! String) return;
    if (p['life'] != _life) {
      _forget();
      _life = p['life'];
    }
    if (seq > last) _starts[seq] ??= start;
    if (data.isNotEmpty) {
      _held.update(
        at,
        (had) => had.length >= data.length ? had : data,
        ifAbsent: () => data,
      );
    }
    _drain();
  }

  /// Draws the held pieces that carry on from what is drawn. Until a piece
  /// has said where the next row starts, there is nothing to carry on from.
  void _drain() {
    final placed = _drawn ??= _starts[last + 1];
    if (placed == null) {
      while (_held.length > 500) {
        _held.remove(_held.firstKey());
      }
      return;
    }
    var drawn = placed;
    while (_held.isNotEmpty && _held.firstKey()! <= drawn) {
      final at = _held.firstKey()!;
      final data = _held.remove(at)!;
      if (at + data.length > drawn) {
        onData(data.substring(drawn - at));
        drawn = at + data.length;
      }
    }
    _drawn = drawn;
  }

  void _forget() {
    _drawn = null;
    _starts.clear();
    _held.clear();
  }
}

/// A pull request a chat opened, as its worker saw `gh pr create` go by.
typedef ChatPull = ({String repo, int number, String? url, DateTime? at});

/// A chat's items, read from the newest page back and kept up by realtime; and the
/// words of an answer as they are written, heard on the chat's private
/// channel before the item that ends them is.
class TalkFeed extends ChangeNotifier {
  final SupabaseClient? _client;
  final String? _photoUser;
  final String chat;

  static const _recentCount = 50;
  static final _recent =
      Expando<({String user, Map<String, List<ChatItem>> chats})>();
  Map<String, List<ChatItem>>? _cache;
  final ChatTranscript _transcript;
  List<ChatItem> get items => _transcript.items;
  bool loaded = false;

  /// Answers being written, by item: their words so far. Told apart from
  /// [items] so a word arriving redraws only the answer it is in.
  final pieces = ValueNotifier<Map<String, String>>(const {});

  /// The chat's state as last broadcast — sooner than its row, which the
  /// list of chats is read from; null once the row has caught up.
  final state = ValueNotifier<String?>(null);

  /// What the chat has spent as last broadcast: said on every request, its
  /// row only at a turn's end. Null until one is heard, then always at
  /// least as new as the row.
  final usage = ValueNotifier<ChatUsage?>(null);

  RealtimeChannel? _rows;

  /// Whether realtime is bringing [_rows]' changes as they happen.
  bool _heard = false;
  final VoidCallback? _release;

  /// Told the key of each line of the user's the worker has written back.
  final void Function(String key)? _writtenBack;
  Timer? _poll;
  bool _closed = false;

  /// The page of history being read, for whoever else wants it read.
  Future<void>? _historyRead;
  bool _readingRecent = false;
  bool _historyComplete = false;
  int? _before;
  Future<void>? _showHistoryAfter;
  Set<String>? _liveDuringHistory;

  /// Whether the reader has come near the earliest item read, and the page
  /// before it is wanted ([wantOlder]).
  bool _wantOlder = false;

  /// Whether everything the chat has said has been read.
  bool get historyComplete => _historyComplete;

  /// The page before the earliest item read, fetched as the reader scrolls
  /// up towards it. The whole history used to be read the moment a chat
  /// opened, five hundred items a page however long it ran — a long
  /// chat's every tool and its output, most of it never scrolled to.
  void wantOlder() {
    if (_historyComplete || _wantOlder || _before == null) return;
    _wantOlder = true;
    unawaited(_readHistory());
  }

  /// [items] as they are, heard from nothing: for tests.
  @visibleForTesting
  TalkFeed.held(this.chat, List<ChatItem> items, {SupabaseClient? client})
    : _client = client,
      _photoUser = client?.auth.currentUser?.id,
      _release = null,
      _writtenBack = null,
      _transcript = ChatTranscript() {
    _transcript.take(items, history: true);
    loaded = true;
  }

  /// Words of an answer as the channel brings them: for tests.
  @visibleForTesting
  void hear(Map<String, dynamic> message) => _piece(message);

  /// An item as the worker writes it: for tests.
  @visibleForTesting
  void hearItem(Map<String, dynamic> row) => _receiveItem(row);

  void _receiveItem(Map<String, dynamic> row) {
    _liveDuringHistory?.add(row['id'] as String);
    _take([row]);
  }

  TalkFeed._(
    SupabaseClient client,
    this.chat,
    RealtimeChannel line,
    VoidCallback release, {
    Future<void>? showHistoryAfter,
    void Function(String key)? writtenBack,
  }) : _client = client,
       _photoUser = client.auth.currentUser?.id,
       _release = release,
       _showHistoryAfter = showHistoryAfter,
       _writtenBack = writtenBack,
       _transcript = ChatTranscript(acknowledge: writtenBack) {
    final user = client.auth.currentUser?.id;
    if (user != null) {
      var recent = _recent[client];
      if (recent?.user != user) {
        recent = (user: user, chats: <String, List<ChatItem>>{});
        _recent[client] = recent;
      }
      final cache = _cache = recent!.chats;
      final saved = cache.remove(chat);
      if (saved != null) {
        cache[chat] = saved;
        _transcript.restoreRecent(saved);
        loaded = true;
      }
    }
    _rows = client
        .channel('caldo-talk-$chat')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_items',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) {
            if (change.eventType != PostgresChangeEvent.delete) {
              _receiveItem(change.newRecord);
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'chat_in',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) {
            final row = change.newRecord;
            if (row['delivery_issue'] == null) return;
            if (row['key'] case final String key) {
              _writtenBack?.call(key);
              unsaid(key);
            }
          },
        )
        .subscribe(
          (status, _) => _heard = status == RealtimeSubscribeStatus.subscribed,
        );
    line
        .onBroadcast(event: 'delta', callback: _piece)
        .onBroadcast(
          event: 'item',
          callback: (message) => _receiveItem(_payloadOf(message)),
        )
        .onBroadcast(
          event: 'state',
          callback: (message) {
            if (!_closed) state.value = _payloadOf(message)['state'] as String?;
          },
        )
        .onBroadcast(
          event: 'usage',
          callback: (message) {
            if (!_closed) usage.value = ChatUsage.of(_payloadOf(message));
          },
        );
    unawaited(_readHistory());
    unawaited(_readQueued());
    // Realtime can drop a change; the last few are read again now and then.
    // Every six seconds that was half a megabyte a minute of tools' output
    // read again, with realtime there all along: then only every thirty.
    var ticks = 0;
    _poll = Timer.periodic(const Duration(seconds: 6), (_) {
      unawaited(_readHistory());
      if (_heard && ++ticks % 5 != 0) return;
      if (_before != null || _historyComplete) unawaited(_readRecent());
    });
  }

  // Select every column so older servers without the timestamp also answer.
  PostgrestFilterBuilder<List<Map<String, dynamic>>> _rowsForChat() =>
      _client!.from('chat_items').select().eq('chat_id', chat);

  Future<void> _readHistory() {
    if (_historyComplete) return Future.value();
    return _historyRead ??= _readHistoryNow().whenComplete(
      () => _historyRead = null,
    );
  }

  /// Whether this session's pages reach back to the item [seq], or to what
  /// was said by [since]: everything said after is among [items]. Items
  /// kept from the chat's last opening may leave a gap before the newest
  /// page, so only what was read now counts.
  bool reaches({int? seq, DateTime? since}) {
    if (_historyComplete) return true;
    final before = _before;
    if (before == null) return false;
    if (seq != null) return before <= seq + 1;
    if (since == null) return true;
    final at = _transcript.timeAt(before);
    return at == null || !at.isAfter(since);
  }

  /// Pages read back, up to [pages] of them, until they [reaches] [seq] or
  /// [since]: so a chat opens at the first thing unread.
  Future<void> readBack({int? seq, DateTime? since, int pages = 5}) async {
    if (_client == null) return;
    if (_before == null) await _readHistory();
    while (!_closed && pages-- > 0 && !reaches(seq: seq, since: since)) {
      _wantOlder = true;
      await _readHistory();
    }
  }

  Future<void> _readHistoryNow() async {
    try {
      while (!_closed && !_historyComplete) {
        final before = _before;
        // The latest page at once; one before it only when wanted.
        if (before != null && !_wantOlder) break;
        final limit = before == null ? _recentCount : 200;
        final query = _rowsForChat();
        final entrance = _showHistoryAfter;
        final live = _liveDuringHistory = entrance == null ? null : <String>{};
        final rows = await (before == null ? query : query.lt('seq', before))
            .order('seq', ascending: false)
            .limit(limit);
        // Fetch during the slide, but merge and lay out the fetched history
        // once it ends. Cached and live messages can still show immediately.
        if (entrance != null) {
          await entrance;
          _showHistoryAfter = null;
        }
        if (_closed) return;
        if (rows.isNotEmpty) _before = rows.last['seq'] as int;
        _historyComplete = rows.length < limit;
        final first = !loaded;
        loaded = true;
        if (before != null) _wantOlder = false;
        // The saved page can contain an older version of an item heard
        // since this request started. Its row still counts for pagination.
        var apply = rows;
        var reactionsChanged = false;
        if (live != null && live.isNotEmpty) {
          apply = [];
          for (final row in rows) {
            final id = row['id'] as String;
            if (!live.contains(id)) {
              apply.add(row);
            } else if (ChatItem.reactionFromJson(row) case final reaction?) {
              // A newer worker broadcast may carry no reaction of its own.
              reactionsChanged |= _transcript.reacted(id, reaction);
            }
          }
        }
        _take(apply, history: true, announce: !first && !reactionsChanged);
        if (first || reactionsChanged) notifyListeners();
      }
    } catch (_) {
      // Resume at the same page on the next poll, or the next scroll.
      _wantOlder = false;
    } finally {
      _liveDuringHistory = null;
    }
  }

  Future<void> _readRecent() async {
    if (_readingRecent) return;
    _readingRecent = true;
    try {
      var from = latestConfirmedSeq - 40;
      while (!_closed) {
        final rows = await _rowsForChat()
            .gte('seq', from)
            .order('seq', ascending: true)
            .limit(500);
        _take(rows, history: true);
        if (rows.length < 500) break;
        from = (rows.last['seq'] as int) + 1;
      }
    } catch (_) {
      // Realtime can still deliver updates until the next poll.
    } finally {
      _readingRecent = false;
    }
  }

  int get latestConfirmedSeq => _transcript.latestConfirmedSeq;

  void _take(
    List<Map<String, dynamic>> rows, {
    bool history = false,
    bool announce = true,
  }) {
    if (_closed) return;
    if (_transcript.take(rows.map(ChatItem.fromJson), history: history)) {
      _changed(announce: announce);
    }
  }

  void _changed({bool announce = true}) {
    pieces.value = _transcript.pieces;
    if (announce) notifyListeners();
  }

  /// The user's words shown at once, before the worker has said them back;
  /// its item, when it comes by the same id, takes their place.
  void said(
    String text,
    String key, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
  }) {
    if (!_closed && _transcript.said(text, key, files: files, at: at)) {
      _changed();
    }
  }

  /// The first message of a held chat, ahead of any later local sends.
  void opening(
    String text, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
  }) {
    if (!_closed && _transcript.opening(text, files: files, at: at)) {
      _changed();
    }
  }

  /// A chat begun and not yet heard from: its first message, [text] with
  /// [files], shown on its way as [opening] shows it while held. Its
  /// worker says it back only once it has made the chat's folder and
  /// started its program — seconds after taking it — and the chat showed
  /// nothing meanwhile if opened, or opened again, once taken. Not for a
  /// chat that has said anything of the user's already: one begun anew
  /// without its opening, or from before openings were said back so.
  Future<void> openingOnItsWay(
    String text, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
  }) async {
    if (_transcript.hasOpening) return;
    if (_client != null) {
      await _readHistory();
      if (!_historyComplete) return;
    }
    if (_closed || items.any((i) => i.kind == 'user' && !pending(i))) return;
    opening(text, files: files, at: at);
  }

  /// Lines sent and still waiting in `chat_in` for a worker that is away:
  /// shown as on their way, as they were when sent, after the app has been
  /// closed in between. Each keeps its key, so the worker's item replaces
  /// it.
  Future<void> _readQueued() async {
    try {
      final rows = await _client!
          .from('chat_in')
          .select()
          .eq('chat_id', chat)
          .eq('kind', 'line')
          .not('key', 'is', null)
          .order('id', ascending: true);
      for (final row in rows) {
        if (row['delivery_issue'] != null) {
          final key = row['key'] as String;
          _writtenBack?.call(key);
          unsaid(key);
          continue;
        }
        final files = row['files'];
        said(
          row['data'] as String? ?? '',
          row['key'] as String,
          files: files is List
              ? [for (final f in files.whereType<Map>()) f.cast()]
              : const [],
          at: DateTime.tryParse(row['created_at'] as String? ?? ''),
        );
        queued(row['key'] as String);
      }
    } catch (_) {
      // Shown when the worker writes them back.
    }
  }

  /// Words shown by [said] kept in `chat_in`: they wait there for the worker.
  void queued(String key) => _transcript.queued(key);

  /// Takes back an outgoing line if the worker has yet to confirm it.
  void unsaid(String key) {
    if (!_closed && _transcript.unsaid(key)) _changed();
  }

  /// Whether [item] is still on its way to the agent.
  static bool pending(ChatItem item) => ChatTranscript.pending(item);

  bool canReact(ChatItem item) =>
      _client != null &&
      item.reaction != null &&
      !pending(item) &&
      (item.kind == 'user' || item.kind == 'text');

  final _savingReactions = <String>{};

  Future<void> setReaction(ChatItem item, String? emoji) async {
    if (_closed || !canReact(item) || !_savingReactions.add(item.id)) return;
    try {
      // Only write the reaction. The worker may edit the message meanwhile.
      final row = await _client!
          .from('chat_items')
          .update({'reaction': emoji})
          .eq('chat_id', chat)
          .eq('id', item.id)
          .select('reaction,reaction_version')
          .single();
      final reaction = ChatItem.reactionFromJson(row)!;
      if (!_closed && _transcript.reacted(item.id, reaction)) _changed();
    } finally {
      _savingReactions.remove(item.id);
    }
  }

  /// A message of the user's shown edited at once, before the worker has
  /// written it so.
  void edited(String id, String text) {
    if (!_closed && _transcript.edited(id, text)) _changed();
  }

  /// What was shared in the chat, newest first: its words that carry
  /// files or links, from the user and its agent — read afresh from the
  /// server, as [items] holds only the pages scrolled to. Its profile's
  /// Files and Links.
  Future<List<ChatItem>> shared() async {
    bool sharing(ChatItem i) =>
        (i.kind == 'user' || i.kind == 'text') &&
        (i.body['files'] is List || i.text.contains('http'));
    final client = _client;
    if (client == null) return items.reversed.where(sharing).toList();
    final rows = await _rowsForChat()
        .inFilter('kind', ['user', 'text'])
        .or('body->files.not.is.null,body->>text.ilike.*http*')
        .order('seq', ascending: false)
        .limit(300);
    return [for (final row in rows) ChatItem.fromJson(row)];
  }

  ChatPhoto? knownPhoto(String key) {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      return null;
    }
    return ChatPhotos.instance.known(client, user, key);
  }

  bool _canReadPhoto(SupabaseClient client, String user, String key) =>
      user == client.auth.currentUser?.id &&
      ChatFiles.objectId(chat, key) != null;

  Future<ChatPhoto> photo(String key, {bool refresh = false}) async {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      throw StateError('Photo unavailable');
    }
    return ChatPhotos.instance.read(
      client,
      user,
      key,
      // Only a cloud read needs to wait for the first upload.
      () => Agents.instance._madeFirst(chat),
      refresh: refresh,
    );
  }

  void _piece(Map<String, dynamic> message) {
    if (_closed) return;
    final p = _payloadOf(message);
    final id = p['id'], at = p['at'], text = p['text'];
    if (id is! String || at is! int || text is! String) return;
    _transcript.piece(id, at, text);
    pieces.value = _transcript.pieces;
  }

  @override
  void dispose() {
    _closed = true;
    _poll?.cancel();
    final cache = _cache;
    if (loaded && cache != null) {
      cache.remove(chat);
      cache[chat] = _transcript.recent(_recentCount);
      if (cache.length > 12) cache.remove(cache.keys.first);
    }
    final rows = _rows;
    if (rows != null) unawaited(_client?.removeChannel(rows));
    _release?.call();
    pieces.dispose();
    state.dispose();
    usage.dispose();
    super.dispose();
  }
}
