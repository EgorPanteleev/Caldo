/// One file of what Claude is told on a worker beside a project's own
/// words: a `CLAUDE.md` it reads in the project's folders, the user's own
/// for every folder, or one of its memory files.
class ContextFile {
  /// From `~`.
  final String path;

  /// `user`: `~/.claude/CLAUDE.md`, read in every folder; `folder`: a
  /// `CLAUDE.md` of a source or of a folder above it; `memory`: one of
  /// Claude's memory files for a source's repository.
  final String kind;

  /// The project folder it is read for, from `~`; null for the user's own.
  final String? source;

  /// Its words; null for one not written yet.
  final String? body;

  /// In a git repository, with a change not committed: a chat's worktree
  /// is made from the last commit, so it doesn't see the change yet.
  final bool uncommitted;

  const ContextFile({
    required this.path,
    required this.kind,
    this.source,
    this.body,
    this.uncommitted = false,
  });

  String get name => path.split('/').last;

  bool get memory => kind == 'memory';

  factory ContextFile.fromJson(Map json) => ContextFile(
    path: '${json['path']}',
    kind: '${json['kind']}',
    source: json['source'] as String?,
    body: json['body'] as String?,
    uncommitted: json['uncommitted'] == true,
  );

  Map<String, Object?> toJson() => {
    'path': path,
    'kind': kind,
    'source': ?source,
    'body': body,
    if (uncommitted) 'uncommitted': true,
  };
}

/// Prefix of the header Caldo adds to the project info it publishes.
const caldoProjectInfoMark = '<!-- Caldo project info';

/// Recognizes current files and the one-way copies from earlier workers.
bool isCaldoProjectInfo(String? body) =>
    body != null &&
    (body.startsWith(caldoProjectInfoMark) ||
        body.startsWith('<!-- Written by Caldo'));
