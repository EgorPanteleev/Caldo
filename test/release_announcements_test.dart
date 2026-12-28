import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/release_announcements.dart';
import 'package:flutter_test/flutter_test.dart';

String _event(Object? value) =>
    'event: put\r\ndata: ${jsonEncode({'path': '/', 'data': value})}\r\n\r\n';

String _publication(int revision, List<dynamic> releases) =>
    _event(jsonEncode({'revision': revision, 'releases': releases}));

void main() {
  test(
    'a connection receives the retained catalog and changes on one stream',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var connections = 0;
      final current = [
        {
          'tag_name': 'v2.10.2+123',
          'body': 'A fix',
          'assets': [
            {
              'name': 'Caldo-arm64.apk',
              'browser_download_url':
                  'https://github.com/EgorPanteleev/Caldo/releases/download/v2.10.2%2B123/Caldo-arm64.apk',
            },
          ],
        },
      ];
      server.listen((request) async {
        connections++;
        expect(request.uri.path, '/updates/v1.json');
        expect(
          request.headers.value(HttpHeaders.acceptHeader),
          'text/event-stream',
        );
        request.response
          ..headers.contentType = ContentType('text', 'event-stream')
          ..write(_publication(4, current))
          ..write('event: keep-alive\r\ndata: null\r\n\r\n')
          ..write(_publication(5, []));
        await request.response.close();
      });

      final endpoint = Uri.parse(
        'http://127.0.0.1:${server.port}/updates/v1.json',
      );
      await expectLater(
        ReleaseAnnouncements.read(endpoint).map(
          (snapshot) => {
            'revision': snapshot.revision,
            'releases': snapshot.releases,
          },
        ),
        emitsInOrder([
          {'revision': 4, 'releases': current},
          {'revision': 5, 'releases': []},
          emitsDone,
        ]),
      );
      expect(connections, 1);
    },
  );

  test('an unseeded database does not withdraw a saved offer', () async {
    final stream = ReleaseAnnouncements.decode(Stream.value(_event(null)));
    await expectLater(stream, emitsDone);
  });

  for (final url in [
    'https://other.invalid/app.apk',
    'https://github.com/EgorPanteleev/Chagen/releases/download/v2.10.2/Caldo-arm64.apk',
  ]) {
    test(
      'rejects a release asset outside the Caldo repository at $url',
      () async {
        final data = [
          {
            'tag_name': 'v2.10.2',
            'body': '',
            'assets': [
              {'name': 'Caldo-arm64.apk', 'browser_download_url': url},
            ],
          },
        ];
        final stream = ReleaseAnnouncements.decode(
          Stream.value(_publication(1, data)),
        );
        await expectLater(stream, emitsError(isA<FormatException>()));
      },
    );
  }
}
