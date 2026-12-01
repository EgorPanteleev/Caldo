import 'dart:io';

/// How far a chat may go on its worker's computer: Caldo's own ladder, the
/// same for every agent, in place of each agent's modes. Claude's and
/// Codex's said different things under different names, and Claude's auto
/// left it to a classifier, which refused what the user had set a chat to
/// do ("Undermining Oversight" for a chat keeping its own notes) and asked
/// nobody. Kept on the chat as its `permission`.
enum Reach {
  /// Reads anything, changes nothing: run in Caldo's box ([boxed]) with
  /// nothing of the user's writable.
  read,

  /// Asks the user before each change, the agent's own way: Claude's
  /// questions of permission, Codex's approvals.
  ask,

  /// Does anything unasked in its own folder (and its repository's git, to
  /// commit); everything else it can read but not change. Caldo's box.
  worktree,

  /// Does anything on the computer unasked.
  full;

  /// What a chat is given unless the user chose otherwise.
  static const usual = worktree;

  /// The ids, lowest first, as a worker offers them (`AgentSpec`).
  static const ids = ['read', 'ask', 'worktree', 'full'];

  /// The reach a chat's [permission] gives: one of ours, or one of the
  /// agents' own modes it was given before these were.
  static Reach of(String? permission) => switch (permission) {
    'read' || 'plan' || 'read-only' => read,
    'ask' || 'manual' || 'default' || 'acceptEdits' => ask,
    'untrusted' || 'on-request' => ask,
    'full' || 'bypassPermissions' || 'full-access' => full,
    // Claude's auto and Codex's never did what they could unasked; a chat
    // given none, what its agent did by default — the usual now.
    _ => usual,
  };

  /// Whether it runs in Caldo's box.
  bool get boxed => this == read || this == worktree;

  /// Claude's `--permission-mode` for it. In the box Claude asks nothing:
  /// the box, not Claude, says what it may change.
  String get claudeMode => this == ask ? 'default' : 'bypassPermissions';

  /// Codex's approval policy and sandbox for it. In the box Codex runs
  /// without its own sandbox, as Claude does: one box for both.
  (String, String) get codexPolicy => switch (this) {
    // Read-only until it asks for more, so every change is asked first.
    ask => ('on-request', 'read-only'),
    _ => ('never', 'danger-full-access'),
  };
}

/// [argv] run in Caldo's box if [reach] wants one: bubblewrap with the
/// whole computer read-only but [own] — the chat's folders — and what the
/// agents and the tools they build with write as they go (their state,
/// caches, temporary files). It keeps a chat from changing what it wasn't
/// given by mistake, not one set on escaping it: a repository's git is
/// writable, to commit, and its config with it.
///
/// Throws if there is no bubblewrap: a chat set to stay in its folder is
/// never let run everywhere instead.
List<String> boxed(
  Reach reach,
  List<String> argv, {
  required String home,
  List<String> own = const [],
}) {
  if (!reach.boxed) return argv;
  final bwrap = Box.command ?? _onPath('bwrap');
  if (bwrap == null) {
    throw StateError(
      'Its permissions keep it in a box, and this computer has no '
      'bubblewrap (bwrap) to make one. Install bubblewrap, or give the '
      'chat Ask or Full.',
    );
  }
  final writable = <String>{
    if (reach == Reach.worktree)
      for (final dir in own) ...[dir, ...gitOf(dir)],
    for (final dir in Box.alwaysOf(home)) dir,
  }.where((d) => FileSystemEntity.typeSync(d) != FileSystemEntityType.notFound);
  final hooks = {
    if (reach == Reach.worktree)
      for (final dir in own)
        for (final git in gitOf(dir)) '$git/hooks',
  }.where((d) => Directory(d).existsSync());
  return [
    bwrap,
    '--ro-bind', '/', '/',
    '--dev-bind', '/dev', '/dev',
    '--proc', '/proc',
    for (final dir in writable) ...['--bind', dir, dir],
    // What git runs on the user's own commits stays the user's.
    for (final dir in hooks) ...['--ro-bind', dir, dir],
    // Stopped with it: a box left behind would go on alone.
    '--die-with-parent',
    '--',
    ...argv,
  ];
}

/// What [boxed] leaves writable besides a chat's own folders.
abstract final class Box {
  /// Bubblewrap's path, set by tests; null to look for `bwrap`.
  static String? command;

  /// Every chat's: the agents' own state (sessions, logins, Caldo's MCP
  /// session), caches and temporary files, and the Flutter SDK, which
  /// writes into itself as it builds.
  static List<String> alwaysOf(String home) => [
    '$home/.claude',
    '$home/.codex',
    '$home/.config/caldo',
    '$home/.cache',
    '$home/.local/state',
    // Its project's info, which every chat is told to keep current there.
    '$home/.local/share/caldo/projects',
    '$home/.pub-cache',
    '$home/.dartServer',
    '$home/.dart-tool',
    '$home/.gradle',
    '$home/.android',
    '$home/.npm',
    // The Supabase CLI's own state: `supabase start` writes there first
    // and stops on a read-only one, so no boxed chat could run the
    // database's tests.
    '$home/.supabase',
    '/tmp',
    '/var/tmp',
    // caldo-room's lock, and the user's D-Bus.
    ?Platform.environment['XDG_RUNTIME_DIR'],
    ?_flutterSdk(),
  ];

  static String? _flutterSdk() {
    final flutter = _onPath('flutter');
    if (flutter == null) return null;
    // bin/flutter, often by a link.
    return File(flutter).resolveSymbolicLinksSync().split('/bin/').first;
  }
}

/// The git folders a worktree at [dir] writes into besides itself: its
/// repository's (`gitdir: <repo>/.git/worktrees/<name>`).
List<String> gitOf(String dir) {
  final git = File('$dir/.git');
  if (!git.existsSync()) return const [];
  try {
    final line = git.readAsLinesSync().firstOrNull ?? '';
    final at = RegExp(r'^gitdir: (.+)/worktrees/[^/]+$').firstMatch(line);
    return at == null ? const [] : [at.group(1)!];
  } on FileSystemException {
    return const [];
  }
}

String? _onPath(String name) {
  for (final dir in (Platform.environment['PATH'] ?? '').split(':')) {
    if (dir.isNotEmpty && File('$dir/$name').existsSync()) return '$dir/$name';
  }
  return null;
}
