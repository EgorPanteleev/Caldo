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

  static final _backticks = RegExp(r'`+');

  (String, String) _markers(String words) {
    if (this != code) return (mark, mark);
    var length = 1;
    for (final run in _backticks.allMatches(words)) {
      if (run.end - run.start >= length) length = run.end - run.start + 1;
    }
    final delimiter = '`' * length;
    // CommonMark removes one padding space on either side. Both are needed
    // when an edge backtick would otherwise join the delimiter.
    return words.startsWith('`') || words.endsWith('`')
        ? ('$delimiter ', ' $delimiter')
        : (delimiter, delimiter);
  }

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
      final remove =
          this != code &&
          lines
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .every(_wraps);
      replacement = lines
          .map((line) {
            final words = line.trim();
            if (words.isEmpty) return line;
            final from = line.indexOf(words);
            final (open, close) = _markers(words);
            return line.replaceRange(
              from,
              from + words.length,
              remove
                  ? words.substring(length, words.length - length)
                  : '$open$words$close',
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

    final (open, close) = _markers(content);
    final openAt = start - open.length;
    final closeEnd = end + close.length;
    final wrapped =
        openAt >= 0 &&
        text.startsWith(open, openAt) &&
        text.startsWith(close, end) &&
        (this != code ||
            (openAt == 0 || text[openAt - 1] != '`') &&
                (closeEnd == text.length || text[closeEnd] != '`')) &&
        // A single star inside a bold pair adds italic instead.
        (this != italic ||
            !text.substring(0, start).endsWith('**') ||
            text.substring(0, start).endsWith('***'));
    final includesMarks = this != code && _wraps(content);
    final cursor = wrapped
        ? openAt
        : includesMarks
        ? start
        : start + open.length;
    if (wrapped) {
      start = openAt;
      end = closeEnd;
      replacement = content;
    } else if (includesMarks) {
      replacement = content.substring(length, content.length - length);
    } else {
      replacement = '$open$content$close';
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
