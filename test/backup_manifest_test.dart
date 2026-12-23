import 'dart:convert';

import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/backup_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const local = Attachment(
    file: 'old/receipt.txt',
    name: 'Receipt',
    mime: 'text/plain',
    size: 12,
  );
  const bundled = Attachment(
    file: 'saved/notes.txt',
    name: 'Notes',
    mime: 'text/plain',
  );
  const unsafe = Attachment(
    file: '../outside.txt',
    name: 'Outside',
    mime: 'text/plain',
  );
  const missing = Attachment(
    file: 'absent/todo.txt',
    name: 'Todo',
    mime: 'text/plain',
  );

  final attachments = jsonEncode([
    for (final file in [local, bundled, unsafe, missing]) file.toJson(),
  ]);
  final legacy = <String, Object?>{
    'app': 'caldo',
    'schema': 12,
    'savedAt': 1790000000000,
    'tables': {
      'lists': [
        {'id': 1, 'name': 'Home'},
      ],
      'tasks': [
        {'id': 2, 'list_id': 1, 'title': 'Read', 'attachments': attachments},
      ],
      'unknown': 'ignored by older readers',
    },
  };

  BackupManifest read(Object? json, {Iterable<String>? files}) =>
      BackupManifest.fromJson(
        json,
        maxSchema: 22,
        supportedTables: const ['lists', 'tasks'],
        bundlePaths: files,
      );

  test('legacy JSON needs neither a format nor a settings field', () {
    final manifest = BackupManifest.decode(
      jsonEncode(legacy),
      maxSchema: 22,
      supportedTables: const ['lists', 'tasks'],
    );
    expect(manifest.schema, 12);
    expect(manifest.savedAt.millisecondsSinceEpoch, legacy['savedAt']);
    expect(manifest.settings, isEmpty);
    expect(manifest.tables.keys, ['lists', 'tasks']);
    expect(
      jsonDecode(manifest.encode())['format'],
      BackupManifest.legacyFormat,
    );
  });

  test('bundle paths must refer to safe paths in the manifest', () {
    final current = {...legacy, 'format': BackupManifest.bundleFormat};
    expect(
      read(current, files: [bundled.file]).references[bundled.file],
      bundled,
    );
    final invalid = throwsA(
      isA<BackupException>().having(
        (e) => e.problem,
        'problem',
        BackupProblem.notCaldo,
      ),
    );
    expect(() => read(current, files: ['unused/notes.txt']), invalid);
    expect(() => read(current, files: [unsafe.file]), invalid);
    expect(() => read(legacy, files: []), invalid);
  });

  test('preview and restore apply storage decisions without changing rows', () {
    final manifest = read(legacy);
    expect(
      manifest.attachmentPreview(
        isBundled: (path) => path == bundled.file,
        onDevice: (attachment) => attachment.file == local.file,
      ),
      [
        (name: local.name, state: BackupFileState.onDevice),
        (name: bundled.name, state: BackupFileState.bundled),
        (name: unsafe.name, state: BackupFileState.missing),
        (name: missing.name, state: BackupFileState.missing),
      ],
    );
    final restored = manifest.restoreTables({bundled.file: 'fresh/notes.txt'});
    final row = restored['tasks']!.single;
    expect(row['title'], 'Read');
    expect(Task.attachmentsFrom(row['attachments'] as String), [
      local,
      Attachment(
        file: 'fresh/notes.txt',
        name: bundled.name,
        mime: bundled.mime,
      ),
      missing,
    ]);
    expect(manifest.tables['tasks']!.single['attachments'], attachments);
    expect(restored['lists'], manifest.tables['lists']);
  });
}
