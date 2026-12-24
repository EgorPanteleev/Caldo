import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/project_sources.dart';
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../widgets/popups.dart';
import 'project_folder_picker.dart';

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
            browse: (source, path) => Agents.instance.browseProjectFolder(
              worker.id,
              project,
              source,
              path,
            ),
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
    required this.browse,
    this.onRemote,
  });
  final String title;
  final BrowseFolder browse;
  final List<ProjectFolder> folders;
  final Future<void> Function(Map<String, Object?> choices) save;
  final void Function(String, String)? onRemote;

  @override
  State<ProjectFolderDialog> createState() => _ProjectFolderDialogState();
}

class _ProjectFolderDialogState extends State<ProjectFolderDialog> {
  late final _choices = {for (final f in widget.folders) f: f.initial};
  final _failure = GlobalKey();
  bool _saving = false;
  String? _error;

  Future<void> _pick(ProjectFolder folder) async {
    final choice = await showAppDialog<FolderChoice>(
      context: context,
      builder: (_) => ProjectFolderPicker(
        folder: folder,
        current: _choices[folder]!,
        reserved: {
          for (final other in _choices.entries)
            if (other.key != folder && other.value.action == FolderAction.clone)
              other.value.path,
        },
        browse: widget.browse,
      ),
    );
    if (!mounted || choice == null) return;
    setState(() {
      _error = null;
      _choices[folder] = choice;
    });
  }

  Future<void> _save() async {
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      await widget.save({
        for (final entry in _choices.entries)
          entry.key.source: {
            'path': entry.value.path,
            'clone': entry.value.action == FolderAction.clone,
          },
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = switch (e) {
          TimeoutException() => S.of(context).contextNoAnswer,
          StateError() => e.message,
          _ => '$e',
        };
        _saving = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_failure.currentContext case final context?) {
          Scrollable.ensureVisible(context);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final enabled = !_saving && _choices.values.every((c) => c.action.allowed);
    return PopScope(
      canPop: !_saving,
      child: asPopup(
        context,
        Dialog(
          insetPadding: const EdgeInsets.all(16),
          child: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          s.projectFolders,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(
                              Icons.laptop_outlined,
                              size: 16,
                              color: p.muted,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                widget.title,
                                style: TextStyle(color: p.muted, fontSize: 14),
                              ),
                            ),
                          ],
                        ),
                        for (final f in widget.folders) ...[
                          const SizedBox(height: 20),
                          _FolderRow(
                            folder: f,
                            choice: _choices[f]!,
                            onTap: _saving ? null : () => _pick(f),
                          ),
                          if (widget.onRemote != null &&
                              f.remote != null &&
                              _choices[f]!.path == f.path)
                            TextButton.icon(
                              icon: const Icon(Icons.link),
                              label: Text('${s.useRemote} · ${f.remote}'),
                              onPressed: _saving
                                  ? null
                                  : () {
                                      widget.onRemote!(f.source, f.remote!);
                                      Navigator.pop(context, false);
                                    },
                            ),
                        ],
                        if (_error != null)
                          Padding(
                            key: _failure,
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              _error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_saving) const LinearProgressIndicator(),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: OverflowBar(
                    spacing: 10,
                    alignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context, false),
                        child: Text(s.cancel),
                      ),
                      FilledButton(
                        onPressed: enabled ? _save : null,
                        child: Text(s.save),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.folder,
    required this.choice,
    required this.onTap,
  });

  final ProjectFolder folder;
  final FolderChoice choice;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final empty = choice.path.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          folder.name,
          style: TextStyle(
            color: p.text,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (folder.owner.isNotEmpty)
          Text(folder.owner, style: TextStyle(color: p.muted, fontSize: 12.5)),
        const SizedBox(height: 8),
        Material(
          borderRadius: BorderRadius.circular(14),
          color: p.text.withValues(alpha: 0.065),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, color: p.muted, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          empty ? S.of(context).chooseFolder : choice.path,
                          style: TextStyle(color: p.text, fontSize: 14),
                        ),
                        if (!empty) ...[
                          const SizedBox(height: 4),
                          FolderStatus(
                            choice.action,
                            repository: folder.target != null,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right, color: p.muted, size: 20),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
