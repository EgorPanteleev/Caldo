part of 'agents_screen.dart';

/// A chat's form and settings drawn as Settings is (asked 2026-12-01: "the
/// settings look awful"): panels of rows, each its name over what it is
/// set to, a tap opening a sheet to choose from — no walls of chips.
class _RowGroup extends StatelessWidget {
  final String? label;
  final List<Widget> children;
  final String? footnote;

  const _RowGroup({this.label, required this.children, this.footnote});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: label == null ? 12 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (label != null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: SectionLabel(label!.toUpperCase()),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SurfaceBox(
              surface: Surface.panel,
              radius: BorderRadius.circular(16),
              colour: p.panel,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    for (var i = 0; i < children.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          thickness: 1,
                          indent: _ChoiceRow.textStart,
                          color: p.border,
                        ),
                      children[i],
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (footnote != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                footnote!,
                style: TextStyle(color: p.faint, fontSize: 12.5, height: 1.4),
              ),
            ),
        ],
      ),
    );
  }
}

/// One row of a [_RowGroup]: an icon, its name, and under it what it is
/// set to. With [onTap] it opens what changes it; without, it only says.
class _ChoiceRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;

  const _ChoiceRow({
    required this.icon,
    required this.title,
    this.value,
    this.onTap,
    this.trailing,
  });

  /// Where the titles start, from the panel's edge.
  static const textStart = 16.0 + 22 + 16;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 9, trailing == null ? 12 : 8, 9),
          child: Row(
            children: [
              Icon(icon, size: 22, color: p.muted),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: TextStyle(color: p.text, fontSize: 15)),
                    if (value case final value? when value.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        value,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ),
              ?trailing,
              if (trailing == null && onTap != null)
                Icon(Icons.chevron_right, size: 20, color: p.faint),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row turned on and off where it is.
class _ToggleRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _ToggleRow({
    required this.icon,
    required this.title,
    this.hint,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => _ChoiceRow(
    icon: icon,
    title: title,
    value: hint,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    trailing: Switch(value: value, onChanged: onChanged),
  );
}

/// A field in a panel of its own, as the task form's name and notes.
class _PanelField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String? hint;
  final int lines;
  final bool autofocus;

  const _PanelField({
    required this.controller,
    required this.label,
    this.hint,
    this.lines = 1,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: FieldSurface(
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        minLines: lines > 1 ? 3 : 1,
        maxLines: lines,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          hintMaxLines: 3,
          alignLabelWithHint: lines > 1,
        ),
      ),
    ),
  );
}

/// Several of [options] chosen in a sheet, each turned on and off as it is
/// tapped; [onToggle] hears each. [more] is a row at the foot that makes or
/// edits what is chosen from.
Future<void> _chooseMany(
  BuildContext context, {
  required String title,
  required List<Option<String>> options,
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
  ({String label, IconData icon, VoidCallback onTap})? more,
}) => showAppSheet<void>(
  context,
  maxHeight: MediaQuery.sizeOf(context).height * 0.75,
  child: StatefulBuilder(
    builder: (context, setSheet) {
      final p = AppTheme.of(context);
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
              child: Text(
                title,
                style: TextStyle(
                  color: p.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final o in options)
              CheckboxListTile(
                contentPadding: const EdgeInsets.fromLTRB(24, 0, 16, 0),
                title: Text(
                  o.label,
                  style: TextStyle(color: p.text, fontSize: 15),
                ),
                value: chosen.contains(o.value),
                onChanged: (_) {
                  onToggle(o.value);
                  setSheet(() {});
                },
              ),
            if (more != null)
              ListTile(
                contentPadding: const EdgeInsets.fromLTRB(24, 0, 16, 0),
                leading: Icon(more.icon, color: p.muted),
                title: Text(more.label, style: TextStyle(color: p.muted)),
                onTap: () {
                  Navigator.pop(context);
                  more.onTap();
                },
              ),
          ],
        ),
      );
    },
  ),
);

/// What is chosen of [names], by name; "None" for nothing.
String _namesOf(S s, Iterable<String> names) {
  final all = [
    for (final n in names)
      if (n.trim().isNotEmpty) n.trim(),
  ];
  return all.isEmpty ? s.none : all.join(', ');
}

/// The model's name as the sheet shows it.
String _modelName(S s, AgentKind kind, String? model) {
  final id = model ?? kind.defaultModel;
  return kind.modelLabels[id] ?? id ?? s.chatDefault;
}

/// Effort chosen in a sheet: '' for the agent's default.
Future<void> _chooseEffort(
  BuildContext context,
  AgentKind kind,
  String? effort,
  ValueChanged<String?> onPick,
) async {
  final s = S.of(context);
  final got = await choose<String>(
    context,
    title: s.chatEffort,
    selected: effort ?? '',
    options: [
      Option('', s.chatDefault),
      for (final e in kind.efforts) Option(e, e),
    ],
  );
  if (got != null) onPick(got.isEmpty ? null : got);
}

Future<void> _choosePermission(
  BuildContext context,
  AgentKind kind,
  String? permission,
  ValueChanged<String> onPick,
) async {
  final got = await choose<String>(
    context,
    title: S.of(context).chatPermission,
    selected: permission,
    options: [
      for (final m in kind.permissions)
        Option(
          m,
          permissionName(S.of(context), m),
          detail: _reachDetail(S.of(context), m),
        ),
    ],
  );
  if (got != null) onPick(got);
}

