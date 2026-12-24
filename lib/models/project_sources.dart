import 'dart:convert';

import 'agent_catalog.dart';

/// The shared project stores URLs and logical folder names. Paths from
/// older projects remain editable until their owner replaces them.
class ProjectSources {
  static String label(String source) =>
      source.startsWith('folder:') ? source.substring(7) : source;

  static bool legacy(String source) =>
      source.startsWith('/') || source.startsWith('~/') || source == '~';

  static final _remote = RegExp(
    r'^(?:(?:https://|ssh://(?:git@)?)[a-zA-Z0-9][\w.-]*(?::\d+)?/|git@[a-zA-Z0-9][\w.-]*:)[\w.~-]+(?:/[\w.~-]+)*/?$',
  );

  static List<String>? parse(String input, {List<String> previous = const []}) {
    final result = <String>{};
    for (final line in input.split('\n')) {
      final s = line.trim();
      if (s.isEmpty) continue;
      if (legacy(s) && previous.contains(s)) {
        result.add(s);
      } else if (_remote.hasMatch(s) &&
          !s.split('/').any((part) => {'.', '..', '.git'}.contains(part))) {
        result.add(s);
      } else if (!s.contains(RegExp(r'[/@:\\~\x00-\x1f]'))) {
        result.add('folder:$s');
      } else {
        return null;
      }
    }
    return result.toList();
  }

  static List<String> of(AgentProject project) => {
    for (final s in project.sources)
      if (s.trim().isNotEmpty) s.trim(),
  }.toList();

  static Map<String, Object?> request(
    AgentProject project, {
    Map<String, Object?>? choices,
  }) => {
    'kind': choices == null ? 'read' : 'write',
    'path': 'caldo:project-folders/v1',
    'body': jsonEncode({
      'project': project.id,
      'sources': of(project),
      'choices': ?choices,
    }),
  };
}

/// A worker's answer, in project order. An older worker answers a read
/// with context files, which must never count as a successful setup.
class ProjectFolder {
  final String source;
  final String path;
  final String? target;
  final List<String> matches;
  final bool ready;
  final String? remote;

  ProjectFolder._(Map row)
    : source = row['source'] as String,
      path = row['path'] as String,
      target = row['target'] as String?,
      matches = List<String>.from(row['matches'] as List),
      ready = row['ready'] == true,
      remote = row['remote'] as String?;

  static List<ProjectFolder> decode(AgentProject project, Object? rows) {
    final sources = ProjectSources.of(project);
    if (rows is! List || rows.length != sources.length) {
      throw const FormatException('Unknown worker response');
    }
    final result = <ProjectFolder>[];
    for (final (i, row) in rows.indexed) {
      if (row is! Map ||
          row['source'] != sources[i] ||
          row['matches'] is! List ||
          row['path'] is! String ||
          row['ready'] is! bool) {
        throw const FormatException('Unknown worker response');
      }
      result.add(ProjectFolder._(row));
    }
    return result;
  }
}
