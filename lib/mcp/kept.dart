import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'agent_scope.dart';

/// A chat's program — Claude's `stream-json`, Codex's app server — run
/// apart from the worker, so it lives on while the worker is started again
/// (reinstalled, restarted by systemd), as a terminal's does in tmux. As
/// the worker's child on pipes it went with the worker, and its turn with
/// it.
///
/// Its input is a named pipe it holds open itself, so it never reads an
/// end while no worker is writing; what it writes, and how it ended, go to
/// files beside the terminals' (`<base>.out`, `.err`, `.code`), and what
/// is written to it is kept too (`.written`). A worker started again finds
/// it by its files and reads on from where the last one got to
/// ([offset]).
class Kept {
  /// Its files' path, less their endings.
  final String base;

  /// The program's own pid, to stop it, and the shell's that waits on it,
  /// to know it is still there.
  final int _pid;
  final int _shell;

  /// The pid its scope is named by; null for one started by a worker
  /// from before this was said.
  final int? _scope;

  /// How far into its output has been handed on.
  int offset;

  Kept._(this.base, this._pid, this._shell, this.offset, [this._scope]);

  /// The shell between: holds the pipe open read-write (so the program,
  /// reading it, never sees an end), runs the program, says both pids, and
  /// leaves its exit status once it ends. Its parent's pid names the
  /// scope it runs in (`caldo-agent-<pid>.scope`, [agentScope]), to ask
  /// the journal why it went if it went without a word.
  static const _script = r'''
b=$1; shift
# Only this detached group receives a cancellation from its startup pipe.
# TERM lets the systemd wrapper stop its scope before the group is forced down.
exec 4<&0
(
  if IFS= read -r decision && [ "$decision" = abandon ]; then
    trap '' TERM
    kill -TERM 0
    sleep 0.1
    kill -KILL 0
  fi
) <&4 4<&- &
exec 4<&-
exec 3<>"$b.in"
"$@" <&3 >>"$b.out" 2>>"$b.err" 3<&- &
echo "$! $$ $PPID" > "$b.pid.next" && mv "$b.pid.next" "$b.pid"
wait $!
echo $? > "$b.code.next" && mv "$b.code.next" "$b.code"
''';

