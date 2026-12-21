part of 'agent_catalog_screens.dart';

/// Permission sets ([AllowSet]): Claude Code allow rules kept under a
/// name and chosen for a chat, on its form or in its settings (asked
/// 2026-11-30: "add a set of permissions, so i can add it to the chat").
/// Unlike [AllowsScreen]'s, which every Claude chat has, a set's rules
/// reach only the chats it is chosen for, from their next start.
class AllowSetsScreen extends StatefulWidget {
  const AllowSetsScreen({super.key});

  @override
  State<AllowSetsScreen> createState() => _AllowSetsScreenState();
}

class _AllowSetsScreenState extends State<AllowSetsScreen> {
  final _agents = Agents.instance;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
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
    final sets = _agents.allowSets;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.permissionSets,
                showBack: true,
                actions: [
                  IconButton(
                    icon: Icon(Icons.verified_user_outlined, color: p.muted),
                    tooltip: s.allowedCommands,
                    onPressed: () => openAllows(context),
                  ),
                  IconButton(
                    icon: Icon(Icons.add, color: p.muted),
                    tooltip: s.newPermissionSet,
                    onPressed: () => openAllowSet(context),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: sets.isEmpty
                  ? EmptyState(
                      icon: Icons.shield_outlined,
                      title: s.noPermissionSets,
                      message: s.noPermissionSetsHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          16 + gutter,
                          4,
                          16 + gutter,
                          24,
                        ),
                        itemCount: sets.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) => _AllowSetRow(set: sets[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> openAllowSets(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const AllowSetsScreen()));

/// [set] edited, or a new one; the new one's id once saved, null if it
/// was not.
Future<String?> openAllowSet(BuildContext context, [AllowSet? set]) =>
    Navigator.of(
      context,
    ).push(MaterialPageRoute<String>(builder: (_) => AllowSetScreen(set: set)));

/// The permission sets to choose for a chat, as on its form and in its
/// settings, with where they are written: a new one made here is chosen.
List<Widget> allowSetPicks(
  BuildContext context, {
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) {
  final s = S.of(context);
  final sets = Agents.instance.allowSets;
  return [
    AgentFormSection(s.permissionSets),
    AgentFormChoices(
      children: [
        for (final set in sets)
          AgentFormChoice(
            label: set.name,
            selected: chosen.contains(set.id),
            onTap: () => onToggle(set.id),
          ),
        AgentFormChoice(
          label: sets.isEmpty ? s.newPermissionSet : s.editPermissionSets,
          icon: sets.isEmpty ? Icons.add : Icons.edit_outlined,
          selected: false,
          onTap: () async {
            if (sets.isNotEmpty) return openAllowSets(context);
            final made = await openAllowSet(context);
            if (made != null) onToggle(made);
          },
        ),
      ],
    ),
  ];
}

class _AllowSetRow extends StatelessWidget {
  final AllowSet set;

  const _AllowSetRow({required this.set});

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
          onTap: () => openAllowSet(context, set),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  set.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (set.rules.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    set.rules.join('  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.muted,
                      fontFamily: MarkdownText.mono,
                      fontSize: 12,
                    ),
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

/// One permission set written or changed: its name, and its rules one a
/// line, as Claude Code writes them.
class AllowSetScreen extends StatefulWidget {
  /// Null for a new one.
  final AllowSet? set;

  const AllowSetScreen({super.key, this.set});

  @override
  State<AllowSetScreen> createState() => _AllowSetScreenState();
}

class _AllowSetScreenState extends State<AllowSetScreen> {
  late final _name = TextEditingController(text: widget.set?.name);
  late final _rules = TextEditingController(text: widget.set?.rules.join('\n'));
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(_changed);
  }

  @override
  void dispose() {
    _name.dispose();
    _rules.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved = await Agents.instance.saveAllowSet(
        id: widget.set?.id,
        name: _name.text,
        rules: _rules.text.split('\n'),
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
        title: Text(s.deletePermissionSetQuestion),
        content: Text(s.deletePermissionSetHint),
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
    await Agents.instance.removeAllowSet(widget.set!.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: widget.set == null
                    ? s.newPermissionSet
                    : s.editPermissionSet,
                showBack: true,
                actions: [
                  if (widget.set != null)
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
                    AgentFormSection(s.permissionSetName),
                    AgentFormField(controller: _name),
                    AgentFormSection(s.permissionSetRules),
                    SurfaceBox(
                      surface: Surface.field,
                      radius: BorderRadius.circular(12),
                      colour: p.field,
                      child: TextField(
                        controller: _rules,
                        minLines: 6,
                        maxLines: 20,
                        style: TextStyle(
                          color: p.text,
                          fontFamily: MarkdownText.mono,
                          fontSize: 13.5,
                        ),
                        decoration: InputDecoration(
                          hintText:
                              'Bash(flutter test *)\nBash(git push *)\n'
                              'WebFetch(domain:github.com)',
                          isDense: true,
                          filled: false,

                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      s.permissionSetRulesHint,
                      style: TextStyle(
                        color: p.muted,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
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
