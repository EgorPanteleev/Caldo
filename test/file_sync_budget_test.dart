import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

const _owner = '["https://attachments.test","me"]';

void main() {
  setUpAll(initTestDatabase);
  late _Device phone;
  late _Storage cloud;
  var number = 0;

  setUp(() async {
    phone = _Device(AppDatabase.named('transfer-${number++}.db'));
    cloud = _Storage();
    await SyncStore(phone.db).adopt(_owner, user: 'me');
    addTearDown(phone.close);
  });

  test(
    'large inventories probe at most 100 exact references per pass',
    () async {
      final raw = await phone.db.database;
      final seed = raw.batch();
      for (var i = 1; i <= 2001; i++) {
        seed.insert(
          'tasks',
          Task(
            listId: 1,
            title: 'Reference $i',
            createdAt: i,
            attachments: [_attachment(i)],
          ).toMap(),
        );
        cloud.set(_attachment(3000 + i));
      }
      await seed.commit(noResult: true);
      await phone.settleRows();

      final first = await phone.pass(cloud);
      expect(first, (changed: false, more: true, interruption: null));
      expect(cloud.probes, [for (var i = 1; i <= 100; i++) _key(i)]);
      await phone.db.close();
      expect((await phone.sync.carry(cloud, 'other server')).more, isFalse);
      expect(cloud.probes, hasLength(100));

      for (var start = 100; start < 2001; start += 100) {
        final pass = await phone.pass(cloud);
        expect(pass.interruption, isNull);
        final count = (2001 - start).clamp(0, 100);
        expect(cloud.probes, hasLength(start + count));
        expect(pass.more, start + count < 2001);
      }
      expect(cloud.probes.toSet(), hasLength(2001));
      expect(cloud.puts, isEmpty);
      expect(cloud.downloads, isEmpty);
      expect(cloud.objects, hasLength(2001));
    },
    // The full inventory checkpoints thousands of references on disk.
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a paused task offset survives reopen and revisits newly attached and dormant copies',
    () async {
      final refs = [for (var i = 1; i <= 104; i++) _attachment(i)];
      final task = await phone.attach(refs);
      expect((await phone.pass(cloud)).more, isTrue);
      expect(cloud.probes, hasLength(100));

      await phone.db.close();
      cloud.set(refs.first);
      cloud.set(_attachment(105));
      cloud.set(_attachment(106));
      await phone.db.update(
        task.copyWith(attachments: [_attachment(105), ...refs]),
      );
      await phone.attach([_attachment(106)]);
      await phone.settleRows();
      expect(
        (await phone.pass(cloud)).more,
        isTrue,
        reason: 'needs a fresh scan',
      );
      expect(cloud.probes.last, _key(104));
      expect(cloud.downloads, isEmpty);

      await phone.untilFinished(cloud);
      expect(cloud.downloads, [_key(105), _key(1), _key(106)]);
      expect(await phone.file(105).readAsBytes(), [7]);
      expect(await phone.file(1).readAsBytes(), [7]);
      expect(await phone.file(106).readAsBytes(), [7]);
    },
  );

  test(
    'a fresh byte budget admits a maximum-size file without blocking later transfers',
    () async {
      await phone.attach([for (var i = 1; i <= 9; i++) _attachment(i)]);
      await phone.write(1, 1);
      await phone.write(2, FileSync.largest);
      await phone.write(3, FileSync.largest + 1);
      for (var i = 4; i <= 9; i++) {
        await phone.write(i, 1);
      }

      expect((await phone.pass(cloud)).more, isTrue);
      expect(cloud.puts, [(_key(1), 1)]);
      await phone.db.close();

      expect((await phone.pass(cloud)).more, isTrue);
      expect(cloud.puts.last, (_key(2), FileSync.largest));
      final prior = cloud.puts.length;
      expect((await phone.pass(cloud)).more, isTrue);
      expect(cloud.puts.skip(prior), [
        for (var i = 4; i <= 7; i++) (_key(i), 1),
      ]);
      await phone.untilFinished(cloud);
      expect(cloud.puts.skip(prior), [
        for (var i = 4; i <= 9; i++) (_key(i), 1),
      ]);
      expect(cloud.objects.containsKey(_key(3)), isFalse);
    },
  );

  test(
    'a legacy size-free download admits 50 MiB and bounds an oversized stream',
    () async {
      final max = FileSync.largest;
      await phone.attach([for (var i = 1; i <= 4; i++) _attachment(i)]);
      cloud.set(_attachment(1), bytes: max, unknownSize: true);
      cloud.set(_attachment(2), bytes: max + 1);
      cloud.set(_attachment(3), bytes: max + 1, unknownSize: true);
      cloud.set(_attachment(4), bytes: 0);
      var pass = await phone.pass(cloud);
      expect(pass.changed, isTrue);
      expect(await phone.file(1).length(), max);
      expect(cloud.downloads, [_key(1)]);

      pass = await phone.pass(cloud);
      expect(pass.interruption, isNull);
      expect(await phone.file(2).exists(), isFalse);
      expect(await phone.file(3).exists(), isFalse);
      expect(cloud.downloads, [_key(1), _key(3)]);
      expect(phone.parts, isEmpty);

      await phone.untilFinished(cloud);
      expect(await phone.file(4).length(), 0);
      expect(cloud.downloads, [_key(1), _key(3), _key(4)]);
    },
  );

  test(
    'lost upload reply and interrupted download resume without replacing a copy',
    () async {
      await phone.attach([_attachment(1), _attachment(2), _attachment(3)]);
      await phone.write(1, 3);
      await phone.write(2, 4);
      cloud.set(_attachment(3), bytes: 4);
      cloud.lostUpload = _key(2);
      cloud.cutDownload = _key(3);

      var pass = await phone.pass(cloud);
      expect(pass.interruption, isA<SocketException>());
      expect(cloud.puts, [(_key(1), 3), (_key(2), 4)]);
      await phone.db.close();

      pass = await phone.pass(cloud);
      expect(pass.interruption, isA<SocketException>());
      expect(cloud.probes, [_key(1), _key(2), _key(2), _key(3)]);
      expect(await phone.file(3).exists(), isFalse);
      expect(phone.parts, isEmpty);
      await phone.db.close();

      pass = await phone.pass(cloud);
      expect(pass, (changed: true, more: false, interruption: null));
      expect(await phone.file(3).readAsBytes(), [7, 7, 7, 7]);
      expect(cloud.downloads, [_key(3), _key(3)]);
      expect(cloud.puts, hasLength(2));
    },
  );

  test(
    'restore publication wins while a download and sweep share the same root',
    () async {
      await phone.attach([_attachment(1)]);
      cloud.set(_attachment(1));
      final paused = Completer<void>();
      final proceed = Completer<void>();
      cloud.beforeDownload = () async {
        paused.complete();
        await proceed.future;
      };
      addTearDown(() {
        if (!proceed.isCompleted) proceed.complete();
      });
      final pack = await phone.db.dump();
      final pending = phone.pass(cloud);
      await paused.future;

      final local = phone.file(1);
      await phone.db.replaceAll(
        pack,
        publishFiles: () {
          local.parent.createSync();
          local.writeAsStringSync('from backup');
        },
      );
      final attachments = Attachments.instance;
      final previous = attachments.dir;
      attachments.dir = phone.root.path;
      addTearDown(() => attachments.dir = previous);
      await phone.db.withTaskSnapshot(
        (tasks) => attachments.sweepAgainst(tasks),
      );

      proceed.complete();
      final pass = await pending;
      expect(pass, (changed: false, more: true, interruption: null));
      expect(await local.readAsString(), 'from backup');
      expect(phone.parts, isEmpty);
      cloud.beforeDownload = null;
      await phone.untilFinished(cloud);
      expect(cloud.downloads, [_key(1)]);
    },
  );

  test(
    'foreground continuation resumes files without another row pull',
    () async {
      await phone.attach([
        for (var i = 1; i <= 5; i++) _attachment(i),
      ], settled: false);
      for (var i = 1; i <= 5; i++) {
        await phone.write(i, 1);
      }
      final server = _Server(cloud);
      final sync = Sync(
        SyncStore(phone.db),
        server: server,
        files: phone.sync,
        continueFiles: true,
      );
      addTearDown(sync.drain);
      final done = Completer<void>();
      cloud.afterUpload = () {
        if (cloud.puts.length == 5) done.complete();
      };
      await sync.run();
      await sync.carried;
      expect(cloud.puts, hasLength(4));
      expect(sync.attachmentWorkPending, isTrue);
      final pulls = server.pulls;
      await done.future.timeout(const Duration(seconds: 10));
      await sync.carried;
      expect(sync.attachmentWorkPending, isFalse);
      expect(server.pulls, pulls);
    },
  );

  test(
    'a detached download cannot publish, and dirty local rows cannot upload',
    () async {
      final task = await phone.attach([_attachment(1)]);
      cloud.set(_attachment(1));
      cloud.beforeDownload = () async {
        await phone.db.update(task.copyWith(attachments: []));
      };
      await phone.untilFinished(cloud);
      expect(await phone.file(1).exists(), isFalse);
      expect(cloud.objects.containsKey(_key(1)), isTrue);
      expect(phone.parts, isEmpty);

      await phone.write(2, 1);
      await phone.attach([_attachment(2)], settled: false);
      await phone.untilFinished(cloud);
      expect(cloud.puts, isEmpty);
      await phone.settleRows();
      await phone.untilFinished(cloud);
      expect(cloud.puts, [(_key(2), 1)]);
    },
  );
}

