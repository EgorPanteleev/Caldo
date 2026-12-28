import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/reach.dart' show Reach;
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_usage.dart';
import '../widgets/choice_sheet.dart';
import '../widgets/date_time_pickers.dart';
import '../widgets/settings_panel.dart';
import '../widgets/surface_places.dart';
import 'agent_catalog_screens.dart';

/// The dialog already paints a popup surface under its form.
class ChatFormScaffold extends StatelessWidget {
  final Widget body;

  const ChatFormScaffold({super.key, required this.body});

  static bool inDialog(BuildContext context) =>
      ModalRoute.of(context) is DialogRoute;

  @override
  Widget build(BuildContext context) => inDialog(context)
      ? Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false,
          body: body,
        )
      : AppScaffold(
          backgroundColor: AppTheme.of(context).bg,
          resizeToAvoidBottomInset: false,
          body: body,
        );
}

/// A chat's form and settings drawn as Settings is (asked 2026-12-01: "the
/// settings look awful"): panels of rows, each its name over what it is
/// set to, a tap opening a sheet to choose from — no walls of chips.
class ChatRowGroup extends StatelessWidget {
  final String? label;
  final List<Widget> children;
  final String? footnote;

  const ChatRowGroup({
    super.key,
    this.label,
    required this.children,
    this.footnote,
  });

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: label == null ? 12 : 20),
      child: SettingsPanel(
        label: label?.toUpperCase(),
        footnote: footnote,
        stretch: true,
        surfaceRadius: SettingsPanel.radius,
        children: children,
      ),
    );
  }
}

/// A row turned on and off where it is.
class ChatToggleRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const ChatToggleRow({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => SettingsRow.compact(
    icon: icon,
    title: title,
    value: hint,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    trailing: Switch(value: value, onChanged: onChanged),
  );
}

/// A field in a panel of its own, as the task form's name and notes.
class ChatPanelField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String? hint;
  final int lines;

  const ChatPanelField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.lines = 1,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: FieldSurface(
      child: TextField(
        controller: controller,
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
Future<void> chooseChatOptions(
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
String chatOptionNames(S s, Iterable<String> names) {
  final all = [
    for (final n in names)
      if (n.trim().isNotEmpty) n.trim(),
  ];
  return all.isEmpty ? s.none : all.join(', ');
}

/// The model's name as the sheet shows it.
String chatModelName(S s, AgentKind kind, String? model) {
  final id = model ?? kind.defaultModel;
  return kind.modelLabels[id] ?? id ?? s.chatDefault;
}

/// New chats and existing chats share the same picker. Only an explicit
/// choice of None clears the project.
Future<void> chooseChatProject(
  BuildContext context,
  String? selected,
  FutureOr<void> Function(AgentProject?) onPick,
) async {
  final s = S.of(context);
  const none = '';
  const edit = '+';
  final projects = Agents.instance.projects;
  final got = await choose<String>(
    context,
    title: s.chatProject,
    selected: selected ?? none,
    options: [
      Option(none, s.chatNoProject),
      for (final project in projects)
        Option(
          project.id,
          project.name.trim().isEmpty ? s.untitledProject : project.name.trim(),
        ),
      Option(
        edit,
        projects.isEmpty ? s.newProject : s.editProjects,
        icon: projects.isEmpty ? Icons.add : Icons.edit_outlined,
      ),
    ],
  );
  if (got == null || !context.mounted) return;
  if (got == edit) {
    return projects.isEmpty ? openProject(context) : openProjects(context);
  }
  await onPick(got == none ? null : projects.firstWhere((p) => p.id == got));
}

/// Effort chosen in a sheet: '' for the agent's default.
Future<void> chooseChatEffort(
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

Future<void> chooseChatPermission(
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
String chatAccountName(
  S s,
  AgentWorker worker,
  AgentKind kind,
  String? chosen,
) {
  final all = Agents.instance.accountsOf(worker.id, kind.id);
  final a =
      all.where((a) => a.id == chosen).firstOrNull ??
      all.where((a) => a.main).firstOrNull;
  return a == null ? s.chatDefault : accountTitle(a);
}

/// An account chosen among those signed in, each with its limits, or one
/// more added: null for the worker's own.
Future<void> chooseChatAccount(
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
            icon: AgentIcons.accounts,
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
Future<void> chooseChatRoles(
  BuildContext context, {
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) {
  final s = S.of(context);
  final roles = Agents.instance.roles;
  return chooseChatOptions(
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

String chatRolesLine(S s, Set<String> chosen) => chatOptionNames(s, [
  for (final r in Agents.instance.roles)
    if (chosen.contains(r.id)) r.name,
]);

/// Plugins chosen in a sheet: [plugins] null is the agent's own choice,
/// made a set of its own as one is first changed.
Future<void> chooseChatPlugins(
  BuildContext context, {
  required AgentKind kind,
  required Set<String>? plugins,
  required ValueChanged<Set<String>> onChange,
}) {
  final chosen = {...plugins ?? kind.pluginsOn};
  return chooseChatOptions(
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

String chatPluginsLine(S s, AgentKind kind, Set<String>? plugins) =>
    chatOptionNames(s, [
      for (final p in kind.plugins)
        if ((plugins ?? kind.pluginsOn).contains(p)) p.split('@').first,
    ]);

/// Skills chosen in a sheet; those [chosen] the worker no longer offers
/// are listed too, to be dropped.
Future<void> chooseChatSkills(
  BuildContext context, {
  required AgentKind kind,
  required Set<String> chosen,
  required ValueChanged<String> onToggle,
}) => chooseChatOptions(
  context,
  title: S.of(context).chatSkills,
  options: [
    for (final skill in {...kind.skills, ...chosen}) Option(skill, skill),
  ],
  chosen: chosen,
  onToggle: onToggle,
);
