import 'package:markdown/markdown.dart' as md;

final _inlineMarks = RegExp(r'[\\`*_~\[]');

/// Parses the transcript's inline Markdown and keeps ordinary line breaks.
List<md.Node> parseChatInline(String text) =>
    _inlineMarks.hasMatch(text) ? _inline.parseInline(text) : [md.Text(text)];

final _inline = md.Document(
  encodeHtml: false,
  withDefaultInlineSyntaxes: false,
  inlineSyntaxes: [
    md.EscapeSyntax(),
    md.CodeSyntax(),
    md.EmphasisSyntax.asterisk(),
    md.EmphasisSyntax.underscore(),
    md.DelimiterSyntax(
      r'~+',
      requiresDelimiterRun: true,
      allowIntraWord: true,
      startCharacter: '~'.codeUnitAt(0),
      tags: [md.DelimiterTag('del', 2)],
    ),
    _ChatLinkSyntax(),
  ],
);

/// Keep the worker's absolute path verbatim for Copy, including spaces.
class _ChatLinkSyntax extends md.InlineSyntax {
  _ChatLinkSyntax()
    : super(
        r'\[([^\]]+)\]\((?:<([^>]+)>|((?:[^()\s]|\([^()\s]*\))+))\)',
        startCharacter: '['.codeUnitAt(0),
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(
      md.Element.text('a', match[1]!)
        ..attributes['href'] = match[2] ?? match[3]!,
    );
    return true;
  }
}
