import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/reach.dart' show Reach;
import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import '../providers/task_provider.dart';
import '../services/agents.dart';
import '../services/attachments.dart';
import '../theme/app_theme.dart';
import '../widgets/choice_sheet.dart';
import '../widgets/desk.dart';
import '../widgets/form_actions.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show KeyboardRoom;
import '../widgets/screen_header.dart';
import '../widgets/settings_panel.dart';
import 'agent_catalog_screens.dart';
import 'agent_chat_widgets.dart';
import 'agent_form_controls.dart';
import 'agent_labels.dart';
import 'agent_routes.dart';
import 'chat_model_picker.dart';
import 'chat_rows.dart';
import 'chat_terminal.dart';
import 'offline_task_editor.dart';
import 'project_folders.dart';

/// The choices for a new chat, and the last ones made, which the next
/// starts from. Given [tasks], it starts one chat for each of them instead,
/// all on the same computer with the same agent, model and effort, each
/// told its own task as its first message and kept as that task's chat.
/// Given [parent], it begins a subchat of that chat: on its computer, in
/// its folder and project, with its choices to start from. A supplied
/// [draft] is opened in the new chat's composer.
class NewChatScreen extends StatefulWidget {
  /// Tasks picked out on Schedule or the calendar to be sent on; empty for
  /// a chat of one's own.
  final List<Task> tasks;

  /// The chat a subchat is begun from, by id; null for a chat of its own.
  final String? parent;

  /// The project to begin in, by id, over the last form's.
  final String? project;

  final String draft;

  final AgentTaskDraft? offlineTask;

  /// Copies made elsewhere in the app, owned by the form until it hands
  /// them to the new chat ([sendToAgent]).
  final List<Attachment> files;

  /// Opens the new chat inline when possible. A true result closes this form.
  final bool Function(String, List<Attachment>)? showCreatedChat;

  const NewChatScreen({
    super.key,
    this.tasks = const [],
    this.parent,
    this.project,
    this.draft = '',
    this.offlineTask,
    this.files = const [],
    this.showCreatedChat,
  });

