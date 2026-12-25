import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../presentation/transcript_layout.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart' show Surface;
import 'markdown_text.dart';
import 'surface_box.dart';

/// Use the same summary for the bubble, clipboard and quoted reply.
/// Tool output and thinking stay inside the expanded view.
class ToolSummary {
  final String count;
  final String names;
  final bool failed;

  String get text => '$count · $names';

  const ToolSummary._(this.count, this.names, this.failed);

  factory ToolSummary(S s, TranscriptRun run) {
    final counts = <String, int>{};
    var total = 0;
    var failed = false;
    for (final item in run.items) {
      if (item.kind != 'tool') continue;
      total++;
      failed |= item.body['failed'] == true;
      final name = '${item.body['name']}';
      counts[name] = (counts[name] ?? 0) + 1;
    }
    final names = [
      for (final MapEntry(key: name, value: n) in counts.entries)
        n > 1 ? '$name ×$n' : name,
    ].join(' · ');
    return ToolSummary._(
      run.running ? s.chatRunningTools(total) : s.chatRanTools(total),
      names,
      failed,
    );
  }
}

class ChatThinkingRow extends StatelessWidget {
  final String text;
  final bool open;
  final VoidCallback onTap;

  const ChatThinkingRow({
    super.key,
    required this.text,
    required this.open,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Line(
          icon: Icons.psychology_outlined,
          name: S.of(context).chatThinking,
          line: open ? '' : text.split('\n').first,
          onTap: onTap,
          open: open,
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 4, 0, 2),
            child: Text(
              text,
              style: TextStyle(
                color: p.muted,
                fontSize: 13.5,
                height: 1.4,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ],
    );
  }
}

/// A tool the agent used: its name and what it was asked to do on one
/// line, a mark for how it went, and under it, opened, the whole of it and
/// what came back.
class ChatToolRow extends StatelessWidget {
  final String name;
  final String line;
  final String detail;
  final String output;
  final bool done;
  final bool failed;
  final bool open;
  final ValueChanged<BuildContext> onTap;

  /// Under one auto mode refused: let it be done from now on.
  final VoidCallback? onAllow;

  const ChatToolRow({
    super.key,
    required this.name,
    required this.line,
    required this.detail,
    required this.output,
    required this.done,
    required this.failed,
    required this.open,
    required this.onTap,
    this.onAllow,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Line(
          icon: _iconOf(name),
          name: name,
          line: line,
          onTap: detail.isEmpty && output.isEmpty ? null : () => onTap(context),
          open: open,
          trailing: !done
              ? SizedBox.square(
                  dimension: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: p.muted,
                  ),
                )
              : failed
              ? Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: AppColors.danger,
                )
              : null,
        ),
        if (onAllow != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 22, top: 2),
              child: TextButton.icon(
                onPressed: onAllow,
                style: TextButton.styleFrom(
                  foregroundColor: p.text,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: Icon(
                  Icons.verified_user_outlined,
                  size: 15,
                  color: p.muted,
                ),
                label: Text(S.of(context).allowCommand),
              ),
            ),
          ),
        if (open && (detail.isNotEmpty || output.isNotEmpty))
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 6, 0, 2),
            child: SurfaceBox(
              surface: Surface.chatCards,
              radius: BorderRadius.circular(8),
              colour: p.panel,
              child: Container(
                constraints: const BoxConstraints(maxHeight: 320),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Text(
                      [
                        if (detail.isNotEmpty) detail,
                        if (output.isNotEmpty) output,
                      ].join('\n\n'),
                      style: TextStyle(
                        fontFamily: MarkdownText.mono,
                        fontSize: 11.5,
                        height: 1.4,
                        color: failed ? AppColors.danger : p.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  static IconData _iconOf(String name) => switch (name) {
    'Bash' || 'Shell' => Icons.terminal_rounded,
    'Read' => Icons.description_outlined,
    'Write' || 'Edit' || 'NotebookEdit' => Icons.edit_outlined,
    'Glob' || 'Grep' => Icons.search_rounded,
    'WebFetch' || 'WebSearch' || 'Search' => Icons.public_rounded,
    'Task' || 'Agent' => Icons.call_split_rounded,
    'TodoWrite' => Icons.checklist_rounded,
    'Skill' => Icons.auto_awesome_outlined,
    _ => Icons.build_outlined,
  };
}

/// One line of work: an icon, a name, what it was about, cut to the width.
class _Line extends StatelessWidget {
  final IconData icon;
  final String name;
  final String line;
  final VoidCallback? onTap;
  final bool open;
  final Widget? trailing;

  const _Line({
    required this.icon,
    required this.name,
    required this.line,
    required this.onTap,
    required this.open,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final label = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: p.muted,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
    Widget row(Widget label) => Row(
      children: [
        Icon(icon, size: 16, color: p.faint),
        const SizedBox(width: 10),
        label,
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            line,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: p.faint,
              fontSize: 12,
              fontFamily: MarkdownText.mono,
            ),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        if (onTap != null)
          Icon(
            open
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: p.faint,
          ),
      ],
    );
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: LayoutBuilder(
          builder: (_, box) => row(
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
              child: label,
            ),
          ),
        ),
      ),
    );
  }
}
