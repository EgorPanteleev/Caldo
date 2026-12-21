import 'dart:convert';
import 'dart:io';

import 'chat_tools.dart';
import 'protocol.dart';
import 'remote.dart';
import 'tools.dart';

/// Both entry points serve the same registry and refresh it before calls.
McpServer mcpToolServer(SupabaseRemote remote) {
  final caldo = Caldo(remote);
  return McpServer(
    tools: [
      ...caldo.tools,
      ...ChatTools(SupabaseChatDesk(remote), self: ChatTools.here).tools,
    ],
    name: 'caldo',
    version: '1.0.0',
    instructions: Caldo.instructions + ChatTools.instructions,
    before: caldo.refresh,
  );
}

Future<void> serveMcp(SessionFile file) async {
  // stdout carries the protocol and nothing else.
  await mcpToolServer(SupabaseRemote(file)).serve(stdin, stdout.writeln);
  await stdout.flush();
}

Future<int> callMcp(SessionFile file, String name, String json) => callMcpTool(
  mcpToolServer(SupabaseRemote(file)),
  name,
  json,
  write: stdout.writeln,
  error: stderr.writeln,
);

Future<int> callMcpTool(
  McpServer server,
  String name,
  String json, {
  required void Function(String) write,
  required void Function(String) error,
}) async {
  final tool = server.tools.where((t) => t.name == name).firstOrNull;
  if (tool == null) {
    error(
      'No tool $name. Tools: ${server.tools.map((t) => t.name).join(', ')}',
    );
    return 64;
  }
  final answer = await server.call(
    tool,
    (jsonDecode(json) as Map).cast<String, Object?>(),
  );
  write(((answer['content'] as List).single as Map)['text'] as String);
  return answer['isError'] == true ? 1 : 0;
}
