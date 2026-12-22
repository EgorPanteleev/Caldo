import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/worker_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const workerId = '95bda619-2a14-4384-b52b-d5d006ce268f';
  const report = {
    'id': 'first',
    'owner': 'test-server-and-account',
    'chat': 'chat',
    'task': 'task',
    'state': 'review',
    'note': 'Reply',
    'who': 'Codex',
    'at': 1798134600000,
  };
  late File checkpoint;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('caldo_worker_state_');
    checkpoint = File('${dir.path}/worker.json');
    addTearDown(() async {
      final staged = File('${checkpoint.path}.next');
      if (await staged.exists()) await staged.delete();
      if (await checkpoint.exists()) await checkpoint.delete();
      await dir.delete();
    });
  });

  test('a malformed report leaves worker identity and usable state intact', () {
    checkpoint.writeAsStringSync(
      jsonEncode({
        'id': workerId,
        'name': 'Workstation',
        'chats': {
          'terminal': {'off': 37, 'next': 12},
        },
        'marks': {'switched': 42},
        'talks': {'chat': 51},
        'start_keys': {'chat': 'restart-chat', 'terminal': 'restart-terminal'},
        'deferred': {'chat': 'compact'},
        'task_reports': [
          report,
          {...report, 'id': 'bad', 'at': 'not a timestamp'},
          {...report, 'id': 'second'},
        ],
        'project_dirs': ['/tmp/example', false],
      }),
    );
    final diagnostics = <String>[];
    final loaded = WorkerState(checkpoint, log: diagnostics.add);
    expect(loaded.id, workerId);
    expect(loaded.name, 'Workstation');
    expect(loaded.chats, {
      'terminal': {'off': 37, 'next': 12},
    });
    expect(loaded.marks, {'switched': 42});
    expect(loaded.talks, {'chat': 51});
    expect(loaded.startKeys, {
      'chat': 'restart-chat',
      'terminal': 'restart-terminal',
    });
    expect(loaded.deferred, {'chat': 'compact'});
    expect(loaded.taskReports.map((item) => item.id), ['first', 'second']);
    expect(loaded.projectDirs, {'/tmp/example'});
    expect(diagnostics, [
      'Ignored malformed worker checkpoint at task_reports[1].',
      'Ignored malformed worker checkpoint at project_dirs[1].',
    ]);

    loaded.save(flush: true);
    diagnostics.clear();
    final restarted = WorkerState(checkpoint, log: diagnostics.add);
    expect(restarted.id, workerId);
    expect(restarted.chats, loaded.chats);
    expect(restarted.marks, loaded.marks);
    expect(restarted.talks, loaded.talks);
    expect(restarted.startKeys, loaded.startKeys);
    expect(restarted.deferred, loaded.deferred);
    expect(restarted.projectDirs, loaded.projectDirs);
    expect(
      restarted.taskReports.map((item) => item.toJson()),
      loaded.taskReports.map((item) => item.toJson()),
    );
    expect(diagnostics, isEmpty);
  });

  test('malformed sections and offsets keep other entries readable', () {
    checkpoint.writeAsStringSync(
      jsonEncode({
        'id': workerId,
        'chats': {
          'terminal': {'off': 37, 'next': 'not an offset'},
          'broken': false,
        },
        'marks': false,
        'talks': {'chat': 51},
      }),
    );
    final diagnostics = <String>[];
    final loaded = WorkerState(checkpoint, log: diagnostics.add);
    expect(loaded.id, workerId);
    expect(loaded.chats, {
      'terminal': {'off': 37},
    });
    expect(loaded.talks, {'chat': 51});
    expect(diagnostics, [
      'Ignored malformed worker checkpoint at chats.broken.',
      'Ignored malformed worker checkpoint at chats.terminal.next.',
      'Ignored malformed worker checkpoint at marks.',
    ]);
  });

  test('an older checkpoint can omit newer sections', () {
    checkpoint.writeAsStringSync(
      jsonEncode({
        'id': workerId,
        'chats': {
          'terminal': {'off': 37, 'next': 12},
        },
      }),
    );
    final diagnostics = <String>[];
    final loaded = WorkerState(checkpoint, log: diagnostics.add);
    expect(loaded.id, workerId);
    expect(loaded.chats, {
      'terminal': {'off': 37, 'next': 12},
    });
    expect(loaded.taskReports, isEmpty);
    expect(loaded.startKeys, isEmpty);
    expect(loaded.deferred, isEmpty);
    expect(diagnostics, isEmpty);
  });
}
