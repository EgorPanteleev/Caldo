import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../presentation/tool_edit.dart';
import '../theme/app_theme.dart';
import 'markdown_text.dart';
import 'popups.dart';

Color _ink(BuildContext context, String sign) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (sign) {
    '+' => dark ? const Color(0xff89e89f) : const Color(0xff126433),
    '-' => dark ? const Color(0xffff9a9f) : const Color(0xffa51e2d),
    _ => AppTheme.of(context).muted,
  };
}

class ChatChangeCount extends StatelessWidget {
  final LineChanges changes;

  const ChatChangeCount(this.changes, {super.key});

  @override
  Widget build(BuildContext context) {
    Widget count(String sign, int value) => Text(
      '$sign$value',
      style: TextStyle(
        color: _ink(context, sign),
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (changes.added > 0) count('+', changes.added),
            if (changes.added > 0 && changes.removed > 0)
              const SizedBox(width: 8),
            if (changes.removed > 0) count('-', changes.removed),
          ],
        ),
      ),
    );
  }
}

class ChatChangesButton extends StatelessWidget {
  final List<ToolEdit> edits;

  const ChatChangesButton(this.edits, {super.key});

  @override
  Widget build(BuildContext context) {
    final count = LineChanges.total(edits);
    return SelectionContainer.disabled(
      child: TextButton(
        onPressed: () => showChatChanges(context, edits),
        style: TextButton.styleFrom(
          foregroundColor: AppTheme.of(context).text,
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Icon(Icons.difference_outlined, size: 18),
            Text(S.of(context).chatChanges),
            if (!count.empty) ChatChangeCount(count),
            const Icon(Icons.chevron_right_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}

/// Keep successive edits of the same file in order. Each patch has its
/// own line numbers and may have been clipped by the worker.
Future<void> showChatChanges(BuildContext context, List<ToolEdit> edits) =>
    showAppDialog<void>(
      context: context,
      builder: (context) => Dialog(
        constraints: const BoxConstraints(maxWidth: 840, maxHeight: 760),
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      S.of(context).chatChanges,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 20),
                itemCount: edits.length,
                itemBuilder: (context, index) {
                  final edit = edits[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            Text(
                              edit.path,
                              style: const TextStyle(
                                fontFamily: MarkdownText.mono,
                                fontSize: 13,
                              ),
                            ),
                            if (!edit.changes.empty)
                              ChatChangeCount(edit.changes),
                          ],
                        ),
                      ),
                      if (edit.patch.isNotEmpty) ChatDiff(edit),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );

/// One horizontal scroll offset across the hunk, including unchanged lines.
class ChatDiff extends StatelessWidget {
  final ToolEdit edit;

  const ChatDiff(this.edit, {super.key});

  @override
  Widget build(BuildContext context) {
    final lines = edit.lines;
    final digits = lines.fold<int>(0, (n, line) {
      final width = line.number?.toString().length ?? 0;
      return width > n ? width : n;
    });
    final p = AppTheme.of(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(
        builder: (_, box) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth),
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line in lines)
                    Container(
                      color: switch (line.sign) {
                        '+' => const Color(0x2434bf68),
                        '-' => const Color(0x24ee535b),
                        _ => null,
                      },
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 2,
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            if (digits > 0)
                              TextSpan(
                                text:
                                    "${(line.number?.toString() ?? '').padLeft(digits)}  ",
                                style: TextStyle(color: p.muted),
                              ),
                            TextSpan(
                              text: "${line.sign.padRight(1)}  ${line.text}",
                            ),
                          ],
                        ),
                        softWrap: false,
                        style: TextStyle(
                          color: _ink(context, line.sign),
                          fontFamily: MarkdownText.mono,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
