part of 'agent_catalog_screens.dart';

/// Roles ([AgentRole]): what a chat is given (asked 2026-12-01:
/// "precisely role i will attach on the chats, other 3 entities will be
/// under the hood"). Each is a name over rules, permission sets and kept
/// subscriptions, the three written on their own pages, reached from here.
class RolesScreen extends StatefulWidget {
  const RolesScreen({super.key});

  @override
  State<RolesScreen> createState() => _RolesScreenState();
}

class _RolesScreenState extends State<RolesScreen> {
  final _agents = Agents.instance;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    unawaited(_agents.loadRoles());
    unawaited(_agents.loadRules());
    unawaited(_agents.loadAllowSets());
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final roles = _agents.roles;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.agentRoles,
                showBack: true,
                actions: [
                  IconButton(
                    icon: Icon(Icons.rule_rounded, color: p.muted),
                    tooltip: s.agentRules,
                    onPressed: () => openRules(context),
                  ),
                  IconButton(
                    icon: Icon(Icons.shield_outlined, color: p.muted),
                    tooltip: s.permissionSets,
                    onPressed: () => openAllowSets(context),
                  ),
                  IconButton(
                    icon: Icon(Icons.call_merge, color: p.muted),
                    tooltip: s.keptSubscriptions,
                    onPressed: () => openKeptSubscriptions(context),
                  ),
                  IconButton(
                    icon: Icon(Icons.add, color: p.muted),
                    tooltip: s.newRole,
                    onPressed: () => openRole(context),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: roles.isEmpty
                  ? EmptyState(
                      icon: Icons.badge_outlined,
                      title: s.noRoles,
                      message: s.noRolesHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          16 + gutter,
                          4,
                          16 + gutter,
                          24,
                        ),
                        itemCount: roles.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) => _NamedRow(
                          name: roles[i].name,
                          what: _roleLine(s, roles[i]),
                          onTap: () => openRole(context, roles[i]),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> openRoles(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const RolesScreen()));

/// [role] edited, or a new one; the new one's id once saved, null if it
/// was not.
Future<String?> openRole(BuildContext context, [AgentRole? role]) =>
    Navigator.of(
      context,
    ).push(MaterialPageRoute<String>(builder: (_) => RoleScreen(role: role)));

/// What [role] holds, by name, as its row says it.
String _roleLine(S s, AgentRole role) {
  final agents = Agents.instance;
  return [
    for (final id in role.rules)
      if (agents.rule(id) case final rule?) agentRuleName(s, rule),
    for (final id in role.allowSets)
      if (agents.allowSet(id) case final set?) set.name,
    for (final id in role.subscriptions)
      if (agents.keptSubscription(id) case final kept?) kept.name,
  ].join(' · ');
}

/// The roles to choose for a chat, as on its form and in its settings,
/// with where they are written: a new one made here is chosen.
List<Widget> rolePicks(
  BuildContext context, {
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) {
  final s = S.of(context);
  final roles = Agents.instance.roles;
  return [
    AgentFormSection(s.agentRoles),
    AgentFormChoices(
      children: [
        for (final role in roles)
          AgentFormChoice(
            label: role.name,
            selected: chosen.contains(role.id),
            onTap: () => onToggle(role.id),
          ),
        AgentFormChoice(
          label: roles.isEmpty ? s.newRole : s.editRoles,
          icon: roles.isEmpty ? Icons.add : Icons.edit_outlined,
          selected: false,
          onTap: () async {
            if (roles.isNotEmpty) return openRoles(context);
            final made = await openRole(context);
            if (made != null) onToggle(made);
          },
        ),
      ],
    ),
  ];
}

/// A row of a list of named things: the name over what it is.
class _NamedRow extends StatelessWidget {
  final String name;
  final String what;
  final VoidCallback onTap;

  const _NamedRow({
    required this.name,
    required this.what,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SurfaceBox(
      surface: Surface.panel,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (what.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    what,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One role written or changed: its name, and which rules, permission
/// sets and kept subscriptions it holds.
class RoleScreen extends StatefulWidget {
  /// Null for a new one.
  final AgentRole? role;

  const RoleScreen({super.key, this.role});

  @override
  State<RoleScreen> createState() => _RoleScreenState();
}

class _RoleScreenState extends State<RoleScreen> {
  final _agents = Agents.instance;
  late final _name = TextEditingController(text: widget.role?.name);
  late final Set<String> _rules = {...?widget.role?.rules};
  late final Set<String> _sets = {...?widget.role?.allowSets};
  late final Set<String> _subs = {...?widget.role?.subscriptions};
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(_changed);
    _agents.addListener(_changed);
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    _name.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// [ids] of the [known] still there, in their order: one deleted since
  /// is let go.
  static List<String> _kept(Set<String> ids, Iterable<String> known) => [
    for (final id in known)
      if (ids.contains(id)) id,
  ];

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved = await _agents.saveRole(
        id: widget.role?.id,
        name: _name.text,
        rules: _kept(_rules, _agents.rules.map((r) => r.id)),
        allowSets: _kept(_sets, _agents.allowSets.map((a) => a.id)),
        subscriptions: _kept(_subs, _agents.subscriptions.map((k) => k.id)),
      );
      if (mounted) Navigator.of(context).pop(saved.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _delete() async {
    final s = S.of(context);
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.deleteRoleQuestion),
        content: Text(s.deleteRoleHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _agents.removeRole(widget.role!.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    void toggle(Set<String> ids, String id) => setState(() {
      if (!ids.remove(id)) ids.add(id);
    });
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: widget.role == null ? s.newRole : s.editRole,
                showBack: true,
                actions: [
                  if (widget.role != null)
                    IconButton(
                      icon: Icon(Icons.delete_outline, color: p.muted),
                      tooltip: s.delete,
                      onPressed: _delete,
                    ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.fromLTRB(
                    20 + gutter,
                    4,
                    20 + gutter,
                    24 + KeyboardGap.of(context),
                  ),
                  children: [
                    Text(
                      s.roleHint,
                      style: TextStyle(color: p.muted, fontSize: 13.5),
                    ),
                    AgentFormSection(s.permissionSetName),
                    AgentFormField(controller: _name),
                    AgentFormSection(s.agentRules),
                    AgentFormChoices(
                      children: [
                        for (final rule in _agents.rules)
                          AgentFormChoice(
                            label: agentRuleName(s, rule),
                            selected: _rules.contains(rule.id),
                            onTap: () => toggle(_rules, rule.id),
                          ),
                        AgentFormChoice(
                          label: _agents.rules.isEmpty
                              ? s.newRule
                              : s.editRules,
                          icon: _agents.rules.isEmpty
                              ? Icons.add
                              : Icons.edit_outlined,
                          selected: false,
                          onTap: () => _agents.rules.isEmpty
                              ? openRule(context)
                              : openRules(context),
                        ),
                      ],
                    ),
                    ...allowSetPicks(
                      context,
                      chosen: _sets,
                      onToggle: (id) => toggle(_sets, id),
                    ),
                    AgentFormSection(s.keptSubscriptions),
                    AgentFormChoices(
                      children: [
                        for (final kept in _agents.subscriptions)
                          AgentFormChoice(
                            label: kept.name,
                            selected: _subs.contains(kept.id),
                            onTap: () => toggle(_subs, kept.id),
                          ),
                        AgentFormChoice(
                          label: _agents.subscriptions.isEmpty
                              ? s.newKeptSubscription
                              : s.editKeptSubscriptions,
                          icon: _agents.subscriptions.isEmpty
                              ? Icons.add
                              : Icons.edit_outlined,
                          selected: false,
                          onTap: () async {
                            if (_agents.subscriptions.isNotEmpty) {
                              return openKeptSubscriptions(context);
                            }
                            final made = await openKeptSubscription(context);
                            if (made != null) toggle(_subs, made);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      s.roleSubscriptionsHint,
                      style: TextStyle(color: p.faint, fontSize: 12.5),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed: _saving || _name.text.trim().isEmpty
                            ? null
                            : _save,
                        child: Text(s.save),
                      ),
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

/// Subscriptions kept for roles ([KeptSubscription]): a chat given a role
/// that has one is subscribed so, from then on.
class KeptSubscriptionsScreen extends StatefulWidget {
  const KeptSubscriptionsScreen({super.key});

  @override
  State<KeptSubscriptionsScreen> createState() =>
      _KeptSubscriptionsScreenState();
}

class _KeptSubscriptionsScreenState extends State<KeptSubscriptionsScreen> {
  final _agents = Agents.instance;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    unawaited(_agents.loadRoles());
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final kept = _agents.subscriptions;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.keptSubscriptions,
                showBack: true,
                actions: [
                  IconButton(
                    icon: Icon(Icons.add, color: p.muted),
                    tooltip: s.newKeptSubscription,
                    onPressed: () => openKeptSubscription(context),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: kept.isEmpty
                  ? EmptyState(
                      icon: Icons.call_merge,
                      title: s.noKeptSubscriptions,
                      message: s.keptSubscriptionHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          16 + gutter,
                          4,
                          16 + gutter,
                          24,
                        ),
                        itemCount: kept.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) => _NamedRow(
                          name: kept[i].name,
                          what: [
                            kept[i].target ?? s.chatSubThisRepo,
                            subscriptionEventsLine(s, kept[i].events),
                          ].join(' · '),
                          onTap: () => openKeptSubscription(context, kept[i]),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> openKeptSubscriptions(BuildContext context) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const KeptSubscriptionsScreen()),
    );

/// [kept] edited, or a new one; the new one's id once saved.
Future<String?> openKeptSubscription(
  BuildContext context, [
  KeptSubscription? kept,
]) => Navigator.of(context).push(
  MaterialPageRoute<String>(
    builder: (_) => SubscriptionScreen.kept(kept: kept),
  ),
);
