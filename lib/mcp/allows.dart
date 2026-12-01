/// What the user allows Claude to do without asking (`agent_allows`):
/// Claude Code's own allow rules, given to every Claude chat as it starts
/// (`claudeChoices`). Most are written from a command Claude's auto mode
/// refused: its classifier asks nobody, so the chat could only stop and
/// say so, and the user had to edit settings.json by hand. Now that a
/// chat's permissions are Caldo's own (`Reach`), they spare a chat set to
/// Ask a question; in its box or with the whole computer it asks none.
library;

/// Whether a tool's item (`chat_items` body) is one Claude's auto mode
/// refused, which an allow rule would have let through.
bool refusedByAuto(Map body) =>
    body['failed'] == true &&
    '${body['output'] ?? ''}'.contains(
      'denied by the Claude Code auto mode classifier',
    );

/// The rule offered for allowing [tool] used on [line] (`toolLine`): for a
/// command, its program and the words naming what it does, then anything
/// (`Bash(gh pr merge *)`), so the next pull request's number is allowed
/// too; for a file, that file; for a page, its site. Only offered — the
/// user edits it before it is kept.
String allowRuleOf(String tool, String line) {
  final what = line.trim();
  switch (tool) {
    case 'Bash' when what.isNotEmpty:
      // Of `cd there && gh pr merge 1`, the part that does something: a
      // rule is matched against each part, and moving about needs none.
      final parts = what
          .split(RegExp(r'&&|\|\||;|\|'))
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty);
      final part =
          parts
              .where(
                (p) => !RegExp(
                  r'^(cd|export|pushd|popd)\b|^[A-Za-z_]+=',
                ).hasMatch(p),
              )
              .firstOrNull ??
          parts.firstOrNull ??
          what;
      final words = <String>[];
      for (final word in part.split(RegExp(r'\s+'))) {
        if (words.length == 3 ||
            word.startsWith('-') ||
            RegExp(r'^\d+$').hasMatch(word) ||
            !RegExp(r'^[\w./:@+-]+$').hasMatch(word)) {
          break;
        }
        words.add(word);
      }
      return words.isEmpty ? 'Bash($part)' : 'Bash(${words.join(' ')} *)';
    case 'Read' || 'Edit' || 'Write' || 'NotebookEdit' when what.isNotEmpty:
      // Claude reads `//` as from the root, `/` as from the project.
      return '$tool(${what.startsWith('/') ? '/$what' : what})';
    case 'WebFetch' when Uri.tryParse(what)?.host.isNotEmpty == true:
      return 'WebFetch(domain:${Uri.parse(what).host})';
    default:
      return tool;
  }
}