  @override
  State<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends State<NewChatScreen> {
  static const _lastKey = 'agents_last';

  final _agents = Agents.instance;
  final _taskPreface = TextEditingController();

  /// The project it is begun in, by id; null for none. Every chat works in
  /// a folder of its own on its worker, with its project's folders in it.
  String? _project;

  String? _worker;
  String? _agent;
  String? _model;
  String? _effort;
  String? _permission;
  Set<String>? _plugins;
  final Set<String> _skills = {};

  /// Keep an inherited or remembered ID while the accounts are being read.
  /// Null is the selected worker's own account.
  String? _account;
  bool _pickedDestination = false;

  /// Chosen roles ([AgentRole]), by id: kept across agents, since a role
  /// is the user's, not the agent's.
  final Set<String> _roles = {};

  Future<({bool rules, bool allowSets, bool roles})>? _options;
  Future<void>? _restoring;
  bool _starting = false;

  /// A heartbeat can confirm folders even after a worker error. Once setup
  /// starts, only a successful launch check can clear this on retry.
  bool _verificationPending = false;

  /// Copies to hand to the new chat's composer on Create.
  List<Attachment> _files = const [];

  /// The last form's choices, until there is a worker to apply them to:
  /// opened from a task, the workers may not have been read yet.
  Map? _last;

  /// Each agent's last model, effort and permission, by its id. Kept for
  /// the last agent only, a Codex chat after a Claude one began with no
  /// permission — on-request, asking about everything — under a user who
  /// had picked full access for Codex before.
  final Map<String, Map> _byAgent = {};

  AgentTaskDraft? _offlineTask;
  bool _configuring = false;

  bool get _forTasks => widget.tasks.isNotEmpty;

  /// The chat a subchat is begun from, while it is listed.
  Chat? get _parent => _agents.chat(widget.parent ?? '');

  /// Whether the parent's choices have been taken over, once its computer is read.
  bool _seeded = false;

  /// The tasks whose chats have started, by id: a second Start after one
  /// failed goes on with the rest rather than starting these again.
  final Set<int> _sent = {};

  /// Whether the tasks not due yet wait for their day or time, each its
  /// chat made now and started by its worker then; or all start now.
  bool _whenDue = false;

  /// Whether a chat of its own is made as a task is, left for the user to
  /// start from its screen (asked 2026-12-01: "I'm editing the task, not
  /// a message"): always, where its worker can hold one.
  bool get _byHand => !_forTasks && (_kind?.held ?? false);

  /// Whether "When due" means anything for these tasks, and the worker
  /// chosen can keep a chat waiting.
  bool get _canWait =>
      _forTasks &&
      (_kind?.tasks ?? false) &&
      widget.tasks.any((t) => !t.isDueBy(DateTime.now()));

  @override
  void initState() {
    super.initState();
    _files = widget.files;
    _offlineTask = widget.offlineTask;
    _agents.addListener(_changed);
    _agents.watch();
    _options = _agents.readChatOptions();
    if (widget.parent != null) {
      _seed();
      return;
    }
    _project = widget.project;
    _pickWorker(null);
    _restoring = _restore();
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    _agents.unwatch();
    _taskPreface.dispose();
    _files.forEach(Attachments.instance.discardChatCopy);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (widget.parent != null) return setState(_seed);
    setState(() {
      if (_worker == null || _agents.worker(_worker) == null) {
        _pickWorker(null);
      }
      _applyLast();
    });
  }

  /// A subchat's form, begun as its parent was: the same computer, agent,
  /// model, effort, permissions, plugins, skills, account and rules.
  void _seed() {
    final parent = _parent;
    if (parent == null) return;
    if (!_seeded && _agents.worker(parent.workerId) != null) {
      _seeded = true;
      _worker = parent.workerId;
      _roles.addAll(parent.roles);
      final kind = _kinds.where((a) => a.id == parent.agent).firstOrNull;
      final first = kind ?? _kinds.firstOrNull;
      if (first != null) _pickAgent(first);
      if (kind != null) {
        if (kind.models.contains(parent.model) || kind.models.isEmpty) {
          _model = parent.model;
        }
        if (kind.efforts.contains(parent.effort)) _effort = parent.effort;
        if (fitPermission(kind, parent.permission) case final p?) {
          _permission = p;
        }
        if (parent.plugins case final plugins? when kind.plugins.isNotEmpty) {
          _plugins = {...plugins.where(kind.plugins.contains)};
        }
        _skills.addAll(parent.skills.where(kind.skills.contains));
        _account = parent.account;
      }
    }
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _last = jsonDecode(prefs.getString(_lastKey) ?? '{}') as Map;
      if (_offlineTask?.choices case final saved?) {
        _last = {'agents': _last?['agents'], ...jsonDecode(saved) as Map};
      }
    } catch (_) {
      return;
    }
    if (mounted) setState(_applyLast);
  }

  void _applyLast() {
    final last = _last;
    if (last == null || _agents.workers.isEmpty) return;
    _last = null;
    if (!_pickedDestination) {
      if (_agents.worker(last['worker'] as String?) != null) {
        _pickWorker(last['worker'] as String);
      }
      final kind = _kinds.where((a) => a.id == last['agent']).firstOrNull;
      if (kind != null) _pickAgent(kind);
      if (_worker == last['worker'] && _agent == last['agent']) {
        _account = last['account'] as String?;
        if (last['plugins'] case final List plugins) {
          _plugins = plugins.cast<String>().toSet();
        }
        if (last['skills'] case final List skills) {
          _skills.addAll(skills.cast<String>());
        }
      }
    }
    // After the picks, which keep the form's first choices over these.
    for (final MapEntry(:key, :value)
        in (last['agents'] as Map? ?? const {}).entries) {
      if (value is Map) _byAgent['$key'] = value;
    }
    if (_kind case final kind? when kind.id == last['agent']) {
      _model = last['model'] as String?;
      _effort = last['effort'] as String?;
      _permission =
          fitPermission(kind, last['permission'] as String?) ?? _permission;
    }
    if (widget.project == null &&
        _agents.project(last['project'] as String?) != null) {
      _project = last['project'] as String;
    }
    _roles.addAll([for (final id in last['roles'] as List? ?? const []) '$id']);
  }

  Map<String, Object?> get _choices => {
    'worker': _worker,
    'agent': _agent,
    'model': _model,
    'effort': _effort,
    'permission': _permission,
    'project': _project,
    'account': _account,
    'roles': _roles.toList(),
  };

