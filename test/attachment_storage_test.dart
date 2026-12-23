import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/attachment_storage.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

import 'support/test_db.dart';

void main() {
  setUpAll(initTestDatabase);

  test(
    'legacy Storage searches one UUID, streams old objects and uploads create-only',
    () async {
      const key = 'aa000000-0000-4000-8000-000000000001';
      const other = 'aa000000-0000-4000-8000-000000000002';
      const missing = 'aa000000-0000-4000-8000-000000000003';
      const owner = 'aa000000-0000-4000-8000-000000000004';
      final requests = <(String, String)>[];
      final client = SupabaseClient(
        'http://127.0.0.1:1',
        'fixture',
        accessToken: () async => 'session',
        httpClient: MockClient((request) async {
          final path = request.url.path;
          requests.add((request.method, path));
          expect(request.headers['authorization'], 'Bearer session');
          if (path.startsWith('/storage/v1/object/info/')) {
            return _json({'message': 'Unsupported route'}, 404);
          }
          if (path == '/storage/v1/object/list/attachments') {
            final query = jsonDecode(request.body) as Map<String, Object?>;
            expect(query['prefix'], owner);
            expect(query['limit'], 2);
            expect(query['offset'], 0);
            final matches = switch (query['search']) {
              key => [
                {'name': 'prefix-$key', 'id': 'elsewhere'},
                {'name': key, 'id': 'legacy-file'},
              ],
              other => [
                {
                  'name': other,
                  'id': 'file',
                  'metadata': {'size': '7'},
                },
              ],
              missing => [],
              _ => fail('Unexpected Storage search'),
            };
            return _json(matches);
          }
          if (request.method == 'GET' && path.endsWith('/$key')) {
            return http.Response.bytes([1, 2, 3], 200);
          }
          if (request.method == 'GET' && path.endsWith('/$missing')) {
            return _json({
              'error': 'Not found',
              'message': 'Missing object',
            }, 400);
          }
          expect(request.method, 'POST');
          expect(path, '/storage/v1/object/attachments/$owner/$other');
          expect(request.headers['x-upsert'], 'false');
          expect(request.body, contains('content-type: text/plain'));
          expect(request.body, contains('check payload'));
          return _json({'Key': 'attachments/$owner/$other'});
        }),
      );
      addTearDown(client.dispose);
      final files = AttachmentStorage(
        client.storage.from('attachments'),
        owner,
      );

      for (final candidate in [key, other, missing]) {
        expect(
          await files.probe(candidate),
          isA<FileProbeMore>().having((page) => page.offset, 'offset', 0),
        );
      }
      expect(
        await files.probe(key, offset: 0),
        isA<FilePresent>().having((file) => file.bytes, 'bytes', isNull),
      );
      expect(
        await files.probe(other, offset: 0),
        isA<FilePresent>().having((file) => file.bytes, 'bytes', 7),
      );
      expect(await files.probe(missing, offset: 0), isA<FileAbsent>());
      expect(await files.get(key).expand((chunk) => chunk).toList(), [1, 2, 3]);
      await expectLater(files.get(missing), emitsError(isA<FileRefused>()));
      await files.put(
        other,
        Uint8List.fromList(utf8.encode('check payload')),
        'text/plain',
      );
      expect(requests, [
        for (final candidate in [key, other, missing])
          ('GET', '/storage/v1/object/info/attachments/$owner/$candidate'),
        for (var i = 0; i < 3; i++)
          ('POST', '/storage/v1/object/list/attachments'),
        ('GET', '/storage/v1/object/attachments/$owner/$key'),
        ('GET', '/storage/v1/object/attachments/$owner/$missing'),
        ('POST', '/storage/v1/object/attachments/$owner/$other'),
      ]);
    },
  );

  for (final exists in [true, false]) {
    test(
      exists
          ? 'legacy lookup resumes after a full pass and finds the exact key'
          : 'legacy lookup uploads only after resumed search confirms absence',
      () async {
        const owner = 'aa000000-0000-4000-8000-000000000004';
        const scope = '["loopback","owner"]';
        final db = AppDatabase.named('legacy-lookup-$exists.db');
        final home = await Directory.systemTemp.createTemp('caldo-lookup-test');
        addTearDown(() async {
          await db.close();
          await home.delete(recursive: true);
        });
        await SyncStore(db).adopt(scope, user: 'owner');
        final copies = [
          for (var i = 100; i < 199; i++)
            Attachment(
              file: '${_key(i)}/copy',
              name: 'copy',
              mime: 'text/plain',
            ),
        ];
        await db.insert(
          Task(listId: 1, title: 'Files', createdAt: 1, attachments: copies),
        );
        final raw = await db.database;
        await raw.transaction((txn) async {
          await txn.update('sync_state', {'applying': 1});
          await txn.update('tasks', {'dirty': 0});
          await txn.update('sync_state', {'applying': 0});
        });

        final target = copies.last.storageKey!;
        final targetFile = File('${home.path}/${copies.last.file}');
        if (!exists) {
          await targetFile.parent.create();
          await targetFile.writeAsString('upload');
          // This journal can already exist on a development build. Add the
          // lookup fields without losing its account or inventory cursor.
          await AttachmentScan(db).start(scope);
          await raw.execute(
            'ALTER TABLE attachment_scan DROP COLUMN lookup_key',
          );
          await raw.execute(
            'ALTER TABLE attachment_scan DROP COLUMN lookup_offset',
          );
          await db.close();
        }

        final offsets = <int>[];
        final transfers = <String>[];
        var requests = 0;
        var interrupt = exists;
        final client = SupabaseClient(
          'http://127.0.0.1:1',
          'fixture',
          accessToken: () async => 'session',
          httpClient: MockClient((request) async {
            requests++;
            final path = request.url.path;
            if (path.startsWith(
              '/storage/v1/object/info/attachments/$owner/',
            )) {
              final key = request.url.pathSegments.last;
              if (key == target) {
                return _json({'message': 'Unsupported route'}, 404);
              }
              return _json({
                'id': key,
                'version': '1',
                'name': '$owner/$key',
                'bucket_id': 'attachments',
                'created_at': '2026-01-01',
                'size': FileSync.largest + 1,
              });
            }
            if (path == '/storage/v1/object/list/attachments') {
              final query = jsonDecode(request.body) as Map<String, Object?>;
              expect(query['prefix'], owner);
              expect(query['limit'], 2);
              expect(query['search'], target);
              final offset = query['offset'] as int;
              offsets.add(offset);
              if (offset == 0) {
                return _json([
                  {'name': '00-$target', 'id': 'first'},
                  {'name': '01-$target', 'id': 'second'},
                ]);
              }
              expect(offset, 2);
              if (interrupt) {
                interrupt = false;
                throw const SocketException(
                  'Interrupted before reading page 2',
                );
              }
              return _json([
                if (exists)
                  {
                    'name': target,
                    'id': 'exact',
                    'metadata': {'size': 3},
                  }
                else
                  {'name': '02-$target', 'id': 'another'},
              ]);
            }
            expect(path, '/storage/v1/object/attachments/$owner/$target');
            transfers.add(request.method);
            if (exists) return http.Response.bytes([1, 2, 3], 200);
            expect(request.headers['x-upsert'], 'false');
            expect(request.body, contains('upload'));
            return _json({'Key': 'attachments/$owner/$target'});
          }),
        );
        addTearDown(client.dispose);
        Future<FilePass> pass() => FileSync(db, dir: () => home.path).carry(
          AttachmentStorage(client.storage.from('attachments'), owner),
          scope,
        );

        expect(await pass(), (changed: false, more: true, interruption: null));
        expect(requests, FileSync.lookupsPerPass);
        expect(offsets, [0]);
        expect(transfers, isEmpty);
        final held = (await (await db.database).query(
          'attachment_scan',
        )).single;
        expect(held['lookup_offset'], 2);
        expect(held['lookup_key'], target);
        await db.close();

        if (exists) {
          final interrupted = await pass();
          expect(interrupted.interruption, isA<SocketException>());
          expect(transfers, isEmpty);
          expect(await targetFile.exists(), isFalse);
          await db.close();
        }

        final done = await pass();
        expect(done, (changed: exists, more: false, interruption: null));
        expect(offsets, [0, if (exists) 2, 2]);
        expect(transfers, [exists ? 'GET' : 'POST']);
        expect(requests, FileSync.lookupsPerPass + (exists ? 3 : 2));
        if (exists) expect(await targetFile.readAsBytes(), [1, 2, 3]);
      },
    );
  }
}

String _key(int i) =>
    'aa000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'Content-Type': 'application/json'},
);
