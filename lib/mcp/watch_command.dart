import 'dart:async';
import 'dart:io';

import 'agents.dart';
import 'remote.dart';
import 'scoped_worker.dart';
import 'terminal.dart';
import 'tools.dart';
import 'watch.dart';
import 'worker.dart';

class WatchOptions {
  final String home;
  final String cache;
  final String dir;
  final String permission;
  final Duration timeout;
  final String claude;
  final String? name;

  const WatchOptions._({
    required this.home,
    required this.cache,
    required this.dir,
    required this.permission,
    required this.timeout,
    required this.claude,
    this.name,
  });

  factory WatchOptions.fromArgs(
    List<String> args,
    Map<String, String> environment,
  ) {
    String? option(String name) {
      final at = args.indexOf('--$name');
      return at >= 0 && at + 1 < args.length ? args[at + 1] : null;
    }

    final home = environment['HOME'] ?? '/';
    return WatchOptions._(
      home: home,
      cache: environment['XDG_CACHE_HOME'] ?? '$home/.cache',
      dir: (option('dir') ?? home).replaceFirst(RegExp(r'^~(?=/|$)'), home),
      permission: option('permission-mode') ?? 'worktree',
      timeout: Duration(minutes: int.tryParse(option('timeout') ?? '') ?? 30),
      claude: option('claude') ?? 'claude',
      name: option('name'),
    );
  }
}

/// Builds the two services around the same task book before either starts.
({Watcher watcher, Worker? worker}) assembleWatcher(
  SupabaseRemote remote,
  WatchOptions options, {
  required bool hasTmux,
  required void Function(String) log,
}) {
  final config = remote.file.dir;
  final caldo = Caldo(remote);
  Worker? worker;
  if (hasTmux) {
    final state = WorkerState(File('$config/worker.json'), log: log);
    final credential = WorkerCredentialFile(config).read();
    if (options.name case final name?) state.name = name;
    state.save();
    worker = Worker(
      remote: remote,
      scoped: credential == null ? null : ScopedWorker(credential),
      tmux: Tmux(dir: '${options.cache}/caldo/chats'),
      book: AgentBook(home: options.home, config: config),
      state: state,
      home: options.home,
      tasks: caldo.taskLookup,
      reportLegacy: caldo.agentSays,
      log: log,
    );
  }
  final watcher = Watcher(
    caldo: caldo,
    dir: options.dir,
    state: WatchState(File('$config/watch.json')),
    hand: worker != null
        ? (errand) => worker!.errand(
            errand,
            permission: options.permission,
            timeout: options.timeout,
          )
        : ClaudeCli(
            command: options.claude,
            permissionMode: options.permission,
            timeout: options.timeout,
          ).call,
    log: log,
  );
  return (watcher: watcher, worker: worker);
}

Future<int> watchMcp(SessionFile file, List<String> args) async {
  // One watcher per account here, or a task would be handed over twice.
  Directory(file.dir).createSync(recursive: true);
  final lock = await File('${file.dir}/watch.lock').open(mode: FileMode.write);
  try {
    try {
      await lock.lock(FileLock.exclusive);
    } on FileSystemException {
      stderr.writeln('Another caldo-mcp watch is running.');
      return 1;
    }
    return await _runWatcher(file, args);
  } finally {
    await lock.close();
  }
}

Future<int> _runWatcher(SessionFile file, List<String> args) async {
  final options = WatchOptions.fromArgs(args, Platform.environment);
  final remote = SupabaseRemote(file);
  final ({Watcher watcher, Worker? worker}) services;
  try {
    services = assembleWatcher(
      remote,
      options,
      hasTmux: Tmux.installed,
      log: stdout.writeln,
    );
  } on ScopedWorkerFailure catch (error) {
    stderr.writeln(error);
    return 1;
  }
  // Start without a network connection and retry until it comes up.
  // A signed-out watcher exits so its owner can sign in.
  for (var wait = 5; ; wait = wait < 160 ? wait * 2 : 300) {
    try {
      await remote.ready();
      break;
    } on SignedOut catch (e) {
      stderr.writeln('$e');
      return 1;
    } catch (e) {
      stderr.writeln('$e; trying again in ${wait}s');
      await Future<void>.delayed(Duration(seconds: wait));
    }
  }
  stdout.writeln(
    'Watching for tasks handed to Claude, for ${remote.name}; Claude '
    'works in ${options.dir}.',
  );
  if (services.worker case final worker?) {
    stdout.writeln(
      'Working as ${worker.name}: chats run in tmux -L caldo '
      '(attach with `tmux -L caldo attach -t c<chat id>`).',
    );
    unawaited(worker.run());
  } else {
    stdout.writeln(
      'No tmux here: the Agents tab cannot run chats on this '
      'computer.',
    );
  }
  await services.watcher.run(heard: remote.changes());
}
