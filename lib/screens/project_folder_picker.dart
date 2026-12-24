import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../l10n/strings.dart';
import '../models/project_sources.dart';
import '../theme/app_theme.dart';
import '../widgets/popups.dart';

typedef BrowseFolder =
    Future<FolderListing> Function(String source, String path);

class FolderStatus extends StatelessWidget {
  const FolderStatus(this.action, {super.key, required this.repository});

  final FolderAction action;
  final bool repository;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final (icon, label, colour) = switch (action) {
      FolderAction.existing => (
        Icons.check_circle_outline_rounded,
        repository ? s.reuseRepo : s.existingFolder,
        p.text.computeLuminance() > 0.5
            ? const Color(0xff72cfab)
            : const Color(0xff187450),
      ),
      FolderAction.clone => (
        Icons.cloud_download_outlined,
        s.willClone,
        p.text.computeLuminance() > 0.5
            ? const Color(0xff90bfff)
            : const Color(0xff255ca6),
      ),
      FolderAction.verify => (Icons.info_outline, s.folderVerify, p.muted),
      FolderAction.blocked => (Icons.info_outline, s.folderBlocked, p.muted),
      FolderAction.missing => (Icons.info_outline, s.folderMissing, p.muted),
    };
    return Row(
      children: [
        Icon(icon, size: 15, color: colour),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: colour,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class ProjectFolderPicker extends StatefulWidget {
  const ProjectFolderPicker({
    super.key,
    required this.folder,
    required this.current,
    required this.browse,
    this.reserved = const {},
  });

  final ProjectFolder folder;
  final FolderChoice current;
  final BrowseFolder browse;
  final Set<String> reserved;

  @override
  State<ProjectFolderPicker> createState() => _ProjectFolderPickerState();
}

class _ProjectFolderPickerState extends State<ProjectFolderPicker> {
  late final _path = TextEditingController(
    text: widget.current.path.isEmpty && widget.folder.canBrowse
        ? '~'
        : widget.current.path,
  );
  final _scroll = ScrollController();
  Timer? _timer;
  int _revision = 0;
  FolderListing? _listing;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _check(_path.text);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    _path.dispose();
    super.dispose();
  }

  void _open(String value) {
    FocusScope.of(context).unfocus();
    _scroll.jumpTo(0);
    _path.text = value;
    _check(value);
  }

  void _check(String value, {bool typing = false}) {
    _timer?.cancel();
    final revision = ++_revision;
    setState(() {
      _error = null;
      _listing = null;
    });
    final input = value.trim();
    if (!ProjectSources.legacy(input) || !widget.folder.canBrowse) return;
    Future<void> read() async {
      try {
        final listing = await widget.browse(widget.folder.source, input);
        if (mounted && revision == _revision) {
          setState(() => _listing = listing);
        }
      } catch (e) {
        if (mounted && revision == _revision) setState(() => _error = e);
      }
    }

    if (typing) {
      _timer = Timer(const Duration(milliseconds: 400), read);
    } else {
      read();
    }
  }

  @override
  Widget build(BuildContext context) {
    final folder = widget.folder;
    final s = S.of(context);
    final p = AppTheme.of(context);
    final listing = _listing;
    final input = _path.text.trim();
    final suggestions = {
      ...folder.checkouts,
      if (!folder.canBrowse || folder.checkouts.isEmpty) ?folder.target,
    }..remove(input);
    final checked = listing?.choice ?? folder.withoutBrowser(input);
    final choice =
        checked?.action == FolderAction.clone &&
            widget.reserved.contains(checked?.path)
        ? (path: checked!.path, action: FolderAction.blocked)
        : checked;
    final parent = listing?.parent;
    final valid = ProjectSources.legacy(input);
    final error = switch (_error) {
      TimeoutException() => s.contextNoAnswer,
      FormatException() => s.folderOld,
      StateError e => e.message,
      final Object e => '$e',
      null => null,
    };
    return asPopup(
      context,
      Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 440,
          height: 510,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  children: [
                    Text(
                      folder.name,
                      style: TextStyle(
                        color: p.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _path,
                      minLines: 1,
                      maxLines: 3,
                      autocorrect: false,
                      enableSuggestions: false,
                      style: TextStyle(color: p.text, fontSize: 14),
                      decoration: InputDecoration(
                        labelText: s.chatFolder,
                        floatingLabelBehavior: FloatingLabelBehavior.never,
                        hintText: '~/dev/src/…',
                        suffixIcon: !folder.canBrowse
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.refresh_rounded),
                                onPressed: () => _check(input),
                                tooltip: MaterialLocalizations.of(
                                  context,
                                ).refreshIndicatorSemanticLabel,
                              ),
                      ),
                      textInputAction: TextInputAction.done,
                      onChanged: (v) => _check(v, typing: true),
                      onSubmitted: _open,
                    ),
                    const SizedBox(height: 10),
                    if (!folder.canBrowse)
                      Text(s.folderOld, style: TextStyle(color: p.muted)),
                    if (error != null || !valid)
                      Text(
                        error ?? s.folderPathHint,
                        style: TextStyle(color: p.muted),
                      )
                    else if (choice != null)
                      FolderStatus(
                        choice.action,
                        repository: folder.target != null,
                      )
                    else
                      Text(s.folderChecking, style: TextStyle(color: p.muted)),
                    const SizedBox(height: 10),
                    for (final value in suggestions)
                      _item(value, value, Icons.bookmark_border_rounded),
                    if (parent != null &&
                        parent != choice?.path &&
                        !suggestions.contains(parent))
                      _item(parent, parent, Icons.arrow_upward_rounded),
                    if (listing?.suggested case final child?
                        when !suggestions.contains(child))
                      _item(
                        path.posix.basename(child),
                        child,
                        Icons.create_new_folder_outlined,
                      ),
                    if (listing != null)
                      for (final child in listing.children.map(
                        (name) => path.posix.join(listing.choice.path, name),
                      ))
                        if (!suggestions.contains(child))
                          _item(
                            path.posix.basename(child),
                            child,
                            Icons.folder_outlined,
                          ),
                    if (listing?.more == true) Text(s.folderMore),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 10,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(s.cancel),
                    ),
                    FilledButton(
                      onPressed: choice != null && choice.action.allowed
                          ? () => Navigator.pop(context, choice)
                          : null,
                      child: Text(s.select),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(String label, String value, IconData icon) {
    final p = AppTheme.of(context);
    return ListTile(
      leading: Icon(icon, color: p.muted, size: 22),
      title: Text(label, style: TextStyle(color: p.text, fontSize: 14)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      minLeadingWidth: 22,
      horizontalTitleGap: 10,
      trailing: Icon(Icons.chevron_right, color: p.muted, size: 18),
      onTap: () => _open(value),
    );
  }
}
