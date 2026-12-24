import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/project_sources.dart';
import '../services/agents.dart';
import '../widgets/popups.dart';
import 'agent_form_controls.dart';

/// The worker checks its own disk. The normal Create path can skip the
/// round trip once the worker has advertised this exact set of sources.
bool needsProjectSetup(AgentWorker worker, AgentProject project) =>
    project.sources.isNotEmpty &&
    !worker.configured(project) &&
    (worker.projectSources != null ||
        !project.sources.every(ProjectSources.legacy));

Future<bool> setupProjectFolders(
  BuildContext context,
  AgentWorker worker,
  AgentProject project, {
  bool creating = false,
  void Function(String, String)? onRemote,
}) async {
  final s = S.of(context);
  try {
    if (!worker.online) throw TimeoutException(s.contextNoAnswer);
    final folders = await Agents.instance.projectFolders(worker.id, project);
    if (!context.mounted) return false;
    if (creating && folders.every((f) => f.ready)) return true;
    return await showAppDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => ProjectFolderDialog(
            title: '${project.name} · ${worker.name}',
            folders: folders,
            onRemote: onRemote,
            save: (choices) async {
              final saved = await Agents.instance.projectFolders(
                worker.id,
                project,
                choices: choices,
              );
              if (!saved.every((f) => f.ready)) {
                throw StateError(s.chatSendFailed);
              }
            },
          ),
        ) ??
        false;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(switch (e) {
            TimeoutException() => s.contextNoAnswer,
            FormatException() => s.chatSettingsOld(worker.name),
            _ => '$e',
          }),
        ),
      );
    }
    return false;
  }
}

class ProjectFolderDialog extends StatefulWidget {
  const ProjectFolderDialog({
    super.key,
    required this.title,
    required this.folders,
    required this.save,
    this.onRemote,
  });
  final String title;
  final List<ProjectFolder> folders;
  final Future<void> Function(Map<String, Object?> choices) save;
  final void Function(String, String)? onRemote;

  @override
  State<ProjectFolderDialog> createState() => _ProjectFolderDialogState();
}

class _ProjectFolderDialogState extends State<ProjectFolderDialog> {
  late final _paths = {
    for (final f in widget.folders) f: TextEditingController(text: f.path),
  };
  final _clones = <ProjectFolder>{};
  final _existing = <ProjectFolder, String>{};
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _paths.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      await widget.save({
        for (final f in widget.folders)
          f.source: {
            'path': _paths[f]!.text.trim(),
            'clone': _clones.contains(f),
          },
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is TimeoutException ? S.of(context).contextNoAnswer : '$e';
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Text(widget.title),
        content: SizedBox(
          width: 420,
          child: IgnorePointer(
            ignoring: _saving,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final f in widget.folders) ...[
                  const SizedBox(height: 14),
                  Text(
                    ProjectSources.label(f.source),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (f.target != null) ...[
                    const SizedBox(height: 8),
                    AgentFormChoices(
                      children: [
                        AgentFormChoice(
                          label: s.useCheckout,
                          selected: !_clones.contains(f),
                          onTap: () => setState(() {
                            if (_clones.remove(f)) {
                              _paths[f]!.text = _existing[f] ?? f.path;
                            }
                          }),
                        ),
                        AgentFormChoice(
                          label: s.cloneRepo,
                          selected: _clones.contains(f),
                          onTap: () => setState(() {
                            if (_clones.add(f)) {
                              _existing[f] = _paths[f]!.text;
                              _paths[f]!.text = f.target!;
                            }
                          }),
                        ),
                      ],
                    ),
                  ],
                  TextField(
                    controller: _paths[f],
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: s.chatFolder,
                      hintText: '~/dev/src/…',
                    ),
                  ),
                  if (!_clones.contains(f) && f.matches.length > 1)
                    for (final match in f.matches)
                      TextButton(
                        onPressed: () =>
                            setState(() => _paths[f]!.text = match),
                        child: Text(match),
                      ),
                  if (widget.onRemote != null && f.remote != null)
                    TextButton.icon(
                      icon: const Icon(Icons.link),
                      label: Text('${s.useRemote} · ${f.remote}'),
                      onPressed: () {
                        widget.onRemote!(f.source, f.remote!);
                        Navigator.pop(context, false);
                      },
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_saving) const LinearProgressIndicator(),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed:
                _saving || _paths.values.any((c) => c.text.trim().isEmpty)
                ? null
                : _save,
            child: Text(_clones.isEmpty ? s.save : s.cloneRepo),
          ),
        ],
      ),
    );
  }
}
