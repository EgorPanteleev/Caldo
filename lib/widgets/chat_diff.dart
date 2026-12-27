import 'package:flutter/material.dart';

import '../presentation/tool_edit.dart';
import '../theme/app_theme.dart';
import 'markdown_text.dart';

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
