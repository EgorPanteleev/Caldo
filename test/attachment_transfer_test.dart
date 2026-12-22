import 'dart:io';
import 'dart:typed_data';

import 'package:caldo/services/attachment_transfer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late Directory folder;
  late File copy;
  late _Store store;
  late bool active;
  late AttachmentTransfer transfer;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('caldo_transfer_test_');
    folder = Directory('${root.path}/attachment');
    copy = File('${folder.path}/copy');
    store = _Store();
    active = true;
    transfer = AttachmentTransfer(store, root.path, () => active);
  });

  tearDown(() async {
    if (await copy.exists()) await copy.delete();
    if (await folder.exists()) await folder.delete();
    await root.delete();
  });

  test('upload respects its reserved length and current reference', () async {
    await folder.create();
    await copy.writeAsBytes([1, 2]);
    var referenced = true;
    Future<bool> upload(int reserved) => transfer.upload(
      'attachment',
      copy,
      'application/octet-stream',
      reserved,
      stillReferenced: () async => referenced,
    );

    expect(await upload(1), isTrue);
    expect(store.uploaded, isNull);
    referenced = false;
    expect(await upload(2), isTrue);
    expect(store.uploaded, isNull);
    active = false;
    expect(await upload(2), isFalse);
    expect(store.uploaded, isNull);
    active = true;
    referenced = true;
    expect(await upload(2), isTrue);
    expect(store.uploaded, [1, 2]);
  });

  test(
    'a staged download publishes only through the reference check',
    () async {
      var allowPublish = false;
      Future<bool> download() => transfer.download(
        'attachment',
        copy,
        2,
        expected: 2,
        publish: (install) async => allowPublish && install(),
      );

      expect(await download(), isFalse);
      expect(await root.list().toList(), isEmpty);
      allowPublish = true;
      expect(await download(), isTrue);
      expect(await copy.readAsBytes(), [1, 2]);
      expect(await root.list().map((entry) => entry.path).toList(), [
        folder.path,
      ]);
    },
  );

  test('an oversized download never invokes publication', () async {
    await expectLater(
      transfer.download(
        'attachment',
        copy,
        1,
        expected: null,
        publish: (_) async => fail('The byte reservation was exceeded.'),
      ),
      throwsA(isA<FileRefused>()),
    );
    expect(await root.list().toList(), isEmpty);
  });
}

class _Store implements FileStore {
  Uint8List? uploaded;

  @override
  Stream<List<int>> get(String key) => Stream.fromIterable([
    [1],
    [2],
  ]);

  @override
  Future<FileProbe> probe(String key, {int? offset}) async =>
      const FilePresent(2);

  @override
  Future<void> put(String key, Uint8List payload, String mime) async {
    uploaded = payload;
  }
}
