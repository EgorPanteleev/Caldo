import 'dart:io';

import 'package:supabase/supabase.dart' show PostgrestException;

import '../services/caldo_server.dart';
import 'agents.dart' show chatEnv;
import 'remote.dart';
import 'scoped_worker.dart';
import 'tools.dart';
import 'worker_state.dart';

Future<int> login(SessionFile file, List<String> args) async {
  var server = CaldoServer.url;
  final at = args.indexOf('--server');
  if (at >= 0 && at + 1 < args.length) {
    server = args[at + 1].replaceAll(RegExp(r'/+$'), '');
  }
  stdout.write('Caldo name: ');
  final read = stdin.readLineSync();
  if (read == null) {
    // No input behind it at all: Claude Code's `!`, which has no keyboard,
    // and where a password typed would end up in the conversation.
    stdout.writeln();
    stderr.writeln(
      'caldo-mcp login asks for a password: run it in a terminal of its own.',
    );
    return 1;
  }
  final name = read.trim();
  stdout.write('Password: ');
  final password = _hidden();
  stdout.writeln();
  if (name.isEmpty || password.isEmpty) return 1;
  try {
    final who = await SupabaseRemote.signIn(file, server, name, password);
    stdout.writeln('Signed in as $who. Session kept in ${file.dir}.');
    return 0;
  } catch (e) {
    stderr.writeln('Could not sign in: $e');
    return 1;
  }
}

String _hidden() {
  try {
    stdin.echoMode = false;
    return stdin.readLineSync() ?? '';
  } on StdinException {
    // Not a terminal: piped in.
    return stdin.readLineSync() ?? '';
  } finally {
    try {
      stdin.echoMode = true;
    } on StdinException {
      // As above.
    }
  }
}

Future<int> logout(SessionFile file) async {
  final remote = SupabaseRemote(file);
  try {
    await remote.ready();
    await remote.signOut();
  } catch (_) {
    // Signed out here whether or not the server heard.
  }
  file.clear();
  stdout.writeln('Signed out.');
  return 0;
}

Future<int> status(SessionFile file) async {
  final remote = SupabaseRemote(file);
  final caldo = Caldo(remote);
  try {
    await caldo.refresh();
  } catch (e) {
    stderr.writeln('$e');
    return 1;
  }
  final open = caldo.book.tasks.where((h) => !h.task.done).length;
  stdout.writeln(
    'Signed in as ${remote.name} on ${remote.server}: '
    '${caldo.book.groups.length} groups, $open open tasks.',
  );
  return 0;
}

/// This is an owner operation, deliberately outside the MCP tool protocol.
/// The owner session provisions the credential in place on the worker host.
Future<int> workerAccess(SessionFile file, List<String> args) async {
  final action = args.firstOrNull;
  final other = args.elementAtOrNull(1);
  if ((action != 'enroll' && action != 'revoke') ||
      args.length > 2 ||
      (other != null &&
          (action != 'revoke' || !workerIdShape.hasMatch(other)))) {
    stderr.writeln('Usage: caldo-mcp worker-access enroll|revoke [WORKER-ID]');
    return 64;
  }
  if (!stdin.hasTerminal || Platform.environment.containsKey(chatEnv)) {
    stderr.writeln(
      'Run worker-access in an owner terminal outside an agent chat.',
    );
    return 1;
  }
  final workerFile = File('${file.dir}/worker.json');
  if (other == null && !workerFile.existsSync()) {
    stderr.writeln('Register this worker using the existing watcher first.');
    return 1;
  }
  final worker = other ?? WorkerState(workerFile).id;
  final remote = SupabaseRemote(file);
  final stored = WorkerCredentialFile(file.dir);
  try {
    final owner = await remote.signedIn();
    final binding = WorkerCredential(
      server: remote.server,
      account: owner.auth.currentUser!.id,
      worker: worker,
      token: null,
    );
    // Serialize local rotation/revocation with any other owner command.
    await file.locked(() async {
      if (action == 'enroll') {
        final token = await owner.rpc<String>(
          'issue_worker_runtime_credential',
          params: {'p_worker': worker},
        );
        stored.write(
          WorkerCredential(
            server: binding.server,
            account: binding.account,
            worker: binding.worker,
            token: token,
          ),
        );
      } else {
        await owner.rpc<bool>(
          'revoke_worker_credential',
          params: {'p_worker': worker},
        );
        if (other == null) stored.write(binding);
      }
    });
    stdout.writeln(
      action == 'enroll'
          ? 'Scoped access enrolled for worker $worker. Restart its watcher to use it.'
          : 'Scoped access revoked for worker $worker.',
    );
    return 0;
  } on PostgrestException catch (error) {
    stderr.writeln(
      error.code == 'PGRST202'
          ? 'Deploy the scoped worker migration before managing credentials.'
          : 'The server refused the worker access change. Check worker ownership.',
    );
    return 1;
  } on ScopedWorkerFailure catch (error) {
    stderr.writeln(error);
    return 1;
  } catch (_) {
    // Never print a provisioning failure or response that may contain a token.
    stderr.writeln(
      'Could not manage scoped worker access. Check the owner session.',
    );
    return 1;
  } finally {
    await remote.client.dispose();
  }
}