/// [permission] as [kind] has it: a worker offering Caldo's own ([Reach])
/// shows a chat begun before them (Claude's `auto`, Codex's `never`…) at
/// the one it now runs with; one offering its agent's own, as it is, or
/// none if it doesn't offer it.
String? fitPermission(AgentKind kind, String? permission) {
  if (kind.permissions.contains(Reach.usual.name)) {
    return Reach.of(permission).name;
  }
  return kind.permissions.contains(permission) ? permission : null;
}

/// [permission]'s name: Caldo's own in the app's words, an agent's own as
/// it calls it.
String permissionName(S s, String? permission) => switch (permission) {
  null => s.chatDefault,
  'read' => s.reachRead,
  'ask' => s.reachAsk,
  'worktree' => s.reachWorktree,
  'full' => s.reachFull,
  final other => other,
};

String? _reachDetail(S s, String permission) => switch (permission) {
  'read' => s.reachReadDetail,
  'ask' => s.reachAskDetail,
  'worktree' => s.reachWorktreeDetail,
  'full' => s.reachFullDetail,
  _ => null,
};

/// The account [chosen] by its title; the worker's own for none.
String _accountName(S s, AgentWorker worker, AgentKind kind, String? chosen) {
  final all = Agents.instance.accountsOf(worker.id, kind.id);
  final a =
      all.where((a) => a.id == chosen).firstOrNull ??
      all.where((a) => a.main).firstOrNull;
  return a == null ? s.chatDefault : accountTitle(a);
}

/// An account chosen among those signed in, each with its limits, or one
/// more added: null for the worker's own.
Future<void> _chooseAccount(
  BuildContext context, {
  required AgentWorker worker,
  required AgentKind kind,
  required String? chosen,
  required ValueChanged<String?> onPick,
}) async {
  final s = S.of(context);
  final all = Agents.instance.accountsOf(worker.id, kind.id);
  final main = all.where((a) => a.main).firstOrNull;
  const add = '+';
  final got = await choose<String>(
    context,
    title: s.chatAccount,
    selected: chosen ?? main?.id,
    options: [
      for (final a in all)
        if (a.ready)
          Option(
            a.id,
            a.usage == null || limitsLine(s, a.usage!).isEmpty
                ? accountTitle(a)
                : '${accountTitle(a)} · ${limitsLine(s, a.usage!)}',
            icon: Icons.account_circle_outlined,
          ),
      Option(add, s.addAccount, icon: Icons.add),
    ],
  );
  if (got == null || !context.mounted) return;
  if (got == add) {
    await openNewAccount(context, worker: worker.id, agent: kind.id);
    return;
  }
  final a = all.where((a) => a.id == got).firstOrNull;
  onPick(a == null || a.main ? null : a.id);
}

/// Roles chosen in a sheet, with where they are made.
Future<void> _chooseRoles(
  BuildContext context, {
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) {
  final s = S.of(context);
  final roles = Agents.instance.roles;
  return _chooseMany(
    context,
    title: s.agentRoles,
    options: [for (final r in roles) Option(r.id, r.name)],
    chosen: chosen,
    onToggle: onToggle,
    more: (
      label: roles.isEmpty ? s.newRole : s.editRoles,
      icon: roles.isEmpty ? Icons.add : Icons.edit_outlined,
      onTap: () async {
        if (roles.isNotEmpty) return openRoles(context);
        final made = await openRole(context);
        if (made != null) onToggle(made);
      },
    ),
  );
}

String _rolesLine(S s, Set<String> chosen) => _namesOf(s, [
  for (final r in Agents.instance.roles)
    if (chosen.contains(r.id)) r.name,
]);

/// Plugins chosen in a sheet: [plugins] null is the agent's own choice,
/// made a set of its own as one is first changed.
Future<void> _choosePlugins(
  BuildContext context, {
  required AgentKind kind,
  required Set<String>? plugins,
  required ValueChanged<Set<String>> onChange,
}) {
  final chosen = {...plugins ?? kind.pluginsOn};
  return _chooseMany(
    context,
    title: S.of(context).chatPlugins,
    options: [for (final p in kind.plugins) Option(p, p.split('@').first)],
    chosen: chosen,
    onToggle: (p) {
      if (!chosen.remove(p)) chosen.add(p);
      onChange({...chosen});
    },
  );
}

String _pluginsLine(S s, AgentKind kind, Set<String>? plugins) => _namesOf(s, [
  for (final p in kind.plugins)
    if ((plugins ?? kind.pluginsOn).contains(p)) p.split('@').first,
]);

/// Skills chosen in a sheet; those [chosen] the worker no longer offers
/// are listed too, to be dropped.
Future<void> _chooseSkills(
  BuildContext context, {
  required AgentKind kind,
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) => _chooseMany(
  context,
  title: S.of(context).chatSkills,
  options: [
    for (final skill in {...kind.skills, ...chosen}) Option(skill, skill),
  ],
  chosen: chosen,
  onToggle: onToggle,
);