String _key(int i) =>
    'aa000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';

Attachment _attachment(int i) =>
    Attachment(file: '${_key(i)}/copy', name: 'copy', mime: 'text/plain');

class _Device {
  _Device(this.db);

  final AppDatabase db;
  final root = Directory.systemTemp.createTempSync('caldo-file-budget');
  FileSync get sync => FileSync(db, dir: () => root.path);

  File file(int i) => File('${root.path}/${_attachment(i).file}');
  Iterable<FileSystemEntity> get parts =>
      root.listSync().where((entry) => entry.path.contains('.caldo-transfer-'));

  Future<void> close() async {
    await db.close();
    await root.delete(recursive: true);
  }

  Future<void> write(int i, int bytes) async {
    final copy = file(i);
    await copy.parent.create();
    final handle = await copy.open(mode: FileMode.writeOnly);
    try {
      await handle.truncate(bytes);
    } finally {
      await handle.close();
    }
  }

  Future<Task> attach(List<Attachment> refs, {bool settled = true}) async {
    final task = await db.insert(
      Task(listId: 1, title: 'Files', createdAt: 1, attachments: refs),
    );
    if (settled) await settleRows();
    return task;
  }

  Future<void> settleRows() async {
    final database = await db.database;
    await database.transaction((txn) async {
      await txn.update('sync_state', {'applying': 1});
      await txn.update('tasks', {'dirty': 0});
      await txn.update('sync_state', {'applying': 0});
    });
  }

