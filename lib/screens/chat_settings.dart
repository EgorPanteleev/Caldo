part of 'agents_screen.dart';

/// A chat's settings, seen and changed after it began (asked as "wanna see
/// and edit the chat settings, model and etc", 2026-11-22): where it runs —
/// the computer, the agent, the folder, which stay — and what it runs
/// with, which can change: its title, model, effort, permissions, plugins,
/// skills and rules. Each is saved as it is picked (asked 2026-12-01:
/// easier to use, no Save): the row is changed and the worker starts the
/// chat's program again with them on the same session, once the turn
/// under way is done. The title is saved as it is left.
class ChatSettingsScreen extends StatefulWidget {
  final String chat;

  const ChatSettingsScreen({super.key, required this.chat});

  @override
  State<ChatSettingsScreen> createState() => _ChatSettingsScreenState();
}

class _ChatSettingsScreenState extends State<ChatSettingsScreen> {
  final _agents = Agents.instance;
  final _title = TextEditingController();

  /// The chat as last saved: what is saved is told against it.
  late Chat? _was = _agents.chat(widget.chat);

  /// The agent it runs with: another moves the chat to it, begun afresh
  /// and told what was said (asked 2026-11-29: "I want to switch Claude
  /// to Codex").
  String? _agent;
  String? _model;
  String? _effort;
  String? _permission;
  Set<String>? _plugins;
  final Set<String> _skills = {};

  /// The account it runs under; null for its worker's own.
  String? _account;

  /// Its rules as it keeps them, and which of those it still has: one
  /// dropped is gone; one of the kept rules chosen here is told in its
  /// words as they are now.
  final List<ChatRule> _kept = [];
  final Set<ChatRule> _keep = {};
  final Set<String> _added = {};

  /// Its permission sets ([AllowSet]), by id, given by hand before roles:
  /// shown only to be dropped.
  final Set<String> _sets = {};

  /// Its roles ([AgentRole]), by id.
  final Set<String> _roles = {};

  /// Saves one after another, each told against the one before.
  Future<void> _saving = Future.value();

  /// It carries on by itself after every limit ([Chat.carryOn]).
  bool _carryOn = false;

  /// What it is subscribed to, read when shown and after one is opened.
  List<Subscription> _subs = const [];

  Future<void> _readSubs() async {
    try {
      final subs = await _agents.subscriptionsOf(widget.chat);
      if (mounted) setState(() => _subs = subs);
    } catch (_) {
      // A server without the table yet: none.
    }
  }

