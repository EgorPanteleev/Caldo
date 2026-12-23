import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/backup.dart';
import 'package:caldo/services/backup_bundle.dart';
import 'package:caldo/services/desktop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

const invoice = Attachment(
  file: 'b6ce64c7-4e56-4dd1-9499-c5cf8b012da4/invoice.pdf',
  name: 'Invoice',
  mime: 'application/pdf',
  size: 4,
);
const absent = Attachment(
  file: '557ecb61-f44d-47f3-908e-edb1ef6830db/absent.txt',
  name: 'Missing page',
  mime: 'text/plain',
);
const local = Attachment(
  file: 'old-folder/notes.txt',
  name: 'Legacy notes',
  mime: 'text/plain',
);

class _PausedSettings extends SettingsProvider {
  final applying = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> restore(Map<String, Object?> values) async {
    applying.complete();
    await resume.future;
    await super.restore(values);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  late Directory folder;
  late Directory copies;
  late File output;
  final db = AppDatabase.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
    folder = await Directory.systemTemp.createTemp('caldo-bundle-test-');
    copies = await Directory(p.join(folder.path, 'attachments')).create();
    Attachments.instance.dir = copies.path;
    output = File(p.join(folder.path, 'copy.caldo'));
  });
  tearDown(() async {
    Attachments.instance.dir = null;
    // The test owns its directory including its synthetic attachment copies.
    final dirs = <Directory>[];
    await for (final entry in folder.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is Directory) {
        dirs.add(entry);
      } else {
        await entry.delete();
      }
    }
    for (final dir in dirs.reversed) {
      await dir.delete();
    }
    await folder.delete();
  });

  File copy(Attachment attachment) =>
      File(p.join(copies.path, attachment.file));

  Future<void> put(Attachment attachment, List<int> bytes) async {
    final file = copy(attachment);
    await file.parent.create();
    await file.writeAsBytes(bytes);
  }

  Future<void> task(String title, List<Attachment> attachments) async {
    await db.insert(
      Task(listId: 1, title: title, createdAt: 10, attachments: attachments),
    );
  }

  Future<void> restore(Backup backup) async {
    final settings = SettingsProvider();
    final tasks = TaskProvider();
    addTearDown(settings.dispose);
    addTearDown(tasks.dispose);
    await backup.restore(settings, tasks);
  }

  Matcher problem(BackupProblem problem) => throwsA(
    isA<BackupException>().having((e) => e.problem, 'problem', problem),
  );

  test(
    'a table export sees one snapshot during a concurrent mutation',
    () async {
      await task('Before', []);
      final raw = await db.database;
      await raw.update('lists', {'name': 'Before'});

      final reading = db.dump();
      await Future<void>.delayed(Duration.zero);
      final writing = raw.transaction((txn) async {
        await txn.update('lists', {'name': 'After'});
        await txn.update('tasks', {'title': 'After'});
      });
      final snapshot = await reading;
      await writing;

      final exported = snapshot['lists']!.single['name'];
      expect(exported, anyOf('Before', 'After'));
      expect(snapshot['tasks']!.single['title'], exported);
      expect((await db.getBoard()).single.title, 'After');
    },
  );

  test(
    'preview accounts for each referenced file and restores its bytes',
    () async {
      const bytes = [0, 3, 200, 255];
      await put(invoice, bytes);
      await task('Record', [invoice, absent, local]);
      await task('Same invoice twice', [invoice]);
      await (await Backup.take()).writeBundle(output);
      await copy(invoice).delete();
      await put(local, [7, 9]);
      final read = await Backup.read(output);

      expect(read.attachmentPreview(), [
        (name: invoice.name, state: BackupFileState.bundled),
        (name: absent.name, state: BackupFileState.missing),
        (name: local.name, state: BackupFileState.onDevice),
      ]);
      await restore(read);
      expect(await copy(invoice).readAsBytes(), bytes);
      expect(await copy(local).readAsBytes(), [7, 9]);
      expect(await copy(absent).exists(), isFalse);
      expect((await taskNamed('Record')).attachments, [invoice, absent, local]);
      expect((await taskNamed('Same invoice twice')).attachments, [invoice]);
    },
  );

  test(
    'a conflicting local file is retained and restore links to a new copy',
    () async {
      await put(invoice, [1]);
      await task('Saved', [invoice]);
      await (await Backup.take()).writeBundle(output);
      await copy(invoice).writeAsBytes([2]);

      await restore(await Backup.read(output));

      final restored = (await taskNamed('Saved')).attachments.single;
      expect(restored.file, isNot(invoice.file));
      expect(restored.storageKey, isNotNull);
      expect(restored.name, invoice.name);
      expect(await copy(restored).readAsBytes(), [1]);
      expect(await copy(invoice).readAsBytes(), [2]);
    },
  );

  test('matching bytes reuse the original attachment identity', () async {
    await put(invoice, [3, 1, 4]);
    await task('Saved', [invoice]);
    await (await Backup.take()).writeBundle(output);
    await restore(await Backup.read(output));

    expect((await taskNamed('Saved')).attachments.single, invoice);
    expect(await copies.list().length, 1);
  });

  test(
    'a changed bundle fails before touching rows or live attachments',
    () async {
      await put(invoice, [1, 2, 3]);
      await task('Saved', [invoice]);
      await (await Backup.take()).writeBundle(output);
      final backup = await Backup.read(output);
      final bundle = (await BackupBundle.read(
        output,
        fileLimit: Desktop.attachmentLimit,
      ))!;
      await copy(invoice).delete();
      await task('Current', [local]);
      await put(local, [9]);
      final before = await db.dump();
      final bytes = await output.readAsBytes();
      bytes[bundle.files[invoice.file]!.offset] = 99;
      await output.writeAsBytes(bytes);

      await expectLater(Backup.read(output), problem(BackupProblem.notCaldo));
      await expectLater(restore(backup), problem(BackupProblem.notCaldo));
      expect(await db.dump(), before);
      expect(await copy(local).readAsBytes(), [9]);
      expect(await copy(invoice).exists(), isFalse);
      expect(await copies.list().length, 2);
    },
  );

  test(
    'an invalid task cannot publish an otherwise valid staged copy',
    () async {
      await put(invoice, [1, 2]);
      await task('Current', [local]);
      await put(local, [3]);
      final before = await db.dump();
      final bad = Backup(
        savedAt: DateTime(2026, 12, 18),
        schema: AppDatabase.backupSchema,
        tables: {
          ...before,
          'tasks': [
            {
              'id': 42,
              'list_id': 1,
              'created_at': 7,
              'attachments': jsonEncode([invoice.toJson()]),
            },
          ],
        },
        settings: const {},
      );
      await bad.writeBundle(output);
      await copy(invoice).delete();

      await expectLater(
        restore(await Backup.read(output)),
        problem(BackupProblem.notCaldo),
      );
      expect(await db.dump(), before);
      expect(await copy(local).readAsBytes(), [3]);
      expect(await copy(invoice).exists(), isFalse);
      expect(await copies.list().length, 2);
    },
  );

  test('an interrupted publication rolls back the task reference', () async {
    await task('Current', [local]);
    await put(local, [3]);
    final before = await db.dump();
    final tentative = {...before, 'tasks': <Map<String, Object?>>[]};

    await expectLater(
      db.replaceAll(
        tentative,
        publishFiles: () {
          copy(invoice).parent.createSync();
          copy(invoice).writeAsBytesSync([5], flush: true);
          throw const FileSystemException('not all files could be published');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    await db.close();
    expect(await db.dump(), before);
    expect(await copy(local).readAsBytes(), [3]);
    expect(await copy(invoice).readAsBytes(), [5]);
  });

  test(
    'legacy JSON preserves safe metadata and never reads outside storage',
    () async {
      const traversal = Attachment(
        file: '../external.txt',
        name: 'External',
        mime: 'text/plain',
      );
      await task('Old', [local, absent, traversal]);
      await put(local, [5]);
      final outside = File(p.join(folder.path, 'external.txt'));
      await outside.writeAsString('outside');
      final json = File(p.join(folder.path, 'legacy.json'));
      await json.writeAsString((await Backup.take()).encode());

      final read = await Backup.read(json);
      expect(read.attachmentPreview(), [
        (name: local.name, state: BackupFileState.onDevice),
        (name: absent.name, state: BackupFileState.missing),
        (name: traversal.name, state: BackupFileState.missing),
      ]);
      await restore(read);
      expect((await taskNamed('Old')).attachments, [local, absent]);
      expect(await outside.readAsString(), 'outside');
      expect(await copy(local).readAsBytes(), [5]);
    },
  );

  test(
    'overlapping restores keep task rows and preferences together',
    () async {
      await task('Current', []);
      final snapshot = await db.dump();
      Backup saved(String title, String theme) => Backup(
        savedAt: DateTime(2026, 12, 18),
        schema: AppDatabase.backupSchema,
        tables: {
          ...snapshot,
          'tasks': [
            {...snapshot['tasks']!.single, 'title': title},
          ],
        },
        settings: {'theme_mode': theme},
      );

      final paused = _PausedSettings();
      final settings = SettingsProvider();
      final tasks = TaskProvider();
      addTearDown(paused.dispose);
      addTearDown(settings.dispose);
      addTearDown(tasks.dispose);
      final first = saved('Older', 'light').restore(paused, tasks);
      await paused.applying.future;
      final second = saved('Newer', 'dark').restore(settings, tasks);
      try {
        // The broken path can finish the second restore before the first
        // starts writing preferences. With serialization it must wait.
        await Future.any([
          second,
          Future<void>.delayed(const Duration(milliseconds: 200)),
        ]);
      } finally {
        paused.resume.complete();
        await Future.wait([first, second]);
      }

      final prefs = await SharedPreferences.getInstance();
      expect((await db.getBoard()).single.title, 'Newer');
      expect(prefs.getString('theme_mode'), 'dark');
      expect(await db.pendingBackupSettings(), isNull);
    },
  );

  test(
    'startup recovery waits for a confirmed restore to finish replay',
    () async {
      await task('Restored', []);
      final saved = Backup(
        savedAt: DateTime(2026, 12, 18),
        schema: AppDatabase.backupSchema,
        tables: await db.dump(),
        settings: const {'theme_mode': 'light'},
      );

      final paused = _PausedSettings();
      final tasks = TaskProvider();
      addTearDown(paused.dispose);
      addTearDown(tasks.dispose);
      final restoring = saved.restore(paused, tasks);
      await paused.applying.future;
      final recovering = SettingsProvider.recoverBackupSettings();
      try {
        await Future.any([
          recovering,
          Future<void>.delayed(const Duration(milliseconds: 200)),
        ]);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('theme_mode'), isNull);
        expect(await db.pendingBackupSettings(), isNotNull);
      } finally {
        paused.resume.complete();
        await Future.wait([restoring, recovering]);
      }
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('theme_mode'), 'light');
      expect(await db.pendingBackupSettings(), isNull);
    },
  );

  test('bundle preserves sealed vault bytes and key identities', () async {
    await db.insertVaultKey({
      'uuid': 'aee51533-0964-4f25-895d-003eb2706264',
      'salt': 'salt fixture',
      'kdf': 'parameters fixture',
      'wrapped': 'wrapped bytes fixture',
      'proof': 'sealed proof fixture',
      'created_at': 7,
    });
    await db.putSecret(
      uuid: '408882cc-3437-4af6-9aa3-092fc24fde84',
      keyId: 'aee51533-0964-4f25-895d-003eb2706264',
      sealed: 'sealed secret fixture',
      createdAt: 8,
    );
    final snapshot = await db.dump();
    await (await Backup.take()).writeBundle(output);
    await db.deleteVault();

    await restore(await Backup.read(output));

    expect((await db.dump())['vault_keys'], snapshot['vault_keys']);
    expect((await db.dump())['secrets'], snapshot['secrets']);
  });

  test(
    'preferences from a committed restore replay after SQLite reopens',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('language', 'de');
      await prefs.setBool('show_device_events', true);
      final snapshot = await db.dump();
      await db.replaceAll(
        snapshot,
        portableSettings: jsonEncode({'language': 'fr'}),
      );
      await db.close();
      expect(prefs.getString('language'), 'de');

      await SettingsProvider.recoverBackupSettings();

      expect(prefs.getString('language'), 'fr');
      expect(prefs.getBool('show_device_events'), isTrue);
      expect(await db.pendingBackupSettings(), isNull);
    },
  );

  test(
    'malformed scalar rows or preferences cannot replace the database',
    () async {
      await task('Current', []);
      final before = await db.dump();
      Backup altered(
        Map<String, List<Map<String, Object?>>> tables,
        Map<String, Object?> settings,
      ) => Backup(
        savedAt: DateTime(2026, 12, 18),
        schema: AppDatabase.backupSchema,
        tables: tables,
        settings: settings,
      );
      final badRow = {
        ...before,
        'tasks': [
          {
            ...before['tasks']!.single,
            'title': 'Invalid',
            'priority': 'urgent',
          },
        ],
      };

      await expectLater(
        restore(altered(badRow, {})),
        problem(BackupProblem.notCaldo),
      );
      await expectLater(
        restore(altered(before, {'language': true})),
        problem(BackupProblem.notCaldo),
      );
      expect(await db.dump(), before);
      expect(await db.pendingBackupSettings(), isNull);
    },
  );

  test(
    'bundle entries must name files referenced inside attachment storage',
    () async {
      await task('Current', [local]);
      await put(local, [7]);
      final snapshot = await db.dump();
      final manifest = jsonDecode((await Backup.take()).encode()) as Map;
      const traversal = '../external.txt';
      for (final entry in ['unreferenced/file.txt', traversal]) {
        final tables = {
          ...snapshot,
          if (entry == traversal)
            'tasks': [
              {
                ...snapshot['tasks']!.single,
                'attachments': jsonEncode([
                  const Attachment(
                    file: traversal,
                    name: 'External',
                    mime: 'text/plain',
                  ).toJson(),
                ]),
              },
            ],
        };
        await BackupBundle.write(
          output,
          {...manifest.cast<String, Object?>(), 'format': 2, 'tables': tables},
          {entry: copy(local)},
          fileLimit: Desktop.attachmentLimit,
        );

        await expectLater(Backup.read(output), problem(BackupProblem.notCaldo));
        expect(await copy(local).readAsBytes(), [7]);
      }
    },
  );

  test('a symlink cannot add an unrelated file to a bundle', () async {
    final outside = File(p.join(folder.path, 'outside.txt'));
    await outside.writeAsString('outside');
    await copy(invoice).parent.create();
    await Link(copy(invoice).path).create(outside.path);
    await task('Linked', [invoice]);
    await (await Backup.take()).writeBundle(output);
    final bundle = (await BackupBundle.read(
      output,
      fileLimit: Desktop.attachmentLimit,
    ))!;
    expect(bundle.files, isEmpty);
    expect((await Backup.read(output)).attachmentPreview(), [
      (name: invoice.name, state: BackupFileState.missing),
    ]);
    expect(await outside.readAsString(), 'outside');
  });

  test(
    'Android document operations hand off a file path and clean it up',
    () async {
      const channel = MethodChannel('caldo/backup');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? savedPath;
      String? openedPath;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'cache') return folder.path;
        final path = call.arguments['path'] as String;
        switch (call.method) {
          case 'save':
            savedPath = path;
            expect(call.arguments['name'], endsWith('.caldo'));
            await File(path).copy(output.path);
          case 'open':
            openedPath = path;
            await output.copy(path);
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await put(invoice, [4, 3, 2, 1]);
      await task('Saved', [invoice]);
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      expect(await Backup.save(settings), isTrue);
      expect(await File(savedPath!).exists(), isFalse);
      final backup = (await Backup.open())!;
      expect(backup.attachmentPreview().single.state, BackupFileState.bundled);
      await backup.close();
      expect(await File(openedPath!).exists(), isFalse);
    },
  );
}