  String get _draftChoices => jsonEncode({
    ..._choices,
    'plugins': _plugins?.toList(),
    'skills': _skills.toList(),
  });

  Future<void> _remember() async {
    _keepChoices();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _lastKey,
        jsonEncode({..._choices, 'agents': _byAgent}),
      );
    } catch (_) {}
  }

  AgentWorker? get _w => _agents.worker(_worker);

  /// What the worker runs; for tasks, only what takes a first message —
  /// and not the shell, which would run a task's words as commands.
  List<AgentKind> get _kinds => [
    for (final a in _w?.agents ?? const <AgentKind>[])
      if (widget.parent != null
          ? a.subchats
          : _offlineTask != null
          ? a.takesDraftTask
          : !_forTasks || (a.prompt != 'none' && a.id != 'shell'))
        a,
  ];
  AgentKind? get _kind => _kinds.where((a) => a.id == _agent).firstOrNull;

  /// The worker [id], or the first one there, and its first agent.
  void _pickWorker(String? id) {
    final workers = _agents.workers;
    final online = workers.where((w) => w.online);
    final w = _agents.worker(id) ?? online.firstOrNull ?? workers.firstOrNull;
    if (_worker != w?.id) _account = null;
    _worker = w?.id;
    if (w == null) return;
    final keep = _kinds.where((a) => a.id == _agent).firstOrNull;
    final first = keep ?? _kinds.firstOrNull;
    if (first != null) _pickAgent(first);
  }

  /// Whether [account] is one to run the chosen agent under on the chosen
  /// worker: signed in, and of both.
  bool _ready(String? account) {
    final a = _agents.account(account);
    return a != null && a.ready && a.workerId == _worker && a.agent == _agent;
  }

  /// [kind] chosen: another agent takes the choices it was last begun
  /// with; the one already chosen (tapped again, or on another computer)
  /// keeps those made on the form.
  void _pickAgent(AgentKind kind) {
    final same = _agent == kind.id;
    if (!same) {
      _keepChoices();
      final had = _byAgent[kind.id] ?? const {};
      if (had.containsKey('model')) {
        _model = had['model'] as String?;
      } else if (!kind.models.contains(_model)) {
        _model = null;
      }
      if (had.containsKey('effort')) _effort = had['effort'] as String?;
      _permission = had['permission'] as String?;
    }
    _agent = kind.id;
    if (!same) _account = null;
    if (!kind.efforts.contains(_effort)) _effort = null;
    _permission = fitPermission(kind, _permission) ?? _usualPermission(kind);
    final plugins = _plugins;
    _plugins = kind.plugins.isEmpty
        ? null
        : same && plugins != null
        ? {...plugins.where(kind.plugins.contains)}
        : {...kind.pluginsOn};
    _skills.retainAll(kind.skills);
  }

  /// What the form shows chosen before anything is: Caldo's usual
  /// ([Reach.usual]); of a worker offering its agents' own modes, Claude's
  /// auto and Codex's on-request, which it has with none, so it is seen.
  static String? _usualPermission(AgentKind kind) => [
    Reach.usual.name,
    'auto',
    'on-request',
  ].where(kind.permissions.contains).firstOrNull;

  /// The chosen agent's choices, for when it is chosen again.
  void _keepChoices() {
    final agent = _agent;
    if (agent == null) return;
    _byAgent[agent] = {
      'model': _model,
      'effort': _effort,
      'permission': _permission,
    };
  }

  bool get _needsRoles => (_kind?.rules ?? false) && _roles.isNotEmpty;

  bool get _needsRules =>
      _needsRoles ||
      (_kind?.rules ?? false) && (_parent?.rules.isNotEmpty ?? false);

  bool get _needsSets =>
      _kind?.id == 'claude' && (_parent?.allowSets.isNotEmpty ?? false);

  // A shell would run the accompanying draft as a command.
  bool _needsFileDestination(AgentKind? kind) =>
      _files.isNotEmpty &&
      (kind == null ||
          !kind.files ||
          kind.prompt == 'none' ||
          kind.id == 'shell');

  /// A clone can take minutes. Refresh the project and any account and
  /// role policy used for the opening before launching a chat or task batch.
  Future<bool> _refreshLaunch(String? projectId) async {
    final (project, account, policy) = await (
      projectId == null
          ? Future.value(true)
          : _agents.refreshProject(projectId),
      _account == null ? Future.value(true) : _agents.readAccounts(),
      _needsRoles ? (_options = _agents.readChatOptions()) : Future.value(null),
    ).wait;
    if (policy != null && (!policy.rules || !policy.roles)) {
      _options = null;
      return false;
    }
    return project && account;
  }

  Future<void> _start() async {
    if (_kind == null || _worker == null || _starting) return;
    setState(() => _starting = true);
    await _restoring;
    if (!mounted) return;
    if (_offlineTask case final draft?) {
      // Remember this attempt independently of the last successful chat.
      // An interrupted insert may already have reserved the draft's ID.
      try {
        _offlineTask = await _agents.taskDrafts.save(
          draft,
          draft.message,
          choices: _draftChoices,
        );
      } catch (_) {
        if (mounted) _retryStart(S.of(context).offlineTaskError);
        return;
      }
      if (!mounted) return;
    }
    final font = await TerminalFont.read();
    if (!mounted) return;
    if (_account != null && !_ready(_account)) {
      final read = await _agents.readAccounts();
      if (!mounted) return;
      if (!read && _account != null && !_ready(_account)) {
        return _retryStart();
      }
      // A completed read can confirm that a saved choice is unavailable.
      if (!_ready(_account)) _account = null;
    }
    // A cached worker makes Create available before the catalogs come back.
    // Wait when using them to resolve policy, including any role's opening.
    if (_needsRules || _needsSets || _needsRoles) {
      final options = await (_options ??= _agents.readChatOptions());
      if (!mounted) return;
      if (_needsRules && !options.rules ||
          _needsSets && !options.allowSets ||
          _needsRoles && !options.roles) {
        _options = null;
        return _retryStart();
      }
    }
    if (_account != null && !_ready(_account)) return _retryStart();
    final destination = _w;
    final initial = _kind;
    final parent = _parent;
    if (initial == null ||
        destination == null ||
        _needsFileDestination(initial) ||
        widget.parent != null && parent == null) {
      return setState(() => _starting = false);
    }
    final worker = destination.id;
    final selected = _agents.project(parent?.projectId ?? _project);
    final needsSetup =
        parent == null &&
        selected != null &&
        needsProjectSetup(destination, selected);
    if (needsSetup || _verificationPending) {
      final account = _account;
      final roles = {..._roles};
      final picked = _pickedRoles.toSet();
      final choices = (_model, _effort, _permission, _needsRoles);
      bool unchanged() =>
          _worker == worker &&
          _kind?.id == initial.id &&
          _project == selected?.id &&
          listEquals(_agents.project(_project)?.sources, selected?.sources) &&
          _account == account &&
          (account == null || _ready(account)) &&
          setEquals(_roles, roles) &&
          choices == (_model, _effort, _permission, _needsRoles) &&
          setEquals(picked, _pickedRoles.toSet());

      if (needsSetup) {
        _verificationPending = true;
        final ready = await setupProjectFolders(
          context,
          destination,
          selected,
          creating: true,
        );
        if (!mounted) return;
        if (!ready) return setState(() => _starting = false);
      }
      if (!unchanged()) return _retryStart(S.of(context).launchChanged);

      final verified = await _refreshLaunch(selected?.id);
      if (!mounted) return;
      if (!verified) return _retryStart();
      if (!unchanged()) return _retryStart(S.of(context).launchChanged);
      _verificationPending = false;
    }
    final kind = _kind;
    if (kind == null || _needsFileDestination(kind)) {
      return setState(() => _starting = false);
    }
    final project = _agents.project(parent?.projectId ?? _project);
    final (cols, rows) = TerminalFont.fit(MediaQuery.sizeOf(context), font);
    final account = _account;
    if (_forTasks) {
      return _startEach(kind, worker, cols, rows, account, project);
    }
    if (_offlineTask != null && _offlineTask!.choices != _draftChoices) {
      return _retryStart(S.of(context).launchChanged);
    }
    final plugins = _plugins;
    try {
      final chat = await _agents.start(
        worker: worker,
        agent: kind.id,
        model: _model,
        effort: _effort,
        // A subchat is listed with its parent's project, and works in its
        // parent's folder, which its worker finds.
        project: project,
        ownFolder: parent == null,
        parent: parent?.id,
        permission: _permission,
        // Sent only if changed from what Claude has on, so a plugin turned
        // on there later is not turned off here by a choice never made.
        plugins: plugins == null || setEquals(plugins, {...kind.pluginsOn})
            ? null
            : plugins.toList(),
        skills: _skills.toList(),
        rules: _picked,
        allowSets: _pickedSets,
        roles: _pickedRoles,
        prompt: kind.prompt == 'none' ? '' : firstMessage('', _told),
        account: account,
        cols: cols,
        rows: rows,
        inChat: kind.talks,
        waiting: _byHand,
        offlineTask: _offlineTask,
      );
      // A subchat's choices are its parent's, not the next chat's.
      if (parent == null) unawaited(_remember());
      if (!mounted) return;
      if (kind.prompt != 'none' && widget.draft.isNotEmpty) {
        _agents.draftOf(chat.id).value = widget.draft;
      }
      final files = _files;
      _files = const [];
      final navigator = Navigator.of(context);
      if (widget.showCreatedChat?.call(chat.id, files) == true) {
        navigator.pop();
      } else {
        await navigator.pushReplacement(AgentChatRoute(chat.id, files: files));
      }
    } on DraftChatConflict {
      if (mounted) await _resolveConflict(_offlineTask!);
    } catch (e) {
      if (!mounted) return;
      if (_offlineTask != null) return _retryStart();
      setState(() => _starting = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _resolveConflict(AgentTaskDraft draft) async {
    final s = S.of(context);
    final separate = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.draftChatConflict),
        content: Text(s.draftChatConflictHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.createSeparateChat),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (separate != true) return setState(() => _starting = false);
    if (_draftChoices != draft.choices) return _retryStart(s.launchChanged);
    try {
      _offlineTask = await _agents.taskDrafts.separate(draft);
    } catch (_) {
      if (mounted) _retryStart(s.offlineTaskError);
      return;
    }
    if (!mounted) return;
    _starting = false;
    await _start();
  }

  void _retryStart([String? reason]) {
    setState(() => _starting = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(reason ?? S.of(context).chatSendFailed)),
    );
  }

  /// A chat for each task, one after another, each with the form's
  /// choices: told what is written here (or the rules' openings), then its
  /// task. One task opens its chat; more go back to where they were sent
  /// from, the chats under Agents.
  Future<void> _startEach(
    AgentKind kind,
    String worker,
    int cols,
    int rows,
    String? account,
    AgentProject? project,
  ) async {
    final s = S.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final plugins = _plugins;
    final picked = _picked;
    final sets = _pickedSets;
    final roles = _pickedRoles;
    final said = firstMessage(_taskPreface.text, _withRoleRules(picked, roles));
    final provider = context.read<TaskProvider>();
    final mark = agentMark(kind, _model);
    final whenDue = _whenDue && _canWait;
    final now = DateTime.now();
    // Each task as it is now, not as it was picked out; and those left to
    // wait for their day.
    final later = <Task>{};
    Chat? last;
    try {
      for (final task in widget.tasks) {
        if (_sent.contains(task.id)) continue;
        final fresh = await provider.fresh(task.id!);
        if (!mounted) return;
        if (fresh == null) continue;
        final current = _agents.project(_project);
        if (current?.id != project?.id ||
            !listEquals(current?.sources, project?.sources) ||
            _worker != worker ||
            _kind?.id != kind.id ||
            _account != account ||
            account != null && !_ready(account) ||
            !listEquals(roles, _pickedRoles)) {
          return _retryStart(s.launchChanged);
        }
        final waits = whenDue && !fresh.isDueBy(now);
        last = await _agents.start(
          worker: worker,
          agent: kind.id,
          title: task.title.trim(),
          model: _model,
          effort: _effort,
          project: current,
          ownFolder: true,
          permission: _permission,
          plugins: plugins == null || setEquals(plugins, {...kind.pluginsOn})
              ? null
              : plugins.toList(),
          skills: _skills.toList(),
          rules: picked,
          allowSets: sets,
          roles: roles,
          prompt: taskMessage(fresh, said, parents: provider.parentsOf(fresh)),
          selectedTask: task,
          taskAgentLabel: mark,
          waitForTaskDate: whenDue,
          account: account,
          cols: cols,
          rows: rows,
          inChat: kind.talks,
          waiting: waits,
          // Kept apart so the opening can be edited until the worker starts.
          preface: said,
        );
        _sent.add(task.id!);
        if (last.state == ChatState.waiting) later.add(task);
      }
    } catch (e) {
      // Those started stay started; Start again goes on with the rest.
      if (!mounted) return;
      setState(() => _starting = false);
      messenger.showSnackBar(
        SnackBar(content: Text('${s.chatsStarted(_sent.length)} · $e')),
      );
      return;
    }
    unawaited(_remember());
    if (!mounted) return;
    // One left waiting has nothing to show yet: back to its card, which
    // says it waits.
    if (widget.tasks.length == 1 && last != null && later.isEmpty) {
      final id = last.id;
      await navigator.pushReplacement(AgentChatRoute(id), result: true);
      return;
    }
    navigator.pop(true);
    messenger.showSnackBar(
      SnackBar(content: Text(s.chatsStarted(_sent.length))),
    );
  }

  /// Inherited manual permission sets still kept by the server.
  List<String> get _pickedSets {
    if (_kind?.id != 'claude') return const [];
    final inherited = _parent?.allowSets ?? const [];
    return [
      for (final set in _agents.allowSets)
        if (inherited.contains(set.id)) set.id,
    ];
  }

  /// Inherited manual rules are matched against the catalog after it loads.
  List<AgentRule> get _picked {
    if (!(_kind?.rules ?? false)) return const [];
    final names = {
      for (final rule in _parent?.rules ?? const []) rule.name.trim(),
    };
    return [
      for (final rule in _agents.rules)
        if (names.contains(rule.name.trim())) rule,
    ];
  }

  /// The chosen roles still kept, if the agent takes rules at all.
  List<String> get _pickedRoles => _kind?.rules ?? false
      ? [
          for (final r in _agents.roles)
            if (_roles.contains(r.id)) r.id,
        ]
      : const [];

  /// Every rule it will be told, its roles' too: what it begins with
  /// when nothing is written ([firstMessage]).
  List<AgentRule> get _told => _withRoleRules(_picked, _pickedRoles);

  List<AgentRule> _withRoleRules(List<AgentRule> picked, List<String> roles) =>
      [
        ...picked,
        for (final rule in _agents.rulesOfRoles(roles))
          if (!picked.contains(rule)) rule,
      ];

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final draft = _offlineTask;
    if (draft != null && !_configuring) {
      return OfflineTaskEditor(
        draft: draft,
        configure: (saved) {
          setState(() {
            _offlineTask = saved;
            _configuring = true;
            _pickWorker(_worker);
          });
          if (_agents.workers.isEmpty) unawaited(_agents.load());
        },
      );
    }
    final w = _w;
    final kind = _kind;
    final project = _agents.project(_project);
    final needsFileDestination = _needsFileDestination(kind);
    final dialog = ChatFormScaffold.inDialog(context);
    return ChatFormScaffold(
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: _forTasks
                    ? s.sendToAgents
                    : widget.parent != null
                    ? s.newSubchat
                    : s.newChat,
                showBack: !dialog,
                actions: [if (dialog) const CloseButton()],
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.fromLTRB(16 + gutter, 0, 16 + gutter, 24),
                  children: [
                    if (draft != null)
                      ChatRowGroup(
                        footnote: s.chatWhatToDoHint,
                        children: [
                          SettingsRow.compact(
                            icon: Icons.edit_outlined,
                            title: s.offlineTask,
                            value: draft.message,
                            onTap: _starting
                                ? null
                                : () => setState(() => _configuring = false),
                          ),
                        ],
                      )
                    else if (!_forTasks &&
                        widget.parent == null &&
                        widget.draft.isEmpty &&
                        _files.isEmpty &&
                        _agents.canDraftTask)
                      ChatRowGroup(
                        children: [
                          SettingsRow.compact(
                            icon: Icons.cloud_off_outlined,
                            title: s.offlineTask,
                            value: s.offlineTaskHint,
                            onTap: _starting
                                ? null
                                : () => setState(() {
                                    _offlineTask = _agents.taskDrafts.create();
                                  }),
                          ),
                        ],
                      ),
                    if (_forTasks) ...[
                      AgentFormSection(s.tasks),
                      _TaskLines(tasks: widget.tasks),
                    ],
                    if (_parent case final parent?) ...[
                      AgentFormSection(s.subchatOf),
                      Row(
                        children: [
                          ChatStateMark(chat: parent, size: 8),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              parent.name.isEmpty
                                  ? unnamedChatLabel(parent)
                                  : parent.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        s.subchatHint,
                        style: TextStyle(color: p.muted, fontSize: 13),
                      ),
                    ],
                    if (_forTasks && kind?.prompt != 'none')
                      // What the chosen rules begin with, if nothing is
                      // written here.
                      ChatPanelField(
                        controller: _taskPreface,
                        label: s.chatForEach,
                        hint: firstMessage('', _told).isNotEmpty
                            ? firstMessage('', _told)
                            : s.chatForEachHint,
                        lines: 6,
                      ),
                    if (_canWait)
                      ChatRowGroup(
                        children: [
                          ChatToggleRow(
                            icon: Icons.schedule_rounded,
                            title: s.chatStartsWhenDue,
                            hint: s.chatStartsWhenDueHint,
                            value: _whenDue,
                            onChanged: (on) => setState(() => _whenDue = on),
                          ),
                        ],
                      ),
                    if (_agents.loaded && _agents.workers.isEmpty) ...[
                      AgentFormSection(s.agentsNoWorker),
                      Text(
                        s.agentsNoWorkerHint,
                        style: TextStyle(color: p.muted, fontSize: 14),
                      ),
                    ],
                    ChatRowGroup(
                      label: s.chatRunsWith,
                      children: _runsWith(s, w, kind),
                    ),
                    // A subchat's project and folder are its parent's.
                    if (widget.parent == null && kind != null)
                      ChatRowGroup(
                        footnote: s.chatOwnFolderHint,
                        children: [
                          SettingsRow.compact(
                            icon: Icons.workspaces_outlined,
                            title: s.chatProject,
                            value: project?.name.trim() ?? s.chatNoProject,
                            onTap: _chooseProject,
                          ),
                        ],
                      ),
                    if (kind != null)
                      ChatRowGroup(
                        label: s.chatToolsGroup,
                        children: [
                          if (kind.rules)
                            SettingsRow.compact(
                              icon: Icons.badge_outlined,
                              title: s.agentRoles,
                              value: chatRolesLine(s, _roles),
                              onTap: () => chooseChatRoles(
                                context,
                                chosen: _roles,
                                onToggle: (id) => setState(() {
                                  if (!_roles.remove(id)) _roles.add(id);
                                }),
                              ),
                            ),
                          if (kind.plugins.isNotEmpty)
                            SettingsRow.compact(
                              icon: Icons.extension_outlined,
                              title: s.chatPlugins,
                              value: chatPluginsLine(s, kind, _plugins),
                              onTap: () => chooseChatPlugins(
                                context,
                                kind: kind,
                                plugins: _plugins,
                                onChange: (got) =>
                                    setState(() => _plugins = got),
                              ),
                            ),
                          if (kind.skills.isNotEmpty)
                            SettingsRow.compact(
                              icon: Icons.school_outlined,
                              title: s.chatSkills,
                              value: chatOptionNames(s, _skills),
                              onTap: () => chooseChatSkills(
                                context,
                                kind: kind,
                                chosen: _skills,
                                onToggle: (skill) => setState(() {
                                  if (!_skills.remove(skill)) {
                                    _skills.add(skill);
                                  }
                                }),
                              ),
                            ),
                        ],
                      ),
                    // Start one chat per task. Standalone chats use Create below.
                    if (_forTasks && kind != null) ...[
                      const SizedBox(height: 24),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: _starting ? null : _start,
                          child: Text(
                            s.chatStartEach(widget.tasks.length - _sent.length),
                          ),
                        ),
                      ),
                    ],
                    const KeyboardRoom(),
                  ],
                ),
              ),
            ),
            if (!_forTasks) ...[
              if (needsFileDestination)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    s.chatFileDestination,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
                ),
              FormActions(
                saveLabel: s.chatCreate,
                onCancel: _starting ? null : () => Navigator.of(context).pop(),
                onSave: _starting || kind == null || needsFileDestination
                    ? null
                    : _start,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The computer, the agent and what it runs with: a row each.
  List<Widget> _runsWith(S s, AgentWorker? w, AgentKind? kind) => [
    // A subchat runs on its parent's computer.
    if (widget.parent == null && _agents.workers.isNotEmpty)
      SettingsRow.compact(
        icon: Icons.computer_outlined,
        title: s.chatWorker,
        value: w == null
            ? s.none
            : w.online
            ? w.name
            : '${w.name} · ${s.chatOffline}',
        onTap: () async {
          final got = await choose<String>(
            context,
            title: s.chatWorker,
            selected: _worker,
            options: [
              for (final worker in _agents.workers)
                Option(
                  worker.id,
                  worker.online
                      ? worker.name
                      : '${worker.name} · ${s.chatOffline}',
                  icon: Icons.computer_outlined,
                ),
            ],
          );
          if (got != null) {
            setState(() {
              _pickedDestination = true;
              _pickWorker(got);
            });
          }
        },
      ),
    if (w != null)
      SettingsRow.compact(
        icon: Icons.smart_toy_outlined,
        title: s.chatAgent,
        value: kind?.label ?? s.none,
        onTap: () async {
          final got = await choose<String>(
            context,
            title: s.chatAgent,
            selected: _agent,
            options: [for (final a in _kinds) Option(a.id, a.label)],
          );
          final picked = _kinds.where((a) => a.id == got).firstOrNull;
          if (picked != null) {
            setState(() {
              _pickedDestination = true;
              _pickAgent(picked);
            });
          }
        },
      ),
    if (kind != null) ...[
      SettingsRow.compact(
        icon: Icons.auto_awesome_outlined,
        title: s.chatModel,
        value: chatModelName(s, kind, _model),
        onTap: () => chooseChatModel(
          context,
          kind,
          _model,
          (m) => setState(() => _model = m),
        ),
      ),
      if (kind.efforts.isNotEmpty)
        SettingsRow.compact(
          icon: Icons.speed_rounded,
          title: s.chatEffort,
          value: _effort ?? s.chatDefault,
          onTap: () => chooseChatEffort(
            context,
            kind,
            _effort,
            (e) => setState(() => _effort = e),
          ),
        ),
      if (kind.permissions.isNotEmpty)
        SettingsRow.compact(
          icon: Icons.shield_outlined,
          title: s.chatPermission,
          value: permissionName(s, _permission),
          onTap: () => chooseChatPermission(
            context,
            kind,
            _permission,
            (m) => setState(() => _permission = m),
          ),
        ),
      if (w != null && kind.accounts)
        SettingsRow.compact(
          icon: Icons.account_circle_outlined,
          title: s.chatAccount,
          value: chatAccountName(
            s,
            w,
            kind,
            _ready(_account) ? _account : null,
          ),
          onTap: () => chooseChatAccount(
            context,
            worker: w,
            kind: kind,
            chosen: _ready(_account) ? _account : null,
            onPick: (id) => setState(() {
              _pickedDestination = true;
              _account = id;
            }),
          ),
        ),
    ],
  ];

  /// The project chosen in a sheet, or none, or the projects edited.
  Future<void> _chooseProject() async {
    final s = S.of(context);
    const none = '';
    const edit = '+';
    final projects = _agents.projects;
    final got = await choose<String>(
      context,
      title: s.chatProject,
      selected: _agents.project(_project)?.id ?? none,
      options: [
        Option(none, s.chatNoProject),
        for (final project in projects) Option(project.id, project.name.trim()),
        Option(
          edit,
          projects.isEmpty ? s.newProject : s.editProjects,
          icon: projects.isEmpty ? Icons.add : Icons.edit_outlined,
        ),
      ],
    );
    if (got == null || !mounted) return;
    if (got == edit) {
      return projects.isEmpty ? openProject(context) : openProjects(context);
    }
    setState(() => _project = got.isEmpty ? null : got);
  }
}

/// The tasks a form is sending on, a line each in their own colour, as
/// the day sheet's dense cards name them.
class _TaskLines extends StatelessWidget {
  final List<Task> tasks;

  const _TaskLines({required this.tasks});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final provider = context.read<TaskProvider>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final task in tasks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: colorOfTask(
                      task,
                      provider.listById(task.listId),
                      fallback: AppTheme.accentOf(context).color,
                    ),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    task.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 14.5),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
