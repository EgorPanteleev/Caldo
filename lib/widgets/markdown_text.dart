import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import '../l10n/strings.dart';
import '../services/agents.dart' show openPage;
import '../theme/app_theme.dart';
import '../theme/effects.dart' show Surface;
import '../utils/chat_markdown.dart';
import 'popups.dart' show Notice;
import 'surface_box.dart';

/// An agent's answer, written in Markdown, drawn as it reads: paragraphs,
/// headings, lists, quotes, code blocks set in the terminal's font, tables
/// kept in their columns, and inline code, bold, italic and links.
///
/// Small on purpose: it is parsed again for each piece of an answer as it
/// is written, a few times a second, so it does no more than agents write.
class MarkdownText extends StatelessWidget {
  final String text;
  final double size;

  /// Only a leading quote in a reply links back into the transcript.
  final ValueChanged<String>? onQuote;

  const MarkdownText(this.text, {super.key, this.size = 15, this.onQuote});

  static const mono = 'JetBrains Mono';

  static bool hasBlockFormatting(String text) =>
      _parsedOf(text).any((block) => block is! _Para);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final blocks = _parsedOf(text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, b) in blocks.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : b.gapAbove(size)),
            child: i == 0 && b is _Quote && onQuote != null
                ? b.reply(context, p, size, onQuote!)
                : b.build(context, p, size),
          ),
      ],
    );
  }

  /// The answers last drawn, parsed. Every item of a chat on screen is
  /// built again whenever its feed changes — each new item, each piece of
  /// an answer being written — and parsing each finished answer afresh
  /// every time was most of what that cost.
  static final _parsed = <String, List<_Block>>{};

  static List<_Block> _parsedOf(String text) {
    final kept = _parsed.remove(text);
    final blocks = kept ?? _blocks(text);
    _parsed[text] = blocks;
    if (_parsed.length > 200) _parsed.remove(_parsed.keys.first);
    return blocks;
  }

  static List<_Block> _blocks(String text) {
    final out = <_Block>[];
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final para = <String>[];
    void endPara() {
      if (para.isEmpty) return;
      out.add(_Para(para.join('\n')));
      para.clear();
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trimLeft();
      final fence = RegExp(
        r'^(```+|~~~+)\s*([^`\s]*)[^`]*$',
      ).firstMatch(trimmed);
      if (fence != null) {
        endPara();
        final close = fence[1]!;
        final code = <String>[];
        for (i++; i < lines.length; i++) {
          final end = lines[i].trim();
          if (end.startsWith(close) &&
              end.codeUnits.every((c) => c == close.codeUnitAt(0))) {
            break;
          }
          code.add(lines[i]);
        }
        out.add(_Code(code.join('\n'), fence[2] ?? ''));
        continue;
      }
      if (trimmed.isEmpty) {
        endPara();
        continue;
      }
      final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (heading != null) {
        endPara();
        out.add(_Heading(heading[1]!.length, heading[2]!));
        continue;
      }
      if (RegExp(r'^([-*_])(\s*\1){2,}\s*$').hasMatch(trimmed)) {
        endPara();
        out.add(const _Rule());
        continue;
      }
      if (trimmed.startsWith('|') &&
          i + 1 < lines.length &&
          lines[i + 1].trimLeft().startsWith('|') &&
          _Table.divider.hasMatch(lines[i + 1].trim())) {
        endPara();
        final rows = <String>[];
        for (; i < lines.length && lines[i].trimLeft().startsWith('|'); i++) {
          rows.add(lines[i].trim());
        }
        i--;
        out.add(_Table(rows));
        continue;
      }
      if (trimmed.startsWith('>')) {
        endPara();
        final quoted = <String>[];
        for (; i < lines.length && lines[i].trimLeft().startsWith('>'); i++) {
          quoted.add(lines[i].trimLeft().replaceFirst(RegExp(r'^>\s?'), ''));
        }
        i--;
        out.add(_Quote(quoted.join('\n')));
        continue;
      }
      final item = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (item != null) {
        endPara();
        final indent = item[1]!.replaceAll('\t', '    ').length ~/ 2;
        final mark = item[2]!;
        out.add(
          _Item(
            mark.length == 1 ? '•' : mark.replaceAll(')', '.'),
            item[3]!,
            indent.clamp(0, 4),
          ),
        );
        continue;
      }
      // A line under a list item, indented, carries the item on.
      if (para.isEmpty &&
          out.isNotEmpty &&
          out.last is _Item &&
          line.startsWith('  ')) {
        final last = out.removeLast() as _Item;
        out.add(_Item(last.mark, '${last.text}\n$trimmed', last.indent));
        continue;
      }
      para.add(line);
    }
    endPara();
    return out;
  }
}