  Future<FilePass> pass(_Storage cloud) => sync.carry(cloud, _owner);

  Future<void> untilFinished(_Storage cloud) async {
    for (var i = 0; i < 10; i++) {
      final result = await pass(cloud);
      expect(result.interruption, isNull);
      if (!result.more) return;
    }
    fail('The attachment window never finished');
  }
}

class _Storage implements FileStore {
  final objects = <String, ({int bytes, bool unknown})>{};
  final probes = <String>[];
  final puts = <(String, int)>[];
  final downloads = <String>[];
  Future<void> Function()? beforeDownload;
  void Function()? afterUpload;
  String? lostUpload;
  String? cutDownload;

  void set(Attachment copy, {int bytes = 1, bool unknownSize = false}) {
    objects[copy.storageKey!] = (bytes: bytes, unknown: unknownSize);
  }

  @override
  Future<FileProbe> probe(String key, {int? offset}) async {
    probes.add(key);
    final object = objects[key];
    return object == null
        ? const FileAbsent()
        : FilePresent(object.unknown ? null : object.bytes);
  }

  @override
  Future<void> put(String key, Uint8List payload, String mime) async {
    puts.add((key, payload.length));
    objects[key] = (bytes: payload.length, unknown: false);
    afterUpload?.call();
    if (key == lostUpload) {
      lostUpload = null;
      throw const SocketException('Lost the upload reply');
    }
  }

  @override
  Stream<List<int>> get(String key) async* {
    downloads.add(key);
    await beforeDownload?.call();
    if (key == cutDownload) {
      cutDownload = null;
      yield [7, 7];
      throw const SocketException('Download stopped midstream');
    }
    var remaining = objects[key]!.bytes;
    const blockSize = 64 * 1024;
    final block = Uint8List(blockSize)..fillRange(0, blockSize, 7);
    while (remaining >= blockSize) {
      yield block;
      remaining -= blockSize;
    }
    if (remaining > 0) yield Uint8List.sublistView(block, 0, remaining);
  }
}

class _Server extends FakeServer {
  _Server(this.files) : super(address: 'https://attachments.test');

  @override
  final FileStore files;
  int pulls = 0;

  @override
  Future<List<SyncRow>> pull(int since, int page) async {
    pulls++;
    return super.pull(since, page);
  }
}
