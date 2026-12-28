part of 'chat_screen.dart';

/// A chat's profile, as a messenger's (asked 2026-12-01, after Telegram's;
/// opened from its head): its logo, name and state large, what is done to
/// it as tiles, its task, what it has spent, its settings, then what it
/// has shared — subchats, pull requests, files and links — in tabs.
///
/// Its settings, seen and changed after it began (asked as "wanna see
/// and edit the chat settings, model and etc", 2026-11-22): where it runs —
/// the computer and existing folder, which stay — and what it runs
/// with, which can change: its project, agent, model, effort, permissions, plugins,
/// skills and rules. Each is saved as it is picked (asked 2026-12-01:
/// easier to use, no Save): the row is changed and the worker starts the
/// chat's program again with them on the same session, once the turn
/// under way is done. The title is saved as it is left.
class ChatProfileScreen extends StatefulWidget {
  final String chat;

  /// Supplies the latest status and shared files for an open conversation.
  final TalkFeed? feed;

  const ChatProfileScreen({super.key, required this.chat, this.feed});

  @override
  State<ChatProfileScreen> createState() => _ChatProfileScreenState();
}

/// What a profile's tabs show.
enum _ProfileTab { subchats, pulls, files, links }

typedef _ProfileAction = ({String id, bool create});

class _ChatProfileScreenState extends State<ChatProfileScreen> {
  final _agents = Agents.instance;
  final _title = TextEditingController();
  final _scroll = ScrollController();

  /// Scrolled past its large head: the small one shows in the bar.
  bool _small = false;
  bool _atTop = true;

  _ProfileTab _tab = _ProfileTab.subchats;

  /// The pull requests it opened, and its words carrying files or links;
  /// read as it opens.
  List<ChatPull> _pulls = const [];
  late List<ChatItem> _shared = widget.feed?.loadedShared ?? const [];

  Future<void> _readPulls() async {
    try {
      final pulls = await _agents.pullsOf(widget.chat);
      if (mounted) setState(() => _pulls = pulls);
    } catch (_) {
      // A server without the table yet: none.
    }
  }

  Future<void> _readShared() async {
    final feed = widget.feed;
    if (feed == null) return;
    try {
      await feed.cacheReady;
      if (!mounted) return;
      setState(() => _shared = feed.loadedShared);
      final shared = await feed.shared();
      if (mounted) setState(() => _shared = shared);
    } catch (_) {
      // Offline: keep the files and links already in the transcript.
    }
  }