  Future<void> _openSub(Subscription? sub) async {
    // One of a role's is changed with the role's, for every chat.
    if (_agents.keptSubscription(sub?.fromRole ?? '') case final kept?) {
      await openKeptSubscription(context, kept);
      return _readSubs();
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SubscriptionScreen(chat: widget.chat, sub: sub),
      ),
    );
    await _readSubs();
  }

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    _agents.watch();
    unawaited(_readSubs());
    final chat = _was;
    if (chat == null) return;
    _title.text = chat.title;
    _agent = chat.agent;
    _carryOn = chat.carryOn;
    _setAs(chat);
    _kept.addAll(chat.rules);
    _keep.addAll(chat.rules);
    _sets.addAll(chat.allowSets);
    _roles.addAll(chat.roles);
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    _agents.unwatch();
    _title.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// What it runs with as [chat] has it.
  void _setAs(Chat chat) {
    _model = chat.model;
    _effort = chat.effort;
    _permission = chat.permission;
    _plugins = chat.plugins?.toSet();
    _skills
      ..clear()
      ..addAll(chat.skills);
    _account = chat.account;
  }

  /// Moved to agent [id]: what the chat ran with is the old agent's, so
  /// the new one's defaults, and the chat's own again if moved back.
  void _pickAgent(String id) {
    final was = _was;
    if (was == null || id == _agent) return;
    _agent = id;
    if (id == was.agent) return _setAs(was);
    _model = null;
    _effort = null;
    _permission = null;
    _plugins = null;
    _skills.clear();
    _account = null;
  }

  AgentWorker? get _w => _agents.worker(_was?.workerId);

  AgentKind? _kindOf(String? id) =>
      _w?.agents.where((a) => a.id == id).firstOrNull;

  AgentKind? get _kind => _kindOf(_agent ?? _was?.agent);

  /// The agents the chat can be moved to, its own first, if its worker
  /// moves chats; one spoken to in messages only to one that talks.
  List<AgentKind> get _movesTo {
    final was = _was;
    final own = _kindOf(was?.agent);
    if (was == null || own == null || !own.switches) return const [];
    final to = [
      own,
      for (final k in _w?.agents ?? const <AgentKind>[])
        if (k.id != own.id && k.switches && (!was.inChat || k.talks)) k,
    ];
    return to.length < 2 ? const [] : to;
  }

  /// The kept rule that is [rule], by its name — or, unnamed, its words.
  ChatRule? _keptAs(AgentRule rule) => _kept
      .where(
        (r) =>
            r.name == rule.name &&
            (rule.name.trim().isNotEmpty || r.body == rule.body),
      )
      .firstOrNull;

  bool _chosen(AgentRule rule) {
    final kept = _keptAs(rule);
    return kept != null ? _keep.contains(kept) : _added.contains(rule.id);
  }

  void _toggle(AgentRule rule) {
    final kept = _keptAs(rule);
    if (kept != null) {
      _keep.contains(kept) ? _keep.remove(kept) : _keep.add(kept);
    } else {
      _added.contains(rule.id) ? _added.remove(rule.id) : _added.add(rule.id);
    }
  }

  /// The chat's kept rules no longer among those written here: renamed or
  /// deleted since, still shown so they can be dropped.
  List<ChatRule> get _orphans => [
    for (final r in _kept)
      if (!_agents.rules.any((rule) => _keptAs(rule) == r)) r,
  ];

  /// The rules it is to have: those kept, in their words, then the ones
  /// added, in theirs.
  List<ChatRule> get _rules => [
    for (final r in _kept)
      if (_keep.contains(r)) r,
    for (final rule in _agents.rules)
      if (_added.contains(rule.id) && _keptAs(rule) == null)
        (name: rule.name, body: rule.body),
  ];

  /// What differs from the chat as it was, as the row's fields.
  Map<String, Object?> get _fields {
    final was = _was;
    final kind = _kind;
    if (was == null) return const {};
    final rules = _rules;
    final plugins = _plugins;
    // Claude's own choice stays its own while it is what is chosen here.
    final pluginsOn = kind == null ? null : {...kind.pluginsOn};
    final pluginsNow =
        plugins == null || (pluginsOn != null && setEquals(plugins, pluginsOn))
        ? null
        : (plugins.toList()..sort());
    final pluginsWas = was.plugins == null
        ? null
        : pluginsOn != null && setEquals(was.plugins!.toSet(), pluginsOn)
        ? null
        : ([...was.plugins!]..sort());
    return {
      if (_title.text.trim() != was.title.trim()) 'title': _title.text.trim(),
      if (_agent != null && _agent != was.agent) 'agent': _agent,
      if (_model != was.model) 'model': _model,
      if (_effort != was.effort) 'effort': _effort,
      if (_permission != was.permission) 'permission': _permission,
      if (!listEquals(pluginsNow, pluginsWas)) 'plugins': pluginsNow,
      if (!setEquals(_skills, was.skills.toSet())) 'skills': _skills.toList(),
      if (_account != was.account) 'account': _account,
      if (_carryOn != was.carryOn) 'carry_on': _carryOn,
      if (!setEquals(_sets, was.allowSets.toSet())) 'allow_sets': [..._sets],
      if (!setEquals(_roles, was.roles.toSet())) 'roles': [..._roles],
      if (!listEquals(rules, was.rules))
        'rules': [
          for (final r in rules) {'name': r.name, 'body': r.body},
        ],
    };
  }

  /// What was picked, saved now; a failure is said, and what was picked
  /// stays on show to go with the next.
  Future<void> _apply() {
    final fields = _fields;
    if (fields.isEmpty) return _saving;
    final say = ScaffoldMessenger.maybeOf(context);
    return _saving = _saving.then((_) async {
      try {
        await _agents.change(widget.chat, fields);
        _was = _agents.chat(widget.chat) ?? _was;
        if (fields['carry_on'] == true) await _carryOnNow();
      } catch (e) {
        say?.showSnackBar(SnackBar(content: Text('$e')));
      }
      if (mounted) setState(() {});
    });
  }

  /// [pick] chosen in a sheet, then saved.
  Future<void> _then(Future<void> pick) async {
    await pick;
    if (mounted) await _apply();
  }

  /// Another agent takes over afresh, told what was said: asked first,
  /// as it can't be taken back within the session.
  Future<void> _switchTo(String id) async {
    final s = S.of(context);
    final from = _kindOf(_was?.agent)?.label ?? _was?.agent ?? '';
    final to = _kindOf(id)?.label ?? id;
    if (id != _was?.agent) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(s.chatSwitchHint(from, to)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.chatSwitch),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _pickAgent(id));
    await _apply();
  }

  /// Set to carry on while already stopped at the limit: its worker,
  /// which leaves that as the limit is reached, has done so already, so
  /// it is left here — when the account's limits last said they lift.
  Future<void> _carryOnNow() async {
    final chat = _agents.chat(widget.chat);
    if (chat == null || chat.state != ChatState.limited) return;
    try {
      final left = await _agents.laterOf(chat.id);
      if (left.any((line) => line.carriesOn)) return;
      final now = DateTime.now();
      DateTime? lifts;
      for (final l in chat.usage?.limits ?? const <UsageLimit>[]) {
        final at = l.resets;
        if (l.used >= 0.995 && at != null && at.isAfter(now)) {
          if (lifts == null || at.isAfter(lifts)) lifts = at;
        }
      }
      await _agents.later(
        chat.id,
        CarryOn.words,
        CarryOn.at(lifts, now),
        carryOn: true,
      );
    } catch (_) {
      // Saved still: the limit card's switch leaves it by hand.
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = _agents.chat(widget.chat) ?? _was;
    final w = _w;
    final kind = _kind;
    // A worker from before this can't take them up: shown, not changed.
    final changes = kind?.settings ?? false;
    return PopScope(
      // The title is saved as the page is left, as any field is.
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(_apply());
      },
      child: AppScaffold(
        backgroundColor: p.bg,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          maintainBottomViewPadding: true,
          child: Column(
            children: [
              DeskColumn(
                child: ScreenHeader(title: s.chatSettings, showBack: true),
              ),
              Expanded(
                child: DeskGutter(
                  builder: (context, gutter) => ListView(
                    padding: EdgeInsets.fromLTRB(
                      16 + gutter,
                      0,
                      16 + gutter,
                      0,
                    ),
                    children: [
                      // Without one, it is called by its first message's
                      // first line.
                      Focus(
                        onFocusChange: (on) {
                          if (!on) unawaited(_apply());
                        },
                        child: _PanelField(
                          controller: _title,
                          label: s.chatTitle,
                          hint: chat?.prompt.trim().split('\n').first,
                          onSubmitted: (_) => _apply(),
                        ),
                      ),
                      // Where it runs can't change: a line, not rows.
                      if (chat != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                          child: Text(
                            [
                              w == null
                                  ? '—'
                                  : w.online
                                  ? w.name
                                  : '${w.name} (${s.chatOffline})',
                              ?_chatProjectName(chat),
                              w == null
                                  ? chat.dir ?? '~'
                                  : _NewChatScreenState._short(
                                      w,
                                      chat.dir ?? '~',
                                    ),
                            ].join(' · '),
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                        ),
                      if (kind != null && !changes)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(
                            s.chatSettingsOld(w?.name ?? ''),
                            style: TextStyle(color: p.muted, fontSize: 13.5),
                          ),
                        ),
                      if (chat != null)
                        _RowGroup(
                          label: s.chatRunsWith,
                          footnote: changes
                              ? s.chatSettingsHint(kind?.label ?? '')
                              : null,
                          children: _runsWith(s, chat, changes),
                        ),
                      if (chat != null)
                        _RowGroup(
                          label: s.chatMore,
                          children: _more(s, chat, changes),
                        ),
                      const SizedBox(height: 24),
                      const KeyboardRoom(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// What is changed most, first (asked 2026-12-01): the model, effort,
  /// permissions, account, carrying on after limits, then the agent — a
  /// row each, a tap choosing in a sheet, saved as it is picked; none of
  /// them while [changes] is false.
  List<Widget> _runsWith(S s, Chat chat, bool changes) {
    final kind = _kind;
    final w = _w;
    final moves = _movesTo;
    return [
      if (kind != null) ...[
        _ChoiceRow(
          icon: Icons.auto_awesome_outlined,
          title: s.chatModel,
          value: _modelName(s, kind, _model),
          onTap: changes
              ? () => _then(
                  _chooseModel(
                    context,
                    kind,
                    _model,
                    (m) => setState(() => _model = m),
                  ),
                )
              : null,
        ),
        if (kind.efforts.isNotEmpty)
          _ChoiceRow(
            icon: Icons.speed_rounded,
            title: s.chatEffort,
            value: _effort ?? s.chatDefault,
            onTap: changes
                ? () => _then(
                    _chooseEffort(
                      context,
                      kind,
                      _effort,
                      (e) => setState(() => _effort = e),
                    ),
                  )
                : null,
          ),
        if (kind.permissions.isNotEmpty)
          _ChoiceRow(
            icon: Icons.shield_outlined,
            title: s.chatPermission,
            // A chat begun under its agent's own modes shows the one it
            // now runs with; saved only if changed.
            value: permissionName(s, fitPermission(kind, _permission)),
            onTap: changes
                ? () => _then(
                    _choosePermission(
                      context,
                      kind,
                      fitPermission(kind, _permission),
                      (m) => setState(() => _permission = m),
                    ),
                  )
                : null,
          ),
        // Another account carries the same session on: one at its limit
        // is left for another.
        if (w != null && kind.accounts)
          _ChoiceRow(
            icon: Icons.account_circle_outlined,
            title: s.chatAccount,
            value: _accountName(s, w, kind, _account),
            onTap: changes
                ? () => _then(
                    _chooseAccount(
                      context,
                      worker: w,
                      kind: kind,
                      chosen: _account,
                      onPick: (id) => setState(() => _account = id),
                    ),
                  )
                : null,
          ),
      ],
      // Only a chat hears of the limit; a terminal is left as it stops.
      if (chat.talks)
        _ToggleRow(
          icon: Icons.update_rounded,
          title: s.chatCarryOnAlways,
          hint: s.chatCarryOnAlwaysHint,
          value: _carryOn,
          onChanged: (on) {
            setState(() => _carryOn = on);
            unawaited(_apply());
          },
        ),
      _ChoiceRow(
        icon: Icons.smart_toy_outlined,
        title: s.chatAgent,
        value: kind?.label ?? chat.agent,
        onTap: moves.isEmpty || !changes
            ? null
            : () async {
                final got = await choose<String>(
                  context,
                  title: s.chatAgent,
                  selected: _agent,
                  options: [for (final k in moves) Option(k.id, k.label)],
                );
                if (got != null && mounted) await _switchTo(got);
              },
      ),
    ];
  }

  /// What is changed seldom: its roles, tools and what it is told.
  List<Widget> _more(S s, Chat chat, bool changes) {
    final kind = _kind;
    return [
      if (kind != null && (kind.rules || _roles.isNotEmpty))
        _ChoiceRow(
          icon: Icons.badge_outlined,
          title: s.agentRoles,
          value: _rolesLine(s, _roles),
          onTap: changes
              ? () => _then(
                  _chooseRoles(
                    context,
                    chosen: _roles,
                    onToggle: (id) => setState(() {
                      if (!_roles.remove(id)) _roles.add(id);
                    }),
                  ),
                )
              : null,
        ),
      // Claude's alone: given to every Claude chat as it starts.
      if (kind?.id == 'claude')
        _ChoiceRow(
          icon: Icons.verified_user_outlined,
          title: s.allowedCommands,
          onTap: () => openAllows(context),
        ),
      // Given by hand before roles: shown to be dropped.
      if (kind?.id == 'claude' && (_was?.allowSets.isNotEmpty ?? false))
        _ChoiceRow(
          icon: Icons.playlist_add_check_rounded,
          title: s.permissionSets,
          value: _namesOf(s, [
            for (final a in _agents.allowSets)
              if (_sets.contains(a.id)) a.name,
          ]),
          onTap: changes
              ? () => _then(
                  _chooseMany(
                    context,
                    title: s.permissionSets,
                    options: [
                      for (final a in _agents.allowSets) Option(a.id, a.name),
                    ],
                    chosen: _sets,
                    onToggle: (id) => setState(() {
                      if (!_sets.remove(id)) _sets.add(id);
                    }),
                    more: (
                      label: s.editPermissionSets,
                      icon: Icons.edit_outlined,
                      onTap: () => openAllowSets(context),
                    ),
                  ),
                )
              : null,
        ),
      if (_kept.isNotEmpty)
        _ChoiceRow(
          icon: Icons.rule_rounded,
          title: s.agentRules,
          value: _namesOf(s, [
            for (final r in _rules)
              _ruleName(s, AgentRule(id: '', name: r.name, body: r.body)),
          ]),
          onTap: changes ? () => _then(_chooseRules()) : null,
        ),
      if (kind != null && kind.plugins.isNotEmpty)
        _ChoiceRow(
          icon: Icons.extension_outlined,
          title: s.chatPlugins,
          value: _pluginsLine(s, kind, _plugins),
          onTap: changes
              ? () => _then(
                  _choosePlugins(
                    context,
                    kind: kind,
                    plugins: _plugins,
                    onChange: (got) => setState(() => _plugins = got),
                  ),
                )
              : null,
        ),
      if (kind != null && (kind.skills.isNotEmpty || _skills.isNotEmpty))
        _ChoiceRow(
          icon: Icons.school_outlined,
          title: s.chatSkills,
          value: _namesOf(s, _skills),
          onTap: changes
              ? () => _then(
                  _chooseSkills(
                    context,
                    kind: kind,
                    chosen: _skills,
                    onToggle: (skill) => setState(() {
                      if (!_skills.remove(skill)) _skills.add(skill);
                    }),
                  ),
                )
              : null,
        ),
      if ((kind?.events ?? false) || _subs.isNotEmpty)
        _ChoiceRow(
          icon: Icons.call_merge,
          title: s.chatSubscriptions,
          value: _subs.isEmpty ? s.none : '${_subs.length}',
          onTap: () => _openSubs(kind?.events ?? false),
        ),
      _ChoiceRow(
        icon: Icons.article_outlined,
        title: s.chatContext,
        onTap: () => openChatContext(context, chat),
      ),
    ];
  }

  /// Its rules given by hand before roles, in a sheet: those written
  /// here, then those kept that no longer are.
  Future<void> _chooseRules() {
    final s = S.of(context);
    final orphans = _orphans;
    final chosen = {
      for (final rule in _agents.rules)
        if (_chosen(rule)) 'r${rule.id}',
      for (final (i, r) in orphans.indexed)
        if (_keep.contains(r)) 'o$i',
    };
    return _chooseMany(
      context,
      title: s.agentRules,
      options: [
        for (final rule in _agents.rules)
          Option('r${rule.id}', _ruleName(s, rule)),
        for (final (i, r) in orphans.indexed)
          Option(
            'o$i',
            _ruleName(s, AgentRule(id: '', name: r.name, body: r.body)),
          ),
      ],
      chosen: chosen,
      onToggle: (key) => setState(() {
        if (!chosen.remove(key)) chosen.add(key);
        if (key.startsWith('r')) {
          final rule = _agents.rules.firstWhere((r) => 'r${r.id}' == key);
          _toggle(rule);
        } else {
          final r = orphans[int.parse(key.substring(1))];
          if (!_keep.remove(r)) _keep.add(r);
        }
      }),
    );
  }

  /// Its subscriptions on a page of their own, each kept as it is made.
  Future<void> _openSubs(bool watched) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ChatSubsScreen(
          subs: _subs,
          watched: watched,
          read: () async {
            await _readSubs();
            return _subs;
          },
          onOpen: _openSub,
        ),
      ),
    );
    await _readSubs();
  }
}

/// A chat's subscriptions, listed and opened.
class _ChatSubsScreen extends StatefulWidget {
  final List<Subscription> subs;
  final bool watched;
  final Future<List<Subscription>> Function() read;
  final Future<void> Function(Subscription? sub) onOpen;

  const _ChatSubsScreen({
    required this.subs,
    required this.watched,
    required this.read,
    required this.onOpen,
  });

  @override
  State<_ChatSubsScreen> createState() => _ChatSubsScreenState();
}

class _ChatSubsScreenState extends State<_ChatSubsScreen> {
  late List<Subscription> _subs = widget.subs;

  Future<void> _open(Subscription? sub) async {
    await widget.onOpen(sub);
    final subs = await widget.read();
    if (mounted) setState(() => _subs = subs);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(title: s.chatSubscriptions, showBack: true),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.fromLTRB(20 + gutter, 0, 20 + gutter, 24),
                  children: [
                    _SubscriptionsList(
                      subs: _subs,
                      watched: widget.watched,
                      onOpen: _open,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
