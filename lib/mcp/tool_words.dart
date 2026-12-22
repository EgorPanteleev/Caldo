import 'dart:convert';

/// A tool's output is cut to this: the chat shows what it did, the agent
/// has the rest.
const clipAt = 4000;

String clip(String text, [int at = clipAt]) =>
    text.length <= at ? text : '${text.substring(0, at)}\n…';

/// One line for what a tool is asked to do: the command, the file, the
/// pattern.
String toolLine(String name, Map input) {
  String? of(String key) =>
      input[key] is String && (input[key] as String).trim().isNotEmpty
      ? (input[key] as String).trim().split('\n').first
      : null;
  final line = switch (name) {
    'Bash' => of('command'),
    'Read' ||
    'Write' ||
    'Edit' ||
    'NotebookEdit' => of('file_path') ?? of('notebook_path'),
    'Glob' || 'Grep' => of('pattern'),
    'WebFetch' => of('url'),
    'WebSearch' => of('query'),
    'Task' || 'Agent' => of('description'),
    'Skill' => of('skill'),
    // To another chat: what it was told, not the chat's id.
    'mcp__caldo__message_chat' => of('message'),
    'mcp__caldo__start_subchat' => of('title') ?? of('message'),
    _ => null,
  };
  return line ??
      input.values
          .whereType<String>()
          .map((s) => s.split('\n').first)
          .firstOrNull ??
      '';
}

/// What there is to see under that line, opened: the whole command, the
/// change, the questions.
String toolDetail(String name, Map input) {
  switch (name) {
    case 'Bash':
      final command = '${input['command'] ?? ''}';
      return command.contains('\n') ? command : '';
    case 'Edit':
      return clip(
        '- ${'${input['old_string'] ?? ''}'.replaceAll('\n', '\n- ')}\n'
        '+ ${'${input['new_string'] ?? ''}'.replaceAll('\n', '\n+ ')}',
        1500,
      );
    case 'Write':
      return clip('${input['content'] ?? ''}', 1500);
    case 'Read' || 'Glob' || 'Grep' || 'WebFetch' || 'WebSearch':
      return '';
  }
  final rest = {
    for (final MapEntry(:key, :value) in input.entries)
      if (value is! String || value.contains('\n') || value.length > 60)
        key: value,
  };
  return rest.isEmpty
      ? ''
      : clip(const JsonEncoder.withIndent('  ').convert(rest), 1500);
}

/// Text from a tool result, which may contain a list of content blocks.
String toolText(Object? content) {
  if (content is String) return content;
  if (content is List) {
    return [
      for (final part in content)
        if (part is Map && part['type'] == 'text') '${part['text']}',
    ].join('\n');
  }
  return content == null ? '' : '$content';
}
