import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';

enum ChatFormat {
  bold('**', LogicalKeyboardKey.keyB),
  italic('*', LogicalKeyboardKey.keyI),
  strike('~~'),
  code('`');

  const ChatFormat(this.mark, [this.key]);

  final String mark;
  final LogicalKeyboardKey? key;

  String label(S s) => switch (this) {
    bold => s.chatBold,
    italic => s.chatItalic,
    strike => s.chatStrike,
    code => s.chatCode,
  };

  bool _wraps(String text) =>
      text.length > mark.length * 2 &&
      text.startsWith(mark) &&
      text.endsWith(mark) &&
      // The middle marker in a triple run is the italic one.
      (this != italic || !text.startsWith('**') || text.startsWith('***'));

  void apply(TextEditingController controller) {
    final value = controller.value;
    final text = value.text;
    final selection = value.selection;
    if (!selection.isValid) return;
    var start = selection.start;
    var end = selection.end;
    final selected = text.substring(start, end);
    final leading = selected.length - selected.trimLeft().length;
    if (selected.isNotEmpty && leading == selected.length) return;
    start += leading;
    end -= selected.length - selected.trimRight().length;

    final content = text.substring(start, end);
    final lines = content.split('\n');
    final length = mark.length;
    String replacement;
    if (lines.length > 1) {
      final remove = lines
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .every(_wraps);
      replacement = lines
          .map((line) {
            final words = line.trim();
            if (words.isEmpty) return line;
            final from = line.indexOf(words);
            return line.replaceRange(
              from,
              from + words.length,
              remove
                  ? words.substring(length, words.length - length)
                  : '$mark$words$mark',
            );
          })
          .join('\n');
      controller.value = TextEditingValue(
        text: text.replaceRange(start, end, replacement),
        selection: TextSelection(
          baseOffset: start,
          extentOffset: start + replacement.length,
        ),
      );
      return;
    }

    final wrapped =
        start >= length &&
        text.startsWith(mark, start - length) &&
        text.startsWith(mark, end) &&
        // A single star inside a bold pair adds italic instead.
        (this != italic ||
            !text.substring(0, start).endsWith('**') ||
            text.substring(0, start).endsWith('***'));
    final includesMarks = _wraps(content);
    final cursor = wrapped
        ? start - length
        : includesMarks
        ? start
        : start + length;
    if (wrapped) {
      start -= length;
      end += length;
      replacement = content;
    } else if (includesMarks) {
      replacement = content.substring(length, content.length - length);
    } else {
      replacement = '$mark$content$mark';
    }
    final selectedLength = wrapped || includesMarks
        ? replacement.length
        : content.length;
    controller.value = TextEditingValue(
      text: text.replaceRange(start, end, replacement),
      selection: TextSelection(
        baseOffset: cursor,
        extentOffset: cursor + selectedLength,
      ),
    );
  }
}
