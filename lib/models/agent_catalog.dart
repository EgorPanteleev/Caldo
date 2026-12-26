import 'package:caldo_worker/caldo_chat.dart' show ChatUsage;
import 'package:meta/meta.dart';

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

  /// Only a manual start can release a saved task. Shell input would run
  /// its text as commands.
  bool get takesDraftTask => held && prompt != 'none' && id != 'shell';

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

  /// "owner/name"; null for all GitHub repositories in each chat's project.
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

/// What chats are about, written here once: a name, a colour the list
/// wears its chats in, the words its agents are told — the user's
/// [instructions], and the info its agents keep ([context]) — and the
/// repositories and named folders they work on ([sources]). Projects sit side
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

  /// The exact sources verified on the last project sync. No local paths
  /// are needed to decide whether to offer setup on this computer.
  final Map<String, List<String>>? projectSources;

  bool configured(AgentProject project) {
    final sources = projectSources?[project.id];
    return sources != null && sources.toSet().containsAll(project.sources);
  }

  final DateTime seenAt;
  final WorkerResources? _resources;

  const AgentWorker({
    required this.id,
    required this.name,
    required this.agents,
    required this.dirs,
    this.projectSources,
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
    // Scoped workers publish capabilities separately from the server's
    // heartbeat timestamp. Always verify the actual paths at launch.
    bool recent(String stamp) {
      final time = DateTime.tryParse(stamp);
      return time != null &&
          time.difference(seenAt).abs() < const Duration(seconds: 90);
    }

    return AgentWorker(
      id: json['id'] as String,
      name: json['name'] as String,
      home: json['home'] as String?,
      agents: [
        for (final a in json['agents'] as List? ?? const [])
          AgentKind.fromJson(a as Map),
      ],
      dirs: _strings(json['dirs']),
      projectSources: switch (json['resources']) {
        {
          'project_sources': final Map projects,
          'sampled_at': final String stamp,
        }
            when recent(stamp) =>
          {
            for (final entry in projects.entries)
              '${entry.key}': _strings(entry.value),
          },
        _ => null,
      },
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

List<String> _strings(Object? list) => [
  for (final s in list as List? ?? const []) '$s',
];