  /// Runs [argv] in [cwd], its files at [base], with [environment] added
  /// to the worker's own.
  static Future<Kept> start(
    String base,
    List<String> argv, {
    required String cwd,
    Map<String, String>? environment,
  }) async {
    clear(base);
    File(base).parent.createSync(recursive: true);
    final pipe = await Process.run('mkfifo', ['$base.in']);
    if (pipe.exitCode != 0) {
      throw StateError('No pipe for it: ${pipe.stderr}'.trim());
    }
    File('$base.out').createSync();
    final launch = agentScope([
      'sh',
      '-c',
      _script,
      'sh',
      base,
      ...argv,
    ], errors: '$base.err');
    final launcher = await Process.start(
      launch.first,
      launch.sublist(1),
      workingDirectory: cwd,
      environment: environment,
      mode: ProcessStartMode.detachedWithStdio,
    );
    final ended = Completer<void>();
    final output = launcher.stdout.listen(null, onDone: ended.complete);
    final stderr = launcher.stderr.listen(null);
    // Starting a scope under a slice short of memory has taken 7s; 5s was
    // given, and the program came up after it was called failed — then the
    // next message started a second on the same session beside it.
    try {
      final until = DateTime.now().add(startWithin);
      while (DateTime.now().isBefore(until)) {
        final kept = _read(base, 0);
        if (kept != null) {
          await _releaseStartup(launcher.stdin);
          return kept;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await _releaseStartup(launcher.stdin, abandon: true);
      await ended.future;
      final errors = File('$base.err');
      final why = errors.existsSync() ? errors.readAsStringSync().trim() : '';
      clear(base);
      throw StateError('${argv.first} did not start. $why'.trim());
    } finally {
      await output.cancel();
      await stderr.cancel();
    }
  }

  /// How long a program is given to come up.
  static Duration startWithin = const Duration(seconds: 30);

  /// EOF lets a successful launch run apart. An abort goes to the same
  /// pipe, even if the launcher's PID has since been reused.
  static Future<void> _releaseStartup(
    IOSink input, {
    bool abandon = false,
  }) async {
    try {
      if (abandon) input.writeln('abandon');
      await input.close();
    } on SocketException {
      // The launch has already closed its end.
    }
  }

  /// The program started at [base] by a worker before this one, read up to
  /// [offset]: running still, or ended with its last words unread; null if
  /// there is none.
  static Kept? find(String base, int offset) => _read(base, offset);

  /// An old program may still have output to read after it has exited.
  bool get hasExited => _code != null || !_alive;

  static Kept? _read(String base, int offset) {
    try {
      final pids = File('$base.pid').readAsStringSync().trim().split(' ');
      return Kept._(
        base,
        int.parse(pids[0]),
        int.parse(pids[1]),
        offset,
        pids.length > 2 ? int.tryParse(pids[2]) : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Its files gone: it has ended, or is ended now.
  static void clear(String base) {
    for (final end in const ['in', 'out', 'err', 'pid', 'code', 'written']) {
      try {
        File('$base.$end').deleteSync();
      } on FileSystemException {
        // Not there.
      }
    }
  }

  /// Whether the shell waiting on it is still there: ended hard, or the
  /// computer started again, it is not — and its pid may be another's by
  /// now, so the shell is known by its words.
  bool get _alive {
    if (Directory('/proc').existsSync()) {
      try {
        return File('/proc/$_shell/cmdline').readAsStringSync().contains(base);
      } on FileSystemException {
        return false;
      }
    }
    final ps = Process.runSync('ps', ['-o', 'args=', '-p', '$_shell']);
    return '${ps.stdout}'.contains(base);
  }

  /// Its exit status, once it has ended.
  int? get _code {
    final file = File('$base.code');
    if (!file.existsSync()) return null;
    try {
      return int.tryParse(file.readAsStringSync().trim()) ?? -1;
    } on FileSystemException {
      return null;
    }
  }

  /// Its whole lines up to [offset]: what a worker before this one handed
  /// on already, read again to know where it stands.
  Iterable<String> before() sync* {
    final file = File('$base.out');
    if (!file.existsSync()) return;
    final raf = file.openSync();
    try {
      final bytes = raf.readSync(min(offset, raf.lengthSync()));
      // Up to the last line's end: the rest is read on as it comes.
      final end = bytes.lastIndexOf(10) + 1;
      offset = end;
      yield* const LineSplitter().convert(
        utf8.decode(bytes.sublist(0, end), allowMalformed: true),
      );
    } finally {
      raf.closeSync();
    }
  }

  /// What was written to it, a line each.
  Iterable<String> written() {
    try {
      return File('$base.written').readAsLinesSync();
    } on FileSystemException {
      return const [];
    }
  }

  Timer? _reading;
  RandomAccessFile? _out;
  final _part = <int>[];

  void Function(String line)? _onLine;
  void Function(int code, String why, Cut? cut)? _onExit;

  /// Reads in a row that found nothing new.
  int _quiet = 0;
  DateTime _looked = DateTime.now();

  /// Hands on each whole line of its output as it comes, every few
  /// milliseconds, and [onExit] once it has ended and all of it is read:
  /// with a [Cut] if it went without leaving its status.
  ///
  /// Read every 30ms while it writes, less often the longer it has been
  /// quiet, down to four times a second: a program waiting between turns
  /// was looked at 33 times a second for hours, on the thread that also
  /// sends what the others write. Anything written to it ([write]) has it
  /// read briskly again, as an answer is on its way.
  void listen(
    void Function(String line) onLine,
    void Function(int code, String why, Cut? cut) onExit,
  ) {
    _onLine = onLine;
    _onExit = onExit;
    _quiet = 0;
    _readSoon();
  }

  static Duration _gapAfter(int quiet) => Duration(
    milliseconds: quiet < 10
        ? 30
        : quiet < 40
        ? 100
        : 250,
  );

  void _readSoon() {
    _reading?.cancel();
    _reading = Timer(_gapAfter(_quiet), _readNow);
  }

  void _readNow() {
    final onLine = _onLine;
    final onExit = _onExit;
    if (onLine == null || onExit == null) return;
    // Its status first: once there, all it wrote is in its file.
    final code = _code;
    final read = _readOn(onLine);
    // A look for the shell about once a second.
    var gone = false;
    final now = DateTime.now();
    if (code == null && now.difference(_looked) >= const Duration(seconds: 1)) {
      _looked = now;
      gone = !_alive;
    }
    if (code == null && !gone) {
      _quiet = read ? 0 : _quiet + 1;
      _readSoon();
      return;
    }
    _stopReading();
    if (!gone) return onExit(code ?? -1, _why(), null);
    final cut = cutOf();
    onExit(-1, cut.why, cut);
  }

  /// Why a program whose shell is gone went: the computer started again
  /// since it was begun, or systemd-oomd (or the kernel) ended its scope
  /// for memory, as the journal says; else someone ended it.
  Cut cutOf() {
    try {
      final begun = File('$base.pid').statSync().modified;
      final booted = bootedAt();
      if (booted != null && begun.isBefore(booted)) return Cut.restart;
    } on FileSystemException {
      // Its files cleared: told apart no further.
    }
    final scope = _scope;
    if (scope != null &&
        Platform.environment.containsKey('CALDO_AGENT_SLICE')) {
      try {
        final journal = Process.runSync('journalctl', [
          '--user',
          '-u',
          'caldo-agent-$scope.scope',
          '-o',
          'cat',
          '-n',
          '20',
          '--no-pager',
        ]);
        if (Cut.saysMemory('${journal.stdout}')) return Cut.memory;
      } on ProcessException {
        // No journal here.
      }
    }
    return Cut.outside;
  }

  /// When this computer last started, from `/proc/stat`; null if it
  /// can't say.
  static DateTime? bootedAt() {
    try {
      for (final line in File('/proc/stat').readAsLinesSync()) {
        if (!line.startsWith('btime ')) continue;
        final at = int.tryParse(line.substring(6).trim());
        if (at != null) return DateTime.fromMillisecondsSinceEpoch(at * 1000);
      }
    } on FileSystemException {
      // Not Linux.
    }
    return null;
  }

  /// Whether anything was read.
  bool _readOn(void Function(String line) onLine) {
    try {
      final out = _out ??= File('$base.out').openSync();
      out.setPositionSync(offset);
      final more = out.lengthSync() - offset;
      if (more <= 0) return false;
      final bytes = out.readSync(more);
      offset += bytes.length;
      var from = 0;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != 10) continue;
        _part.addAll(bytes.sublist(from, i));
        from = i + 1;
        final line = utf8.decode(_part, allowMalformed: true);
        _part.clear();
        onLine(line);
      }
      _part.addAll(bytes.sublist(from));
      return true;
    } on FileSystemException {
      // Its files cleared under it: it is being ended.
      return false;
    }
  }

  /// Its last few lines of errors, to say why it ended if it ended badly.
  String _why() {
    try {
      final lines = File('$base.err').readAsLinesSync();
      return lines.skip(lines.length > 6 ? lines.length - 6 : 0).join('\n');
    } on FileSystemException {
      return '';
    }
  }

  void _stopReading() {
    _reading?.cancel();
    _reading = null;
    _onLine = null;
    _onExit = null;
    _out?.closeSync();
    _out = null;
  }

  RandomAccessFile? _in;
  Future<void> _writing = Future.value();

  /// [line] written to it, after what was written before. The pipe is
  /// opened read-write, as a seek on it would be refused and a write-only
  /// open would wait for a reader that has gone.
  void write(String line) {
    if (_onLine != null && _quiet > 0) {
      _quiet = 0;
      _readSoon();
    }
    _writing = _writing
        .then((_) async {
          final into = _in ??= await File(
            '$base.in',
          ).open(mode: FileMode.write);
          await into.writeString('$line\n');
          await File(
            '$base.written',
          ).writeAsString('$line\n', mode: FileMode.append);
        })
        .catchError((Object _) {
          // Gone: its exit says so.
        });
  }

  /// Ends it — asked, then made to after [grace] — and clears its files.
  Future<void> stop({Duration grace = const Duration(seconds: 3)}) async {
    _stopReading();
    if (_code == null && _alive) Process.killPid(_pid, ProcessSignal.sigterm);
    final until = DateTime.now().add(grace);
    while (_code == null && _alive && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_code == null && _alive) Process.killPid(_pid, ProcessSignal.sigkill);
    await _writing.whenComplete(() => _in?.close());
    clear(base);
  }
}

/// How a program went that left no status: its shell went with it.
enum Cut {
  /// The computer was started again under it.
  restart('Cut off when the computer was restarted.'),

  /// Its scope was ended for memory, by systemd-oomd or the kernel.
  memory('Ended for memory: the computer ran out of it.'),

  /// Ended by someone, or by something not said.
  outside('It was ended from outside.');

  /// What the chat is told of it.
  final String why;

  const Cut(this.why);

  /// Whether a carrying on is likely to go through: a restart or a
  /// shortage is the computer's doing, not the chat's or the user's.
  bool get carriesOn => this != outside;

  /// Whether [journal], a scope's lines, says it was ended for memory.
  static bool saysMemory(String journal) =>
      journal.contains('oom-kill') || journal.contains('systemd-oomd killed');
}
