import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agents.dart';
import 'codex_rpc.dart';

typedef _Models = ({Map<String, String> labels, String? defaultModel});

/// The worker's model choices, refreshed separately from starting chats.
class ModelCatalog {
  final _models = <String, _Models>{};
  DateTime? _nextRefresh;

  Map<String, String> labelsFor(AgentSpec agent) =>
      agent.talks ? _models[agent.id]?.labels ?? const {} : const {};

  String? defaultFor(AgentSpec agent) =>
      agent.talks ? _models[agent.id]?.defaultModel : null;

  Future<void> refresh(List<AgentSpec> agents) async {
    final now = DateTime.now();
    if (_nextRefresh?.isAfter(now) ?? false) return;
    _nextRefresh = now.add(const Duration(minutes: 5));
    await Future.wait([
      for (final agent in agents)
        if (agent.talks && (agent.isClaude || agent.id == 'codex'))
          _read(agent.id),
    ]);
  }

  Future<void> _read(String agent) async {
    final claude = agent == 'claude';
    try {
      final process = await Process.start(
        agent,
        claude
            ? [
                '-p',
                '--input-format',
                'stream-json',
                '--output-format',
                'stream-json',
                '--verbose',
                '--no-session-persistence',
                '--setting-sources',
                '',
                '--strict-mcp-config',
                '--mcp-config',
                '{"mcpServers":{}}',
              ]
            : ['app-server'],
        workingDirectory: Directory.systemTemp.path,
      );
      unawaited(process.stderr.drain<void>());
      unawaited(process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
      final models = await (claude
          ? _readClaude(process)
          : _readCodex(process));
      if (models.labels.isNotEmpty) _models[agent] = models;
    } on Exception {
      // An unavailable CLI or catalog leaves the last good choices in place.
    }
  }
}

const _catalogTimeout = Duration(seconds: 8);

Future<_Models> _readClaude(Process process) async {
  final lines = StreamIterator(
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  try {
    return await _claudeModels(process.stdin, lines).timeout(_catalogTimeout);
  } finally {
    process.kill();
    await lines.cancel();
    await process.stdin.close();
  }
}

Future<_Models> _readCodex(Process process) async {
  final rpc = CodexRpc(process.stdin.writeln);
  final lines = rpc.listen(process.stdout);
  try {
    return await _codexModels(rpc).timeout(_catalogTimeout);
  } finally {
    rpc.close();
    process.kill();
    await lines.cancel();
    await process.stdin.close();
  }
}

Future<_Models> _claudeModels(
  IOSink input,
  StreamIterator<String> lines,
) async {
  input.writeln(
    jsonEncode({
      'type': 'control_request',
      'request_id': 'models',
      'request': {'subtype': 'initialize'},
    }),
  );
  final response = await _reply(lines, (line) {
    final response = line['response'];
    return response is Map && response['request_id'] == 'models';
  });
  final body = response['response'];
  final payload = body is Map ? body['response'] : null;
  final rows = _rows(payload is Map ? payload['models'] : null);
  final resolvedDefault = rows
      .where((row) => row['value'] == 'default')
      .firstOrNull?['resolvedModel'];
  final labels = _labels(rows, 'value');
  String? defaultModel;
  if (resolvedDefault is String && resolvedDefault.isNotEmpty) {
    for (final row in rows) {
      if (row['value'] case final String id
          when row['resolvedModel'] == resolvedDefault &&
              labels.containsKey(id)) {
        defaultModel = id;
        break;
      }
    }
  }
  return (labels: labels, defaultModel: defaultModel);
}

Future<_Models> _codexModels(CodexRpc rpc) async {
  await rpc.initialize();
  final labels = <String, String>{};
  final seen = <String>{};
  String? defaultModel;
  String? cursor;
  do {
    final page = await rpc.request(
      'model/list',
      params: {'limit': 100, 'cursor': ?cursor},
    );
    if (page is! Map || page['data'] is! List) {
      throw const FormatException('Invalid Codex model catalog');
    }
    final rows = _rows(page['data']);
    labels.addAll(_labels(rows, 'model'));
    for (final row in rows) {
      if (row['model'] case final String id
          when row['isDefault'] == true && labels.containsKey(id)) {
        defaultModel = id;
      }
    }
    final next = page['nextCursor'];
    cursor = next is String && next.isNotEmpty && seen.add(next) ? next : null;
  } while (cursor != null);
  return (labels: labels, defaultModel: defaultModel);
}

Future<Map> _reply(
  StreamIterator<String> lines,
  bool Function(Map) matches,
) async {
  while (await lines.moveNext()) {
    try {
      final line = jsonDecode(lines.current);
      if (line is Map && matches(line)) return line;
    } on FormatException {
      // Ignore output outside the JSON-line protocol.
    }
  }
  throw const FormatException('Model catalog response missing');
}

Iterable<Map> _rows(Object? rows) =>
    rows is List ? rows.whereType<Map>() : const [];

Map<String, String> _labels(Iterable<Map> rows, String key) => {
  for (final row in rows)
    if (row[key] case final String id when id.isNotEmpty && id != 'default')
      id: switch (row['displayName']) {
        final String name when name.isNotEmpty => name,
        _ => id,
      },
};
