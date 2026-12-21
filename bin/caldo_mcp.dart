// Caldo's MCP server: the account's tasks as tools for an assistant.
//
//   caldo-mcp                 serve MCP over stdio (what Claude starts)
//   caldo-mcp login [--server URL]
//                             sign in once; the session is kept, not the
//                             password
//   caldo-mcp logout
//   caldo-mcp status
//   caldo-mcp worker-access enroll|revoke [WORKER-ID]
//   caldo-mcp call <tool> ['{"json": "arguments"}']
//                             run one tool from a shell
//   caldo-mcp watch [--dir ~] [--permission-mode worktree] [--timeout 30]
//                   [--claude claude] [--name NAME]
//                             be one of the account's workers: run the
//                             agents the app's Agents tab asks for, each in
//                             a terminal (tmux -L caldo), and hand Claude the
//                             tasks the app hands it, writing its answers
//                             back (tool/mcp/watch.sh makes it a service)
//
// Plain Dart, no Flutter: run with `dart`, or installed by
// tool/mcp/install.sh.

import 'dart:io';

import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/session_commands.dart' as session;
import 'package:caldo/mcp/tool_commands.dart';
import 'package:caldo/mcp/watch_command.dart';

Future<void> main(List<String> args) async {
  final file = SessionFile.standard();
  switch (args.firstOrNull) {
    case null || 'serve':
      await serveMcp(file);
    case 'login':
      exitCode = await session.login(file, args.skip(1).toList());
    case 'logout':
      exitCode = await session.logout(file);
    case 'status':
      exitCode = await session.status(file);
    case 'call' when args.length >= 2:
      exitCode = await callMcp(file, args[1], args.length > 2 ? args[2] : '{}');
    case 'worker-access':
      exitCode = await session.workerAccess(file, args.skip(1).toList());
    case 'watch':
      exitCode = await watchMcp(file, args.skip(1).toList());
    default:
      stderr.writeln(
        'Usage: caldo-mcp [serve | login [--server URL] | logout | status | '
        'call <tool> [json] | worker-access enroll|revoke [WORKER-ID] | '
        'watch [--dir D] [--permission-mode M] '
        '[--timeout MIN] [--claude PATH] [--name NAME]]',
      );
      exitCode = 64;
  }
  // The client's sockets would keep the process alive otherwise.
  exit(exitCode);
}