  void _scrolled() {
    final small = _scroll.offset > 190;
    final atTop = _scroll.offset <= 4;
    if (small != _small || atTop != _atTop) {
      setState(() {
        _small = small;
        _atTop = atTop;
      });
    }
  }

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
        builder: (_) => SubscriptionScreen(
          chat: widget.chat,
          project: _agents.project(_agents.chat(widget.chat)?.projectId),
          sub: sub,
        ),
      ),
    );
    await _readSubs();
  }

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    _agents.watch();
    unawaited(_agents.readChatOptions());
    _scroll.addListener(_scrolled);
    unawaited(_readSubs());
    unawaited(_readPulls());
    unawaited(_readShared());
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
    _scroll.dispose();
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

  bool _movingProject = false;

  Future<void> _moveProject(Chat chat, AgentProject? project) async {
    if (_movingProject ||
        project?.id == chat.projectId &&
            (project != null || chat.projectName == null)) {
      return;
    }
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _movingProject = true);
    try {
      // The worker keeps existing workspaces. Before the first start it
      // still needs the destination's folders, just as on Create.
      final worker = _w;
      if (chat.dir == null &&
          worker != null &&
          project != null &&
          needsProjectSetup(worker, project)) {
        final ready = await setupProjectFolders(
          context,
          worker,
          project,
          creating: true,
        );
        if (!mounted || !ready) return;
      }
      await _saving;
      await _agents.setChatProject(chat.id, project);
    } catch (_) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(s.chatProjectFailed)));
      }
    } finally {
      if (mounted) setState(() => _movingProject = false);
    }
  }

  /// Another agent takes over afresh, told what was said: asked first,
  /// as it can't be taken back within the session.
  Future<void> _switchTo(String id) async {
    final s = S.of(context);
    final from = _kindOf(_was?.agent)?.label ?? _was?.agent ?? '';
    final to = _kindOf(id)?.label ?? id;
    if (id != _was?.agent) {
      final ok = await showAppDialog<bool>(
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
    final statusChanges = Listenable.merge([
      _agents.sendChanges,
      widget.feed?.state,
    ]);
    final kind = _kind;
    // A worker from before this can't take them up: shown, not changed.
    final changes = kind?.settings ?? false;
    return PopScope(
      // The title is saved as the page is left, as any field is.
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(_apply());
      },
      child: ChatFormScaffold(
        body: SafeArea(
          maintainBottomViewPadding: true,
          child: Column(
            children: [
              DeskColumn(
                child: ListenableBuilder(
                  listenable: statusChanges,
                  builder: (context, _) => _bar(context, chat),
                ),
              ),
              Expanded(
                child: DeskGutter(
                  builder: (context, gutter) => ListView(
                    controller: _scroll,
                    padding: EdgeInsets.fromLTRB(
                      16 + gutter,
                      0,
                      16 + gutter,
                      0,
                    ),
                    children: [
                      if (chat != null) ...[
                        // Do not fly an offscreen logo back through the bar.
                        HeroMode(
                          enabled: _atTop,
                          child: ListenableBuilder(
                            listenable: statusChanges,
                            builder: (context, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _top(context, chat),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        _ActionTiles(tiles: _tiles(s, chat)),
                        if (chat.taskUuid case final task?)
                          ChatRowGroup(children: [ChatTaskBar(uuid: task)]),
                        ?_usage(context, chat),
                      ],
                      if (kind != null && !changes)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(
                            s.chatSettingsOld(_w?.name ?? ''),
                            style: TextStyle(color: p.muted, fontSize: 13.5),
                          ),
                        ),
                      if (chat != null)
                        ChatRowGroup(
                          label: s.chatRunsWith,
                          footnote: changes
                              ? s.chatSettingsHint(kind?.label ?? '')
                              : null,
                          children: _runsWith(s, chat, changes),
                        ),
                      if (chat != null)
                        ChatRowGroup(
                          footnote: s.chatProjectHint,
                          children: [
                            SettingsRow.compact(
                              icon: AgentIcons.projects,
                              title: s.chatProject,
                              value: chatProjectName(chat) ?? s.chatNoProject,
                              trailing: _movingProject
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : null,
                              onTap: _movingProject
                                  ? null
                                  : () => chooseChatProject(
                                      context,
                                      chat.projectId,
                                      (p) => _moveProject(chat, p),
                                    ),
                            ),
                          ],
                        ),
                      if (chat != null)
                        ChatRowGroup(
                          label: s.chatMore,
                          children: _more(s, chat, changes),
                        ),
                      if (chat != null) ..._shown(context, chat),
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

  ChatState? get _heard => ChatState.fromWire(widget.feed?.state.value);

  /// Back, and once its large head is scrolled away, the chat's small
  /// one, as in the chat.
  Widget _bar(BuildContext context, Chat? chat) {
    final p = AppTheme.of(context);
    final dialog = ChatFormScaffold.inDialog(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(dialog ? 16 : 4, 6, 4, 4),
      child: Row(
        children: [
          if (!dialog)
            IconButton(
              icon: Icon(Icons.arrow_back, color: p.muted),
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          if (chat != null)
            Expanded(
              child: IgnorePointer(
                ignoring: !_small,
                child: AnimatedOpacity(
                  opacity: _small ? 1 : 0,
                  duration: const Duration(milliseconds: 160),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _scroll.animateTo(
                      0,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                    ),
                    child: Row(
                      children: [
                        ChatLogo(chat: chat, size: 30, heard: _heard),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                chat.name.isEmpty
                                    ? unnamedChatLabel(chat)
                                    : chat.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text.rich(
                                chatInfoLine(context, chat, heard: _heard),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.muted, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            const Spacer(),
          if (dialog) const CloseButton(),
        ],
      ),
    );
  }

  /// Its logo large, its name — changed where it stands — the line it has
  /// in the list, then when it began and where it runs, which stay.
  List<Widget> _top(BuildContext context, Chat chat) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final w = _w;
    final begun = chat.createdAt;
    return [
      const SizedBox(height: 4),
      Center(
        child: _ProfilePart.logo.link(
          chat,
          ChatLogo(chat: chat, size: 88, heard: _heard),
          profile: true,
        ),
      ),
      const SizedBox(height: 14),
      Focus(
        onFocusChange: (on) {
          if (!on) unawaited(_apply());
        },
        child: _ProfilePart.title.link(
          chat,
          TextField(
            controller: _title,
            textAlign: TextAlign.center,
            minLines: 1,
            maxLines: 2,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _apply(),
            style: TextStyle(
              color: p.text,
              fontSize: 22,
              fontWeight: FontWeight.w600,
            ),
            // Bare, as a name is: none of the fields' frame.
            decoration: InputDecoration(
              isCollapsed: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              semanticCounterText: s.chatTitle,
              hintText: chat.automaticTitle,
              hintStyle: TextStyle(
                color: p.faint,
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          profile: true,
        ),
      ),
      const SizedBox(height: 6),
      _ProfilePart.info.link(
        chat,
        Text.rich(
          chatInfoLine(context, chat, heard: _heard),
          textAlign: TextAlign.center,
          style: TextStyle(color: p.muted, fontSize: 13.5),
        ),
        profile: true,
      ),
      const SizedBox(height: 4),
      Text(
        [
          if (begun != null) s.chatBegun(_whenShort(begun)),
          w == null
              ? '—'
              : w.online
              ? w.name
              : '${w.name} (${s.chatOffline})',
          w == null ? chat.dir ?? '~' : shortWorkerPath(w, chat.dir ?? '~'),
        ].join(' · '),
        textAlign: TextAlign.center,
        style: TextStyle(color: p.faint, fontSize: 12.5),
      ),
    ];
  }

  /// What is done to it most, as tiles: stop or start again, mute,
  /// compact and a new subchat. The rest stays in its head's ⋮.
  List<(IconData, String, VoidCallback)> _tiles(S s, Chat chat) {
    final kind = _kind;
    final say = ScaffoldMessenger.maybeOf(context);
    Future<void> tried(Future<void> Function() act) async {
      try {
        await act();
      } catch (e) {
        say?.showSnackBar(SnackBar(content: Text('$e')));
      }
    }

    return [
      if (chat.live)
        (
          Icons.stop_rounded,
          s.chatStop,
          () => unawaited(tried(() => _agents.stop(chat.id))),
        )
      else if (chat.state != ChatState.asked &&
          chat.state != ChatState.waiting &&
          _agents.canLaunch(chat.id))
        (
          Icons.replay_rounded,
          s.chatAgain,
          () => unawaited(tried(() => _agents.again(chat.id))),
        ),
      chat.muted
          ? (
              Icons.notifications_outlined,
              s.chatUnmute,
              () =>
                  unawaited(tried(() => _agents.mute([chat.id], muted: false))),
            )
          : (
              Icons.notifications_off_outlined,
              s.chatMute,
              () =>
                  unawaited(tried(() => _agents.mute([chat.id], muted: true))),
            ),
      if (chat.inChat && chat.live && (kind?.compacts ?? false))
        (
          Icons.compress_rounded,
          s.chatCompact,
          () => unawaited(tried(() => _agents.compact(chat.id))),
        ),
      if (_subchats)
        (Icons.subdirectory_arrow_right_rounded, s.chatSubchat, _newSubchat),
    ];
  }

  /// Whether its computer begins subchats, with any of its agents.
  bool get _subchats => _agents.canStartSubchat(_was);

  void _newSubchat() => _subchat(widget.chat, create: true);

  void _subchat(String id, {bool create = false}) {
    if (ChatFormScaffold.inDialog(context)) {
      Navigator.pop<_ProfileAction>(context, (id: id, create: create));
    } else if (create) {
      _openSubchat(context, id);
    } else {
      openChat(context, id);
    }
  }

  /// What it has spent: its context and its account's limits as gauges,
  /// its cost; a tap opens all of it. Nothing before its first turn.
  Widget? _usage(BuildContext context, Chat chat) {
    final s = S.of(context);
    final feed = widget.feed;
    ChatUsage? read() {
      final now = _agents.chat(chat.id) ?? chat;
      final own = feed?.usage.value ?? now.usage;
      final account = _agents.accountOf(now)?.usage;
      if (own == null && account == null) return null;
      return (own ?? const ChatUsage()).withLimitsOf(account);
    }

    final usage = read();
    if (usage == null || usage.isEmpty) return null;
    int start() {
      final told = _agents.startContextOf(_agents.chat(chat.id) ?? chat);
      return told == null ? 0 : roughTokens(told);
    }

    return ChatRowGroup(
      label: s.usageTitle,
      children: [
        InkWell(
          onTap: () => showChatUsage(
            context,
            changes: feed == null
                ? _agents
                : Listenable.merge([_agents, feed.usage]),
            read: read,
            account: () => switch (_agents.accountOf(chat)) {
              final a? => accountTitle(a),
              null => null,
            },
            start: start,
            big: bigContext,
            onContext: () => unawaited(openChatContext(context, chat)),
          ),
          child: feed == null
              ? ChatUsageGauges(usage: usage)
              : ValueListenableBuilder(
                  valueListenable: feed.usage,
                  builder: (context, _, _) =>
                      ChatUsageGauges(usage: read() ?? usage),
                ),
        ),
      ],
    );
  }

  /// What it has shared, in tabs — those with anything in them: its
  /// subchats, the pull requests it opened, the files and links said.
  List<Widget> _shown(BuildContext context, Chat chat) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final subchats = [
      for (final c in _agents.listedChats)
        if (c.parentId == chat.id) c,
    ];
    final files = [
      for (final item in _shared)
        if (item.body['files'] case final List list)
          for (final file in list.whereType<Map>()) (item: item, file: file),
    ];
    final links = _linksOf(_shared);
    final tabs = [
      if (subchats.isNotEmpty || _subchats)
        (_ProfileTab.subchats, s.subchats, subchats.length),
      if (_pulls.isNotEmpty) (_ProfileTab.pulls, s.chatPulls, _pulls.length),
      if (files.isNotEmpty) (_ProfileTab.files, s.chatFiles, files.length),
      if (links.isNotEmpty) (_ProfileTab.links, s.chatLinks, links.length),
    ];
    if (tabs.isEmpty) return const [];
    final on = tabs.any((t) => t.$1 == _tab) ? _tab : tabs.first.$1;
    return [
      const SizedBox(height: 24),
      ChatProfileTabs<_ProfileTab>(
        on: on,
        onPick: (tab) => setState(() => _tab = tab),
        tabs: [
          for (final (tab, name, n) in tabs)
            (tab, n == 0 ? name : '$name $n', p.text),
        ],
      ),
      Divider(height: 1, thickness: 0.5, color: p.border),
      const SizedBox(height: 8),
      ...switch (on) {
        _ProfileTab.subchats => [
          for (final c in subchats)
            ChatListRow(
              chat: c,
              onOpen: () => _subchat(c.id),
              picking: false,
              picked: false,
              onPick: () {},
              project: false,
            ),
          if (_subchats) _AddRow(label: s.newSubchat, onTap: _newSubchat),
        ],
        _ProfileTab.pulls => [for (final pull in _pulls) _PullRow(pull: pull)],
        _ProfileTab.files => _files(context, chat, files),
        _ProfileTab.links => [
          for (final link in links)
            _LinkRow(url: link.url, from: _fromOf(s, chat, link.item)),
        ],
      },
    ];
  }

  /// Its photos in a grid, newest first, then its other files.
  List<Widget> _files(
    BuildContext context,
    Chat chat,
    List<({ChatItem item, Map file})> files,
  ) {
    final s = S.of(context);
    final feed = widget.feed;
    final photos = [
      if (feed != null)
        for (final f in files)
          if (ChatFiles.isPhotoReference(f.file)) f,
    ];
    return [
      if (photos.isNotEmpty)
        GridView.count(
          crossAxisCount: 3,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 8),
          children: [
            for (final f in photos)
              _SharedPhoto(
                feed: feed!,
                object: '${f.file['key']}',
                bytes: f.file['size'] is int ? f.file['size'] : null,
                name: '${f.file['name']}',
                caption: f.item.text,
                at: f.item.at,
              ),
          ],
        ),
      for (final f in files)
        if (!photos.contains(f))
          _FileRow(
            name: '${f.file['name']}',
            size: f.file['size'] is int ? f.file['size'] as int : null,
            from: _fromOf(s, chat, f.item),
          ),
    ];
  }

  /// "You · 13:52", "Claude · 14:04": who said [item], and when.
  String _fromOf(S s, Chat chat, ChatItem item) {
    final sender = item.body['sender'];
    final who = item.kind == 'user'
        ? sender is Map
              ? '${sender['title'] ?? sender['name'] ?? s.chatYou}'
              : s.chatYou
        : _kind?.label ?? chat.agent;
    final at = item.at;
    return at == null ? who : '$who · ${_whenShort(at)}';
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
        SettingsRow.compact(
          icon: Icons.auto_awesome_outlined,
          title: s.chatModel,
          value: chatModelName(s, kind, _model),
          onTap: changes
              ? () => _then(
                  chooseChatModel(
                    context,
                    kind,
                    _model,
                    (m) => setState(() => _model = m),
                  ),
                )
              : null,
        ),
        if (kind.efforts.isNotEmpty)
          SettingsRow.compact(
            icon: Icons.speed_rounded,
            title: s.chatEffort,
            value: _effort ?? s.chatDefault,
            onTap: changes
                ? () => _then(
                    chooseChatEffort(
                      context,
                      kind,
                      _effort,
                      (e) => setState(() => _effort = e),
                    ),
                  )
                : null,
          ),
        if (kind.permissions.isNotEmpty)
          SettingsRow.compact(
            icon: Icons.shield_outlined,
            title: s.chatPermission,
            // A chat begun under its agent's own modes shows the one it
            // now runs with; saved only if changed.
            value: permissionName(s, fitPermission(kind, _permission)),
            onTap: changes
                ? () => _then(
                    chooseChatPermission(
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
          SettingsRow.compact(
            icon: AgentIcons.accounts,
            title: s.chatAccount,
            value: chatAccountName(s, w, kind, _account),
            onTap: changes
                ? () => _then(
                    chooseChatAccount(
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
        ChatToggleRow(
          icon: Icons.update_rounded,
          title: s.chatCarryOnAlways,
          hint: s.chatCarryOnAlwaysHint,
          value: _carryOn,
          onChanged: (on) {
            setState(() => _carryOn = on);
            unawaited(_apply());
          },
        ),
      SettingsRow.compact(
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
        SettingsRow.compact(
          icon: AgentIcons.roles,
          title: s.agentRoles,
          value: chatRolesLine(s, _roles),
          onTap: changes
              ? () => _then(
                  chooseChatRoles(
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
        SettingsRow.compact(
          icon: Icons.verified_user_outlined,
          title: s.allowedCommands,
          onTap: () => openAllows(context),
        ),
      // Given by hand before roles: shown to be dropped.
      if (kind?.id == 'claude' && (_was?.allowSets.isNotEmpty ?? false))
        SettingsRow.compact(
          icon: Icons.playlist_add_check_rounded,
          title: s.permissionSets,
          value: chatOptionNames(s, [
            for (final a in _agents.allowSets)
              if (_sets.contains(a.id)) a.name,
          ]),
          onTap: changes
              ? () => _then(
                  chooseChatOptions(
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
        SettingsRow.compact(
          icon: Icons.rule_rounded,
          title: s.agentRules,
          value: chatOptionNames(s, [
            for (final r in _rules)
              agentRuleName(s, AgentRule(id: '', name: r.name, body: r.body)),
          ]),
          onTap: changes ? () => _then(_chooseRules()) : null,
        ),
      if (kind != null && kind.plugins.isNotEmpty)
        SettingsRow.compact(
          icon: Icons.extension_outlined,
          title: s.chatPlugins,
          value: chatPluginsLine(s, kind, _plugins),
          onTap: changes
              ? () => _then(
                  chooseChatPlugins(
                    context,
                    kind: kind,
                    plugins: _plugins,
                    onChange: (got) => setState(() => _plugins = got),
                  ),
                )
              : null,
        ),
      if (kind != null && (kind.skills.isNotEmpty || _skills.isNotEmpty))
        SettingsRow.compact(
          icon: Icons.school_outlined,
          title: s.chatSkills,
          value: chatOptionNames(s, _skills),
          onTap: changes
              ? () => _then(
                  chooseChatSkills(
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
        SettingsRow.compact(
          icon: Icons.call_merge,
          title: s.chatSubscriptions,
          value: _subs.isEmpty ? s.none : '${_subs.length}',
          onTap: () => _openSubs(kind?.events ?? false),
        ),
      SettingsRow.compact(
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
    return chooseChatOptions(
      context,
      title: s.agentRules,
      options: [
        for (final rule in _agents.rules)
          Option('r${rule.id}', agentRuleName(s, rule)),
        for (final (i, r) in orphans.indexed)
          Option(
            'o$i',
            agentRuleName(s, AgentRule(id: '', name: r.name, body: r.body)),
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

/// A time today alone; another day's with its day.
String _whenShort(DateTime at) => DateUtils.isSameDay(at, DateTime.now())
    ? Dates.time(at)
    : '${Dates.day(at)} ${Dates.time(at)}';

final _linkPattern = RegExp(r"""https?://[^\s<>()\[\]{}"'`]+""");

/// The links said in [items], newest first, each once.
List<({String url, ChatItem item})> _linksOf(List<ChatItem> items) {
  final seen = <String>{};
  return [
    for (final item in items)
      for (final m in _linkPattern.allMatches(item.text))
        if (m.group(0)!.replaceFirst(RegExp(r'[.,;:!?*_]+$'), '') case final url
            when seen.add(url))
          (url: url, item: item),
  ];
}

/// A row that adds one: "+ New subchat" under a profile's subchats.
class _AddRow extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _AddRow({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            SizedBox(
              width: ChatRowShape.box,
              child: Icon(Icons.add_rounded, color: p.muted),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.muted,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A row of a profile's tabs: something round on the left, a line, and a
/// fainter one under it; a tap does [onTap].
class _SharedRow extends StatelessWidget {
  final Widget lead;
  final String title;
  final String under;
  final Color? titleColour;
  final VoidCallback? onTap;

  const _SharedRow({
    required this.lead,
    required this.title,
    required this.under,
    this.titleColour,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: ChatRowShape.box,
              child: Center(child: lead),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: titleColour ?? p.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    under,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.faint, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _openProfileLink(BuildContext context, String url) async {
  if (await openPage(url)) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    Notice(S.of(context).chatLinkCopied, icon: Icons.link_rounded),
  );
}

/// A pull request the chat opened: its number and repository, and when.
class _PullRow extends StatelessWidget {
  final ChatPull pull;

  const _PullRow({required this.pull});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final url =
        pull.url ?? 'https://github.com/${pull.repo}/pull/${pull.number}';
    return _SharedRow(
      lead: SurfaceBox(
        surface: Surface.panel,
        oval: true,
        colour: p.panel,
        child: SizedBox.square(
          dimension: 36,
          child: Icon(Icons.call_merge, size: 19, color: p.text),
        ),
      ),
      title: '#${pull.number} · ${pull.repo}',
      under: [
        url.replaceFirst(RegExp('^https?://'), ''),
        if (pull.at case final at?) _whenShort(at),
      ].join(' · '),
      onTap: () => _openProfileLink(context, url),
    );
  }
}

/// A file said in the chat, not a photo: its name, size and who sent it.
class _FileRow extends StatelessWidget {
  final String name;
  final int? size;
  final String from;

  const _FileRow({required this.name, required this.size, required this.from});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final dot = name.lastIndexOf('.');
    final ext = dot < 0 || dot == name.length - 1
        ? ''
        : name.substring(dot + 1).toUpperCase();
    return _SharedRow(
      lead: SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.circular(10),
        colour: p.panel,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10)),
          child: ext.isEmpty || ext.length > 4
              ? Icon(Icons.insert_drive_file_outlined, size: 20, color: p.muted)
              : Text(
                  ext,
                  style: TextStyle(
                    color: p.muted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ),
      title: name,
      under: [if (size case final size?) sizeWord(size), from].join(' · '),
    );
  }
}

/// A link said in the chat.
class _LinkRow extends StatelessWidget {
  final String url;
  final String from;

  const _LinkRow({required this.url, required this.from});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return _SharedRow(
      lead: SurfaceBox(
        surface: Surface.panel,
        oval: true,
        colour: p.panel,
        child: SizedBox.square(
          dimension: 36,
          child: Icon(Icons.link_rounded, size: 20, color: p.muted),
        ),
      ),
      title: url.replaceFirst(RegExp('^https?://'), ''),
      titleColour: const Color(0xFF7FB0E8),
      under: from,
      onTap: () => _openProfileLink(context, url),
    );
  }
}

/// A photo said in the chat, a square of the profile's grid; a tap opens
/// it whole.
class _SharedPhoto extends StatefulWidget {
  final TalkFeed feed;
  final String object;
  final int? bytes;
  final String name;
  final String caption;
  final DateTime? at;

  const _SharedPhoto({
    required this.feed,
    required this.object,
    required this.bytes,
    required this.name,
    required this.caption,
    required this.at,
  });

  @override
  State<_SharedPhoto> createState() => _SharedPhotoState();
}

class _SharedPhotoState extends State<_SharedPhoto> {
  late var _photo = widget.feed.photo(widget.object, bytes: widget.bytes);

  @override
  void didUpdateWidget(_SharedPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.feed != oldWidget.feed || widget.object != oldWidget.object) {
      _photo = widget.feed.photo(widget.object, bytes: widget.bytes);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final feed = widget.feed;
    final object = widget.object;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.circular(8),
        colour: p.panel,
        child: FutureBuilder(
          key: ValueKey(_photo),
          future: _photo,
          initialData: widget.feed.knownPhoto(widget.object),
          builder: (context, snap) {
            final photo = snap.hasError ? null : snap.data;
            if (photo == null) {
              if (snap.hasError) {
                return InkWell(
                  onTap: () => setState(() {
                    _photo = feed.photo(
                      object,
                      bytes: widget.bytes,
                      refresh: true,
                    );
                  }),
                  child: Icon(
                    snap.error is ChatTransferCancelled
                        ? Icons.download_rounded
                        : Icons.broken_image_outlined,
                    color: p.faint,
                  ),
                );
              }
              final transfer = feed.downloadOf(object);
              return transfer == null
                  ? const SizedBox.expand()
                  : ChatTransferOverlay(transfer);
            }
            final preview = ResizeImage(
              photo.image,
              width: 360,
              height: 360,
              policy: ResizeImagePolicy.fit,
            );
            return InkWell(
              onTap: () => showPhotoViewer(
                context,
                image: () async =>
                    (await feed.photo(object, bytes: widget.bytes)).image,
                loading: () =>
                    ChatTransferOverlay.viewer(feed.downloadOf(object)),
                preview: preview,
                name: widget.name,
                caption: widget.caption,
                time: widget.at == null ? null : _whenShort(widget.at!),
              ),
              child: Ink.image(image: preview, fit: BoxFit.cover),
            );
          },
        ),
      ),
    );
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
                    ChatSubscriptionsList(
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
