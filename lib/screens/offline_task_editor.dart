import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../widgets/desk.dart';
import '../widgets/form_actions.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show KeyboardRoom;
import '../widgets/screen_header.dart';
import 'chat_rows.dart';

/// Saving never needs a worker. Configuration is a separate, explicit step.
class OfflineTaskEditor extends StatefulWidget {
  final AgentTaskDraft draft;
  final ValueChanged<AgentTaskDraft> configure;

  const OfflineTaskEditor({
    super.key,
    required this.draft,
    required this.configure,
  });

  @override
  State<OfflineTaskEditor> createState() => _OfflineTaskEditorState();
}

class _OfflineTaskEditorState extends State<OfflineTaskEditor> {
  late final _message = TextEditingController(text: widget.draft.message);
  bool _busy = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _save({bool configure = false}) async {
    if (_busy || _message.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final draft = await Agents.instance.taskDrafts.save(
        widget.draft,
        _message.text,
      );
      if (!mounted) return;
      if (configure) {
        widget.configure(draft);
      } else {
        Navigator.of(context).pop();
      }
    } catch (_) {
      _failed();
    }
  }

  Future<void> _delete() async {
    final s = S.of(context);
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.deleteTaskQuestion),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.delete),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      await Agents.instance.taskDrafts.remove(widget.draft);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      _failed();
    }
  }

  void _failed() {
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(S.of(context).offlineTaskError)));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final dialog = ChatFormScaffold.inDialog(context);
    final saved = widget.draft.message.isNotEmpty;
    return ChatFormScaffold(
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.offlineTask,
                showBack: !dialog,
                actions: [
                  if (saved)
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: s.delete,
                      onPressed: _busy ? null : _delete,
                    ),
                  if (dialog) const CloseButton(),
                ],
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.symmetric(horizontal: 16 + gutter),
                  children: [
                    ChatPanelField(
                      controller: _message,
                      label: s.chatWhatToDo,
                      lines: 12,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      s.offlineTaskHint,
                      style: TextStyle(color: AppTheme.of(context).muted),
                    ),
                    if (saved) ...[
                      const SizedBox(height: 20),
                      ListenableBuilder(
                        listenable: _message,
                        builder: (context, _) => FilledButton.tonal(
                          onPressed: _busy || _message.text.trim().isEmpty
                              ? null
                              : () => _save(configure: true),
                          child: Text(s.setupTaskChat),
                        ),
                      ),
                    ],
                    const KeyboardRoom(),
                  ],
                ),
              ),
            ),
            ListenableBuilder(
              listenable: _message,
              builder: (context, _) => FormActions(
                onCancel: _busy ? null : () => Navigator.of(context).pop(),
                onSave: _busy || _message.text.trim().isEmpty ? null : _save,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
