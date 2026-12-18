import 'dart:convert';
import 'dart:typed_data';

import 'package:caldo/services/attachment_storage.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  test(
    'legacy Storage searches one UUID, streams old objects and retains upsert',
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
          expect(request.headers['x-upsert'], 'true');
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

      expect(await files.probe(key), (bytes: null));
      expect(await files.probe(other), (bytes: 7));
      expect(await files.probe(missing), isNull);
      expect(await files.get(key).expand((chunk) => chunk).toList(), [1, 2, 3]);
      await expectLater(files.get(missing), emitsError(isA<FileRefused>()));
      await files.put(
        other,
        Uint8List.fromList(utf8.encode('check payload')),
        'text/plain',
      );
      expect(requests, [
        for (var i = 0; i < 3; i++)
          ('POST', '/storage/v1/object/list/attachments'),
        ('GET', '/storage/v1/object/attachments/$owner/$key'),
        ('GET', '/storage/v1/object/attachments/$owner/$missing'),
        ('POST', '/storage/v1/object/attachments/$owner/$other'),
      ]);
    },
  );

  test('an ambiguous full search page cannot authorize an upload', () async {
    final client = SupabaseClient(
      'http://127.0.0.1:1',
      'fixture',
      accessToken: () async => 'session',
      httpClient: MockClient(
        (request) async => _json([
          {'name': 'prefix-key', 'id': 'first'},
          {'name': 'second-key', 'id': 'second'},
        ]),
      ),
    );
    addTearDown(client.dispose);
    final files = AttachmentStorage(
      client.storage.from('attachments'),
      'owner',
    );
    await expectLater(files.probe('key'), throwsA(isA<FileRefused>()));
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'Content-Type': 'application/json'},
);
