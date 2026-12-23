import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart' show TaskProvider;
import 'package:caldo/services/backup.dart';
import 'package:caldo/services/backup_bundle.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:caldo/services/sync.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

const _sourceTask = 'a0a00000-0000-4000-8000-000000000001';
const _sourceChild = 'a0a00000-0000-4000-8000-000000000002';
const _sourceGroup = 'a0a00000-0000-4000-8000-000000000003';
const _included = Attachment(
  file: 'a0a00000-0000-4000-8000-000000000004/receipt.pdf',
  name: 'Receipt',
  mime: 'application/pdf',
  size: 4,
);
const _missing = Attachment(
  file: 'a0a00000-0000-4000-8000-000000000005/photo.jpg',
  name: 'Photo',
  mime: 'image/jpeg',
);
const _bytes = [0, 3, 200, 255];

class _Destination extends FakeServer {
  _Destination({super.address});

  bool offline = false;
  final sent = <SyncRow>[];

  @override
  Future<void> ready() async {
    if (offline) throw const SocketException('offline');
  }

  @override
  Future<void> push(List<SyncRow> rows) async {
    sent.addAll(rows);
    await super.push(rows);
  }
}

Backup _source({int day = 19}) => Backup(
  savedAt: DateTime.utc(2026, 12, day),
  schema: 22,
  tables: {
    'lists': [
      {'id': 1, 'name': 'Copied group', 'created_at': 10, 'uuid': _sourceGroup},
    ],
    'tasks': [
      {
        ...Task(
          id: 1,
          listId: 1,
          title: 'Copied task',
          notes: 'Keep my notes',
          dueDate: CivilDate.tryParse('2011-12-30'),
          attachments: [_included, _missing],
          completedAt: 20,
          tickMark: 'old tick',
          createdAt: 10,
        ).toMap(),
        'uuid': _sourceTask,
        'agent': 'source worker',
        'agent_state': 'source state',
      },
      {
        ...const Task(
          id: 2,
          listId: 1,
          parentId: 1,
          title: 'Copied child',
          done: true,
          createdAt: 12,
        ).toMap(),
        'uuid': _sourceChild,
      },
    ],
    'completions': [
      {'id': 1, 'task_id': 1},
    ],
    'vault_keys': [
      {'id': 1, 'sealed': 'source encrypted key'},
    ],
    'secrets': [
      {'id': 1, 'sealed': 'source encrypted secret'},
    ],
    'special_days': [
      {'id': 1, 'name': 'Source special day'},
    ],
  },
  settings: {'theme': 'light'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  final db = AppDatabase.instance;
  final store = SyncStore(db);
  late _Destination destination;
  late Directory folder;
  late Directory files;

  String owner() => destination.keyFor(destination.account!);

  setUp(() async {
    await resetTestDatabase();
    destination = _Destination();
    folder = await Directory.systemTemp.createTemp('caldo-import-test-');
    files = await Directory(p.join(folder.path, 'attachments')).create();
  });

  tearDown(() async {
    await db.close();
    final directories = <Directory>[];
    await for (final entry in folder.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is Directory) {
        directories.add(entry);
      } else {
        await entry.delete();
      }
    }
    for (final directory in directories.reversed) {
      await directory.delete();
    }
    await folder.delete();
  });

  Future<void> bindDestination() =>
      store.adopt(owner(), user: destination.account!);

  Future<BackupCopyResult> save(
    BackupImport copy, {
    bool Function()? isCurrent,
  }) => copy.save(
    db: db,
    owner: owner(),
    isCurrent: isCurrent ?? () => true,
    root: files.path,
  );

  Future<File> bundle() async {
    final output = File(p.join(folder.path, 'source.caldo'));
    final payload = File(p.join(folder.path, 'payload.pdf'));
    await payload.writeAsBytes(_bytes);
    await BackupBundle.write(
      output,
      {...jsonDecode(_source().encode()) as Map<String, Object?>, 'format': 2},
      {_included.file: payload},
      fileLimit: 1024,
    );
    return output;
  }

  test(
    'copies approved data with fresh identities and keeps both sides',
    () async {
      await bindDestination();
      await db.insert(const Task(listId: 1, title: 'My task', createdAt: 10));
      final existing = await db.dump();
      final initial = (await store.outgoingPage(200)).rows;
      final onDevice = File(p.join(files.path, _included.file));
      await onDevice.parent.create();
      await onDevice.writeAsBytes([9, 8, 7]);
      final source = await bundle();
      final sourceBytes = await source.readAsBytes();

      final copy = (await Backup.read(source)).prepareImport();
      expect(
        (copy.groups, copy.tasks, copy.files, copy.skippedFiles),
        (1, 2, 1, 1),
      );
      expect(await db.dump(), existing);
      expect(await save(copy), BackupCopyResult.copied);

      final groups = await db.getLists();
      expect(groups, hasLength(2));
      expect(groups.first.id, 1);
      final imported = groups.singleWhere((g) => g.name == 'Copied group');
      expect(imported.id, isNot(1));
      final parent = await taskNamed('Copied task');
      final child = await taskNamed('Copied child');
      expect(parent.id, isNot(1));
      expect(parent.listId, imported.id);
      expect(child.listId, imported.id);
      expect(child.parentId, parent.id);
      expect(child.done, isTrue);
      expect(parent.notes, 'Keep my notes');
      expect(parent.dueDate.toString(), '2011-12-30');
      expect(parent.completedAt, isNull);
      expect(parent.tickMark, isNull);
      expect(parent.agent, isNull);
      expect(parent.agentState, isNull);
      final attachment = parent.attachments.single;
      expect(attachment.file, isNot(_included.file));
      expect(attachment.storageFolder, isNotNull);
      expect(attachment.name, _included.name);
      expect(
        await File(p.join(files.path, attachment.file)).readAsBytes(),
        _bytes,
      );
      expect(await onDevice.readAsBytes(), [9, 8, 7]);
      expect(await source.readAsBytes(), sourceBytes);

      final result = await db.dump();
      for (final key in [
        'completions',
        'secrets',
        'vault_keys',
        'special_days',
      ]) {
        expect(result[key], existing[key], reason: key);
      }
      expect(
        result['tasks']!.firstWhere((row) => row['title'] == 'My task'),
        existing['tasks']!.single,
      );
      final oldIds = initial.map((row) => row.uuid).toSet();
      final added = ((await store.outgoingPage(
        200,
      )).rows).where((row) => !oldIds.contains(row.uuid));
      expect(
        added.map((row) => row.table),
        unorderedEquals(['lists', 'tasks', 'tasks']),
      );
      expect(
        added.map((row) => row.uuid),
        isNot(contains(anyOf(_sourceTask, _sourceChild, _sourceGroup))),
      );

      await Sync(store, server: destination).run();
      expect((await store.outgoingPage(200)).rows, isEmpty);
      final storage = FakeFiles();
      final oldKey = _included.storageKey!;
      storage.kept[oldKey] = (Uint8List.fromList([9, 8, 7]), DateTime.now());
      await FileSync(db, dir: () => files.path).carry(storage, owner());
      expect(
        storage.kept.keys,
        unorderedEquals([oldKey, attachment.storageKey]),
      );
      expect(storage.kept[oldKey]!.$1, [9, 8, 7]);
      expect(storage.kept[attachment.storageKey]!.$1, _bytes);
    },
  );

  test(
    'wrong server, wrong user and unclaimed store leave all rows alone',
    () async {
      final copy = Backup.decode(_source().encode()).prepareImport();
      final initial = await db.dump();
      expect(await save(copy), BackupCopyResult.wrongAccount);
      await store.adopt('me', user: 'me');
      expect(await save(copy), BackupCopyResult.wrongAccount);
      final otherServer = FakeServer(address: 'https://other.example');
      final otherOwner = otherServer.keyFor('me');
      await store.adopt(otherOwner, user: 'me', confirmLegacy: true);
      expect(await save(copy), BackupCopyResult.wrongAccount);
      destination = _Destination(address: otherServer.address)
        ..account = 'someone-else';
      expect(await save(copy), BackupCopyResult.wrongAccount);
      expect(await store.state(), (otherOwner, 0));
      expect(await db.dump(), initial);
      expect(await files.list().isEmpty, isTrue);
    },
  );

  test(
    'interrupted staging and a session change roll back, then retry once',
    () async {
      await bindDestination();
      final source = await bundle();
      final original = await source.readAsBytes();
      final copy = (await Backup.read(source)).prepareImport();
      final existing = await db.dump();
      await source.writeAsBytes([0, 0]);
      await expectLater(save(copy), throwsA(isA<BackupException>()));
      expect(await db.dump(), existing);
      expect(await files.list().isEmpty, isTrue);

      await source.writeAsBytes(original);
      var checks = 0;
      expect(
        await save(copy, isCurrent: () => ++checks < 3),
        BackupCopyResult.wrongAccount,
      );
      expect(checks, 3);
      expect(await db.dump(), existing);
      expect(await files.list().isEmpty, isTrue);
      expect(
        await files
            .list()
            .where((e) => p.basename(e.path).startsWith('.caldo-copy-'))
            .isEmpty,
        isTrue,
      );

      expect(await save(copy), BackupCopyResult.copied);
      await db.close();
      expect(
        await save((await Backup.read(source)).prepareImport()),
        BackupCopyResult.alreadyCopied,
      );
      expect(await allTasks(), hasLength(2));
      expect(await files.list().length, 1);
    },
  );

  test('restore only retires receipts for copies it removes', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsProvider();
    final provider = TaskProvider();
    addTearDown(settings.dispose);
    addTearDown(provider.dispose);
    await bindDestination();
    await db.insert(const Task(listId: 1, title: 'My task', createdAt: 10));
    final before = Backup.decode((await Backup.take()).encode());
    final source = await bundle();
    final sourceBytes = await source.readAsBytes();
    final copy = (await Backup.read(source)).prepareImport();
    expect(await save(copy), BackupCopyResult.copied);
    final after = Backup.decode((await Backup.take()).encode());
    final firstAttachment = (await taskNamed('Copied task')).attachments.single;

    await expectLater(
      db.replaceAll(
        before.tables,
        publishFiles: () {
          throw const FileSystemException('publication interrupted');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    await db.close();
    expect(await save(copy), BackupCopyResult.alreadyCopied);
    expect(await db.dump(), after.tables);

    await after.restore(settings, provider);
    await db.close();
    expect(await save(copy), BackupCopyResult.alreadyCopied);
    expect(await db.dump(), after.tables);

    // A surviving task still belongs to the copy after moving groups.
    await db.replaceAll({
      ...before.tables,
      'tasks': [
        ...before.tables['tasks']!,
        for (final row in after.tables['tasks']!)
          if (row['title'] == 'Copied task') {...row, 'list_id': 1},
      ],
    });
    expect(await save(copy), BackupCopyResult.alreadyCopied);

    await before.restore(settings, provider);
    expect(await db.dump(), before.tables);
    expect(await store.state(), (owner(), 0));
    await db.close();
    expect(await save(copy), BackupCopyResult.copied);
    expect(
      (await allTasks()).map((t) => t.title),
      unorderedEquals(['My task', 'Copied task', 'Copied child']),
    );
    final secondAttachment = (await taskNamed(
      'Copied task',
    )).attachments.single;
    expect(secondAttachment.file, isNot(firstAttachment.file));
    expect(await source.readAsBytes(), sourceBytes);
    await db.close();
    expect(await save(copy), BackupCopyResult.alreadyCopied);
  });

  test(
    'an offline legacy copy syncs only new scoped rows after reconnect',
    () async {
      await bindDestination();
      final sync = Sync(store, server: destination);
      await sync.run();
      expect((await store.outgoingPage(200)).rows, isEmpty);
      destination.sent.clear();
      destination.offline = true;
      final copy = Backup.decode(_source().encode()).prepareImport();
      expect((copy.files, copy.skippedFiles), (0, 2));
      expect(await save(copy), BackupCopyResult.copied);
      expect((await taskNamed('Copied task')).attachments, isEmpty);
      expect(await sync.run(), isFalse);
      expect(sync.error.value, isA<SocketException>());
      expect(destination.sent, isEmpty);
      expect((await store.outgoingPage(200)).rows, hasLength(3));

      await db.close();
      expect(
        await save(Backup.decode(_source(day: 20).encode()).prepareImport()),
        BackupCopyResult.alreadyCopied,
      );
      destination.offline = false;
      await sync.run();
      expect(sync.error.value, isNull);
      expect(
        destination.sent.map((row) => row.table),
        unorderedEquals(['lists', 'tasks', 'tasks']),
      );
      expect(
        destination.sent.map((row) => row.uuid),
        isNot(contains(anyOf(_sourceTask, _sourceChild, _sourceGroup))),
      );
      expect((await store.outgoingPage(200)).rows, isEmpty);
    },
  );
}
