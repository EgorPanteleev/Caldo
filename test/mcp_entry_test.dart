import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/tool_commands.dart';
import 'package:caldo/mcp/watch.dart';
import 'package:caldo/mcp/watch_command.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory scratch;
  late SupabaseRemote remote;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('caldo-mcp-entry-');
    remote = SupabaseRemote(SessionFile(scratch.path));
  });

  tearDown(() async {
    await remote.client.dispose();
    for (final name in ['worker.json', 'session.lock', 'stand-in-claude']) {
      final file = File('${scratch.path}/$name');
      if (await file.exists()) await file.delete();
    }
    await scratch.delete();
  });

  test('stdio initialization and one-shot usage share the registry', () async {
    final server = mcpToolServer(remote);
    final replies = <Map<String, dynamic>>[];
    await server.serve(
      Stream.value(
        utf8.encode(
          '{"jsonrpc":"2.0","id":1,"method":"initialize",'
          '"params":{"protocolVersion":"2024-11-05"}}\n'
          '{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
          '{"jsonrpc":"2.0","id":2,"method":"tools/list"}\n',
        ),
      ),
      (line) => replies.add(jsonDecode(line) as Map<String, dynamic>),
    );

    expect(replies.map((reply) => reply['id']), [1, 2]);
    final handshake = replies[0]['result'] as Map;
    expect(handshake['protocolVersion'], '2024-11-05');
    expect(handshake['serverInfo'], {'name': 'caldo', 'version': '1.0.0'});
    final listing = replies[1]['result'] as Map;
    final names = (listing['tools'] as List).map(
      (tool) => (tool as Map)['name'],
    );
    expect(names, containsAll(['agenda', 'start_subchat']));
    final messages = <String>[];
    final errors = <String>[];
    final missing = await callMcpTool(
      server,
      'not_a_tool',
      '{}',
      write: messages.add,
      error: errors.add,
    );
    expect(missing, 64);
    expect(errors.single, 'No tool not_a_tool. Tools: ${names.join(', ')}');
    expect(messages, isEmpty);
    errors.clear();
    final known = await callMcpTool(
      server,
      'agenda',
      '{}',
      write: messages.add,
      error: errors.add,
    );
    expect(known, 1);
    expect(messages.single, contains('caldo-mcp login'));
    expect(errors, isEmpty);
  });

  test('watcher options preserve defaults and explicit service flags', () {
    final defaults = WatchOptions.fromArgs([], {'HOME': '/home/example'});
    expect(defaults.dir, '/home/example');
    expect(defaults.cache, '/home/example/.cache');
    expect(defaults.permission, 'worktree');
    expect(defaults.timeout, const Duration(minutes: 30));
    expect(defaults.claude, 'claude');
    expect(defaults.name, isNull);

    final options = WatchOptions.fromArgs(
      [
        '--dir',
        '~/work',
        '--timeout',
        '7',
        '--permission-mode',
        'ask',
        '--name',
        'local desk',
        '--claude',
        '/some/claude',
      ],
      {'HOME': '/home/example', 'XDG_CACHE_HOME': '/some/cache'},
    );
    expect(options.dir, '/home/example/work');
    expect(options.cache, '/some/cache');
    expect(options.permission, 'ask');
    expect(options.timeout, const Duration(minutes: 7));
    expect(options.claude, '/some/claude');
    expect(options.name, 'local desk');
  });

  test(
    'without tmux the watcher calls the configured Claude stand-in',
    () async {
      final command = File('${scratch.path}/stand-in-claude');
      await command.writeAsString(
        '#!/bin/sh\n'
        'IFS= read -r prompt\n'
        'test "\$prompt" = "One task" || exit 1\n'
        'printf \'%s\\n\' \'{"subtype":"success","result":"From stand-in"}\'\n',
      );
      expect((await Process.run('chmod', ['700', command.path])).exitCode, 0);
      final options = WatchOptions.fromArgs(
        ['--claude', command.path, '--permission-mode', 'ask'],
        {'HOME': scratch.path},
      );
      final services = assembleWatcher(
        remote,
        options,
        hasTmux: false,
        log: (_) {},
      );
      expect(services.worker, isNull);
      expect(services.watcher.state.file.path, '${scratch.path}/watch.json');
      expect(File('${scratch.path}/worker.json').existsSync(), isFalse);
      final answer = await services.watcher.hand(
        Errand('One task\n', services.watcher.dir, 'sonnet'),
      );
      expect(answer.ok, isTrue);
      expect(answer.text, 'From stand-in');
    },
  );

  test('with tmux both services share task state and keep worker identity', () {
    final options = WatchOptions.fromArgs(
      ['--dir', '~/work', '--name', 'local desk'],
      {'HOME': scratch.path, 'XDG_CACHE_HOME': '${scratch.path}/cache'},
    );
    final services = assembleWatcher(
      remote,
      options,
      hasTmux: true,
      log: (_) {},
    );
    final worker = services.worker!;
    expect(worker.name, 'local desk');
    expect(worker.tmux.socket, 'caldo');
    expect(worker.tmux.dir, '${scratch.path}/cache/caldo/chats');
    expect(worker.tasks, same(services.watcher.caldo.taskLookup));
    expect(services.watcher.dir, '${scratch.path}/work');

    final reopened = assembleWatcher(
      remote,
      WatchOptions.fromArgs([], {'HOME': scratch.path}),
      hasTmux: true,
      log: (_) {},
    );
    expect(reopened.worker!.state.id, worker.state.id);
    expect(reopened.worker!.name, 'local desk');
  });
}
