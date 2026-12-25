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

  /// Only explicit GitHub sources can be offered by name before a worker
  /// resolves its local folders. A checkout can have several clone URLs.
  static List<String> githubRepositories(AgentProject project) {
    final names = <String, String>{};
    final github = RegExp(
      r'^(?:https://github\.com(?::443)?/|ssh://(?:git@)?github\.com(?::22)?/|git@github\.com:)([\w.-]+/[\w.-]+?)(?:\.git)?/?$',
      caseSensitive: false,
    );
    for (final source in of(project)) {
      final name = github.firstMatch(source)?[1];
      if (name != null) names.putIfAbsent(name.toLowerCase(), () => name);
    }
    return names.values.toList();
  }

  static Map<String, Object?> request(
    AgentProject project, {
    Map<String, Object?>? choices,
    Map<String, String>? browse,
  }) => {
    'kind': choices == null ? 'read' : 'write',
    'path': 'caldo:project-folders/v1',
    'body': jsonEncode({
      'project': project.id,
      'sources': of(project),
      'choices': ?choices,
      'browse': ?browse,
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
  final bool canBrowse;
  final bool _blocked;
  final String? remote;

  ProjectFolder._(Map row)
    : source = row['source'] as String,
      path = row['path'] as String,
      target = row['target'] as String?,
      matches = List<String>.from(row['matches'] as List),
      ready = row['ready'] == true,
      canBrowse = row['browse'] == true,
      _blocked = row['blocked'] == true,
      remote = row['remote'] as String?;

  String get name => target == null
      ? ProjectSources.label(source)
      : _repository.split('/').last;

  String get _repository => source
      .replaceFirst(RegExp(r'^(https://|ssh://(git@)?)'), '')
      .replaceFirstMapped(RegExp(r'^git@([^:]+):'), (m) => '${m[1]}/')
      .replaceFirst(RegExp(r'(\.git)?/?$'), '');

  String get owner {
    final slash = _repository.lastIndexOf('/');
    return target == null || slash < 0 ? '' : _repository.substring(0, slash);
  }

  Iterable<String> get checkouts => {
    if (ready && path.isNotEmpty) path,
    ...matches,
  };

  // A stale saved mapping is not consent to clone a replacement.
  FolderChoice get initial {
    final match = checkouts.firstOrNull;
    if (match != null) return (path: match, action: FolderAction.existing);
    if (path.isEmpty && target != null) {
      return (
        path: target!,
        action: _blocked ? FolderAction.blocked : FolderAction.clone,
      );
    }
    return (
      path: path,
      action: target == null ? FolderAction.missing : FolderAction.blocked,
    );
  }

  /// Older workers can still verify a pasted checkout at Save. Only their
  /// own suggested unused path is known to be a clone destination.
  FolderChoice? withoutBrowser(String input) {
    if (canBrowse || !ProjectSources.legacy(input)) return null;
    final action = checkouts.contains(input)
        ? FolderAction.existing
        : input == target
        ? FolderAction.clone
        : FolderAction.verify;
    return (path: input, action: action);
  }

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

enum FolderAction {
  existing,
  clone,
  blocked,
  missing,
  verify;

  bool get allowed => this == existing || this == clone || this == verify;
}

typedef FolderChoice = ({String path, FolderAction action});

/// A read of one path on the selected worker, never a request to clone.
class FolderListing {
  const FolderListing({
    required this.choice,
    required this.parent,
    required this.children,
    this.suggested,
    this.more = false,
  });

  final FolderChoice choice;
  final String parent;
  final List<String> children;
  final String? suggested;
  final bool more;

  static FolderListing decode(String source, Object? rows) {
    if (rows case [
      {
            'source': final String id,
            'path': final String path,
            'parent': final String parent,
            'action': final String action,
            'children': final List children,
          } &&
          final Map row,
    ] when source == id && path.startsWith('/') && parent.startsWith('/')) {
      final status = FolderAction.values
          .where((a) => a.name == action)
          .firstOrNull;
      if (status != null &&
          status != FolderAction.verify &&
          children.every(
            (c) =>
                c is String &&
                c.isNotEmpty &&
                !c.contains('/') &&
                c != '.' &&
                c != '..',
          ) &&
          (row['suggested'] == null || row['suggested'] is String)) {
        return FolderListing(
          choice: (path: path, action: status),
          parent: parent,
          children: children.cast<String>(),
          suggested: row['suggested'] as String?,
          more: row['more'] == true,
        );
      }
    }
    throw const FormatException('Unknown folder reply');
  }
}
