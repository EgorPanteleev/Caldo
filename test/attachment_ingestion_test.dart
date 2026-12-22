import 'dart:io';

import 'package:caldo/services/attachment_ingestion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('caldo_ingestion'));
  tearDown(() => root.deleteSync(recursive: true));

  LocalAttachmentInput input(
    String name,
    int size,
    Future<LocalAttachmentReader> Function() open,
  ) => (name: name, mime: 'text/plain', length: () async => size, open: open);

  Future<LocalAttachmentReader> reader(
    List<List<int>> chunks, {
    bool interrupted = false,
    void Function()? onClose,
  }) async {
    final bytes = chunks.iterator;
    return (
      read: (int _) async {
        if (bytes.moveNext()) return bytes.current;
        if (interrupted) throw const FileSystemException('Read interrupted');
        return <int>[];
      },
      close: () async => onClose?.call(),
    );
  }

  test(
    'a mixed batch preserves accepted copies and cleans failed copies',
    () async {
      var closedGrowingRead = false;
      final picked = await ingestAttachments(
        [
          input(
            'known-large',
            5,
            () => throw StateError('Must skip the stream'),
          ),
          input(
            'first.txt',
            4,
            () => reader([
              [1, 2],
              [3, 4],
            ]),
          ),
          input(
            'interrupted',
            4,
            () => reader([
              [1],
            ], interrupted: true),
          ),
          input(
            'grew',
            2,
            () => reader(
              [
                [1, 2],
                [3, 4, 5],
              ],
              interrupted: true,
              onClose: () => closedGrowingRead = true,
            ),
          ),
          input(
            'last.txt',
            3,
            () => reader([
              [5],
            ]),
          ),
        ],
        into: root.path,
        limit: 4,
      );

      expect(closedGrowingRead, isTrue);
      expect(picked.tooBig, ['known-large', 'grew']);
      expect(picked.attached.map((a) => a.name), ['first.txt', 'last.txt']);
      expect(picked.attached.map((a) => a.size), [4, 1]);
      expect(picked.attached.every((a) => a.mime == 'text/plain'), isTrue);
      expect(root.listSync(), hasLength(2));
      expect(
        File(p.join(root.path, picked.attached.first.file)).readAsBytesSync(),
        [1, 2, 3, 4],
      );
    },
  );

  test(
    'storage names stay in their own folder and display names survive',
    () async {
      const malformed = ['..', ' ', 'a/b\\c\x00.txt'];
      final picked = await ingestAttachments([
        for (final name in malformed) input(name, 0, () => reader([])),
      ], into: root.path);

      expect(picked.attached.map((a) => a.name), malformed);
      expect(picked.attached.map((a) => p.basename(a.file)), [
        'file',
        'file',
        'a_b_c_.txt',
      ]);
      expect(
        picked.attached.map((a) => p.dirname(a.file)).toSet(),
        hasLength(3),
      );
      expect(
        picked.attached.every(
          (a) => File(p.join(root.path, a.file)).existsSync(),
        ),
        isTrue,
      );
    },
  );

  test('an empty batch leaves storage untouched', () async {
    final store = p.join(root.path, 'attachments');
    final picked = await ingestAttachments([], into: store);
    expect(picked.attached, isEmpty);
    expect(picked.tooBig, isEmpty);
    expect(Directory(store).existsSync(), isFalse);
  });
}
