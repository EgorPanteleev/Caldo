import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import '../l10n/strings.dart';
import '../utils/chat_markdown.dart';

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

  bool _wraps(String text) {
    if (text.length <= mark.length * 2 ||
        !text.startsWith(mark) ||
        !text.endsWith(mark) ||
        (this == italic && text.startsWith('**') && !text.startsWith('***'))) {
      return false;
    }
    final tag = switch (this) {
      bold => 'strong',
      italic => 'em',
      strike => 'del',
      code => 'code',
    };
    var node = parseChatInline(text).singleOrNull;
    while (node is md.Element) {
      if (node.tag == tag) return true;
      node = node.children?.singleOrNull;
    }
    return false;
  }

  String _escapeEdges(String words) {
    if (this == code) return words;
    final delimiter = mark[0];
    var trailing = _run(words, fromEnd: true);
    final runStart = words.length - trailing;
    var escapeStart = runStart;
    while (escapeStart > 0 && words[escapeStart - 1] == r'\') {
      escapeStart--;
    }
    final oddEscape = (runStart - escapeStart).isOdd;
    // Keep an existing escape for the first trailing mark. Double a lone
    // trailing backslash so it cannot escape the new closing marker.
    final escapeBackslash = trailing == 0 && oddEscape;
    if (trailing > 0 && oddEscape) trailing--;
    if (!words.startsWith(delimiter) && trailing == 0 && !escapeBackslash) {
      return words;
    }

    final nodes = parseChatInline(words);
    final first = nodes.first;
    final last = nodes.last;
    // Text nodes keep the literal marks. Emphasis nodes can share a run with
    // the new markers, as they do when bold wraps an existing italic phrase.
    final leading = first is md.Text
        ? min(_run(words), _run(first.textContent))
        : 0;
    trailing = last is md.Text
        ? min(trailing, _run(last.textContent, fromEnd: true))
        : 0;
    final middleEnd = max(leading, words.length - trailing);
    final escaped = '\\$delimiter';
    return escaped * leading +
        words.substring(leading, middleEnd) +
        escaped * (words.length - middleEnd) +
        (escapeBackslash ? r'\' : '');
  }

  int _run(String words, {bool fromEnd = false}) {
    final delimiter = mark.codeUnitAt(0);
    var length = 0;
    while (length < words.length &&
        words.codeUnitAt(fromEnd ? words.length - length - 1 : length) ==
            delimiter) {
      length++;
    }
    return length;
  }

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
                  : '$open${_escapeEdges(words)}$close',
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
      replacement = '$open${_escapeEdges(content)}$close';
    }
    final selectedLength = wrapped || includesMarks
        ? replacement.length
        : replacement.length - open.length - close.length;
    controller.value = TextEditingValue(
      text: text.replaceRange(start, end, replacement),
      selection: TextSelection(
        baseOffset: cursor,
        extentOffset: cursor + selectedLength,
      ),
    );
  }
}