abstract class _Block {
  const _Block();
  Widget build(BuildContext context, AppPalette p, double size);
  double gapAbove(double size) => size * 0.6;
}

class _Para extends _Block {
  final String text;
  const _Para(this.text);

  @override
  Widget build(BuildContext context, AppPalette p, double size) =>
      MarkdownParagraph(
        text,
        TextStyle(color: p.text, fontSize: size, height: 1.4),
      );
}

class _Heading extends _Block {
  final int level;
  final String text;
  const _Heading(this.level, this.text);

  @override
  double gapAbove(double size) => size * 0.9;

  @override
  Widget build(BuildContext context, AppPalette p, double size) =>
      MarkdownParagraph(
        text,
        TextStyle(
          color: p.text,
          fontSize:
              size +
              (level == 1
                  ? 4
                  : level == 2
                  ? 2
                  : 0.5),
          fontWeight: FontWeight.w700,
          height: 1.3,
        ),
      );
}

class _Item extends _Block {
  final String mark;
  final String text;
  final int indent;
  const _Item(this.mark, this.text, this.indent);

  @override
  double gapAbove(double size) => size * 0.3;

  @override
  Widget build(BuildContext context, AppPalette p, double size) {
    final style = TextStyle(color: p.text, fontSize: size, height: 1.4);
    return Padding(
      padding: EdgeInsets.only(left: indent * size * 1.2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: size * (mark == '•' ? 1.1 : 1.6),
            child: Text(mark, style: style.copyWith(color: p.muted)),
          ),
          Expanded(child: MarkdownParagraph(text, style)),
        ],
      ),
    );
  }
}

class _Quote extends _Block {
  final String text;
  const _Quote(this.text);

