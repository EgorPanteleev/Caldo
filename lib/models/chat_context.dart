import 'package:meta/meta.dart';

/// The shared project words embedded in a chat snapshot at creation or start.
({String name, String instructions, List<Map<String, String>> sections})
projectContextParts({
  required String name,
  required String instructions,
  required String info,
}) {
  final label = name.trim();
  final words = info.trim();
  return (
    name: label,
    instructions: instructions.trim(),
    sections: [
      if (words.isNotEmpty) {'name': label, 'body': words},
    ],
  );
}

/// What a chat is told it knows, as kept in Caldo, in place of the
/// CLAUDE.md and memory files Claude would read on its own (kept from it by
/// `quietEnv`; Codex reads no CLAUDE.md). Two of each (asked 2026-11-27:
/// "one where agents writing, second where im writing my own
/// instructions"): its [project]'s (`{name, instructions, context: [{name,
/// body}]}`, as the worker read it at the start) instructions, the user's,
/// and info, kept by its chats; the instructions and notes of the chats it
/// is part of ([parents], `[{id, title, context, notes}]`, outermost first:
/// a subchat has all its parent has); then its [own] instructions and its
/// [notes], which its agent keeps. Null if there is none of it.
String? contextText(
  Object? project,
  Object? parents,
  Object? own, [
  Object? notes,
]) {
  String attr(String s) => s.replaceAll('"', "'");
  String tag(String name, String attrs, String words) =>
      '<$name$attrs>\n$words\n</$name>';
  final parts = <String>[];
  if (project is Map) {
    final name = '${project['name'] ?? ''}'.trim();
    final named = name.isEmpty ? '' : ' project="${attr(name)}"';
    final told = '${project['instructions'] ?? ''}'.trim();
    if (told.isNotEmpty) parts.add(tag('project-instructions', named, told));
    final words = [
      for (final c in project['context'] as List? ?? const [])
        if (c case {'body': final String body} when body.trim().isNotEmpty)
          body.trim(),
    ].join('\n\n');
    if (name.isNotEmpty || words.isNotEmpty) {
      parts.add(
        words.isEmpty
            ? '<project-info$named/>'
            : tag('project-info', named, words),
      );
    }
  }
  for (final p in parents is List ? parents : const []) {
    if (p is! Map) continue;
    final id = '${p['id'] ?? ''}';
    final short = id.length < 8 ? id : id.substring(0, 8);
    final title = '${p['title'] ?? ''}'.trim();
    final at =
        ' chat="$short"${title.isEmpty ? '' : ' title="${attr(title)}"'}';
    final words = '${p['context'] ?? ''}'.trim();
    if (words.isNotEmpty) parts.add(tag('parent-instructions', at, words));
    final kept = '${p['notes'] ?? ''}'.trim();
    if (kept.isNotEmpty) parts.add(tag('parent-notes', at, kept));
  }
  final mine = own is String ? own.trim() : '';
  if (mine.isNotEmpty) parts.add(tag('own-instructions', '', mine));
  final kept = notes is String ? notes.trim() : '';
  if (kept.isNotEmpty) parts.add(tag('own-notes', '', kept));
  if (parts.isEmpty) return null;
  final file = project is Map && project['file'] is String
      ? project['file'] as String
      : null;
  final change = file == null
      ? "change it with Caldo's update_project_info tool (project_info "
            'reads it as it is now)'
      : 'edit its file, $file (it is saved to Caldo within seconds and '
            "reaches every chat), or use Caldo's update_project_info tool; "
            'read the file first, as it may have changed since this session '
            'began';
  return [
    "This session's context, as kept in Caldo. It stands in for CLAUDE.md "
        'files and memory, which are not read here. The instructions are '
        "the user's own words: follow them, and never change them (you "
        'have no way to). The info and notes are kept by agents. '
        "project-instructions and project-info are the project's, shared "
        'by every chat in it: when your work changes something project-info '
        'says, or it lacks something every chat there should know, $change. '
        'Never write a CLAUDE.md or AGENTS.md for it. parent-instructions '
        'and parent-notes are those of the chats this one is part of, '
        "outermost first. own-instructions are this chat's alone; "
        "own-notes are this chat's notes to itself, which it reads again "
        'after a restart or a cleared context: keep in them what it must '
        "not forget of its work, with Caldo's update_chat_notes tool "
        '(chat_notes reads them).',
    ...parts,
  ].join('\n\n');
}

/// About how many tokens [text] costs Claude or Codex: a token to four
/// Latin letters, digits or marks, one to two of any other letters
/// (Cyrillic costs about twice as much). A guide, not a count: neither
/// tokenizer can be run here.
int roughTokens(String text) {
  var latin = 0;
  var other = 0;
  for (final r in text.runes) {
    r < 0x80 ? latin++ : other++;
  }
  return (latin / 4 + other / 2).round();
}

/// A start context ([contextText]) past this is suggested to be shortened
/// (asked 2026-11-29: "the app should suggest me to brief it if it's too
/// big"): every turn reads it whole, and the more there is, the less of
/// it the agent heeds.
const bigContext = 8000;

/// How big a project's info is (asked 2026-11-29: "how many lines in
/// file, so it's so big we can brief it"): every chat in the project is
/// told it whole at each start, so its size is taken from every chat's
/// context. Tokens as the chat's start context counts them
/// ([roughTokens]).
@immutable
class InfoSize {
  final int lines;
  final int tokens;

  const InfoSize(this.lines, this.tokens);

  factory InfoSize.of(String text) {
    final words = text.trim();
    if (words.isEmpty) return const InfoSize(0, 0);
    return InfoSize('\n'.allMatches(words).length + 1, roughTokens(words));
  }

  /// Past either, the app suggests briefing it: half of [bigContext], as
  /// the info is one part of what a chat is told.
  static const longLines = 250;
  static const longTokens = bigContext ~/ 2;

  bool get isEmpty => lines == 0;
  bool get long => lines > longLines || tokens > longTokens;
}