  Widget reply(
    BuildContext context,
    AppPalette p,
    double size,
    ValueChanged<String> jump,
  ) {
    final accent = AppTheme.accentOf(context).color;
    return Semantics(
      button: true,
      label: S.of(context).chatJumpToOriginal,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => jump(text),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              border: BorderDirectional(
                start: BorderSide(color: accent, width: 3),
              ),
              borderRadius: BorderRadius.circular(7),
            ),
            // Links in the original remain reachable after jumping.
            child: IgnorePointer(
              child: MarkdownParagraph(
                text,
                TextStyle(color: p.text, fontSize: size, height: 1.4),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, AppPalette p, double size) => Container(
    padding: const EdgeInsets.only(left: 10),
    decoration: BoxDecoration(
      border: Border(left: BorderSide(color: p.border, width: 3)),
    ),
    child: MarkdownParagraph(
      text,
      TextStyle(color: p.muted, fontSize: size, height: 1.4),
    ),
  );
}

class _Rule extends _Block {
  const _Rule();

  @override
  Widget build(BuildContext context, AppPalette p, double size) =>
      Divider(height: size, thickness: 1, color: p.border);
}

/// A code block: its own lines kept, scrolled sideways rather than wrapped,
/// with a button that copies it whole, and the language it is in over it
/// when the fence names one, as a messenger's code blocks have.
class _Code extends _Block {
  final String code;
  final String language;
  const _Code(this.code, this.language);

  @override
  Widget build(BuildContext context, AppPalette p, double size) => SurfaceBox(
    surface: Surface.chatCards,
    radius: BorderRadius.circular(8),
    colour: p.panel,
    child: Stack(
      children: [
        if (language.isNotEmpty)
          Positioned(
            top: 9,
            left: 12,
            child: SelectionContainer.disabled(
              child: Text(
                language,
                style: TextStyle(
                  color: p.faint,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(12, language.isEmpty ? 10 : 32, 36, 10),
          child: Text(
            code,
            style: TextStyle(
              fontFamily: MarkdownText.mono,
              fontSize: size - 2.5,
              height: 1.45,
              color: p.text,
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: Icon(Icons.copy_rounded, color: p.faint),
            tooltip: MaterialLocalizations.of(context).copyButtonLabel,
            onPressed: () {
              HapticFeedback.selectionClick();
              Clipboard.setData(ClipboardData(text: code));
            },
          ),
        ),
      ],
    ),
  );
}

/// A table, its cells laid out in columns as wide as their widest, scrolled
/// sideways if the screen is narrower; the line under the head left out.
class _Table extends _Block {
  final List<String> rows;
  const _Table(this.rows);

  static final divider = RegExp(r'^\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?$');

  static List<String> _cells(String row) {
    var r = row.trim();
    if (r.startsWith('|')) r = r.substring(1);
    if (r.endsWith('|')) r = r.substring(0, r.length - 1);
    return r.split('|').map((c) => c.trim()).toList();
  }

  @override
  Widget build(BuildContext context, AppPalette p, double size) {
    final cells = [
      for (final r in rows)
        if (!RegExp(r'^\|?[\s:|-]+\|?$').hasMatch(r)) _cells(r),
    ];
    if (cells.isEmpty) return const SizedBox.shrink();
    final columns = cells.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    final style = TextStyle(color: p.text, fontSize: size - 1, height: 1.35);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder.all(color: p.border, width: 0.8),
        children: [
          for (final (i, r) in cells.indexed)
            TableRow(
              // The head row in the chat cards' colour: a table row
              // takes a colour, not their effects.
              decoration: i == 0
                  ? BoxDecoration(
                      color: SurfaceBox.drawnOf(
                        context,
                        Surface.chatCards,
                        colour: p.panel,
                      ).colour,
                    )
                  : null,
              children: [
                for (var c = 0; c < columns; c++)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: size * 18),
                      child: MarkdownParagraph(
                        c < r.length ? r[c] : '',
                        i == 0
                            ? style.copyWith(fontWeight: FontWeight.w600)
                            : style,
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// A paragraph that can share its shaped text with the bubble's stamp layout.
class MarkdownParagraph extends StatefulWidget {
  final String text;
  final TextStyle style;
  final Widget Function(Text)? builder;

  const MarkdownParagraph(this.text, this.style, {super.key, this.builder});

  @override
  State<MarkdownParagraph> createState() => _MarkdownParagraphState();
}

class _MarkdownParagraphState extends State<MarkdownParagraph> {
  final _taps = <String, TapGestureRecognizer>{};
  late var _nodes = _nodesOf(widget.text);

  // A fling back through a long answer remounts paragraphs. Keep only the
  // parsed markup here. Links and their recognizers belong to this state.
  static final _recent = <String, List<md.Node>>{};

  static List<md.Node> _nodesOf(String text) {
    if (text.length > 4096) return parseChatInline(text);
    final nodes = _recent.remove(text) ?? parseChatInline(text);
    if (nodes.any((node) => node is md.Element)) {
      _recent[text] = nodes;
      if (_recent.length > 128) _recent.remove(_recent.keys.first);
    }
    return nodes;
  }

  void _disposeTaps() {
    for (final tap in _taps.values) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void didUpdateWidget(covariant MarkdownParagraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      _nodes = _nodesOf(widget.text);
      _disposeTaps();
    }
  }

  @override
  void dispose() {
    _disposeTaps();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final message = _nodes.length == 1 && _nodes.single is md.Text
        ? Text(_nodes.single.textContent, style: widget.style)
        : Text.rich(
            TextSpan(children: [for (final node in _nodes) _span(node, p)]),
            style: widget.style,
          );
    return widget.builder?.call(message) ?? message;
  }

  Future<void> _follow(String target, {required bool web}) async {
    if (web && await openPage(target)) return;
    await Clipboard.setData(ClipboardData(text: target));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      Notice(S.of(context).chatLinkCopied, icon: Icons.link_rounded),
    );
  }

  TextSpan _link(String label, String target) {
    final uri = Uri.tryParse(target);
    final web =
        uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
    // An absolute path in a reply may refer to a different computer.
    final path = target.startsWith('/') && !target.startsWith('//');
    if (!web && !path) return TextSpan(text: label);
    return TextSpan(
      text: label,
      style: const TextStyle(decoration: TextDecoration.underline),
      mouseCursor: SystemMouseCursors.click,
      recognizer: _taps.putIfAbsent(
        target,
        () => TapGestureRecognizer()..onTap = () => _follow(target, web: web),
      ),
    );
  }

  TextSpan _span(md.Node node, AppPalette p) => switch (node) {
    md.Element(tag: 'a', :final attributes) => _link(
      node.textContent,
      attributes['href']!,
    ),
    md.Element(tag: 'code') => TextSpan(
      text: node.textContent,
      style: TextStyle(
        fontFamily: MarkdownText.mono,
        fontSize: (widget.style.fontSize ?? 15) - 1.5,
        backgroundColor: p.panelHi,
      ),
    ),
    md.Element(:final tag, children: final children?) => TextSpan(
      style: switch (tag) {
        'strong' => const TextStyle(fontWeight: FontWeight.w700),
        'em' => const TextStyle(fontStyle: FontStyle.italic),
        'del' => const TextStyle(decoration: TextDecoration.lineThrough),
        _ => null,
      },
      children: [for (final child in children) _span(child, p)],
    ),
    _ => TextSpan(text: node.textContent),
  };
}
