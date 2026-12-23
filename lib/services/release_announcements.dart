import 'dart:async';
import 'dart:convert';
import 'dart:io';

class ReleasePublication {
  final int revision;
  final List<dynamic> releases;

  const ReleasePublication(this.revision, this.releases);
}

/// Firebase sends the retained catalog as a root put on connection, then
/// another root put each time the publisher replaces it.
abstract final class ReleaseAnnouncements {
  static const _address = String.fromEnvironment('CALDO_RELEASE_STREAM');
  static const enabled = _address != '';

  static Stream<ReleasePublication> connect() => read(Uri.parse(_address));

  static Stream<ReleasePublication> read(Uri endpoint) async* {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(endpoint);
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != HttpStatus.ok ||
          response.headers.contentType?.mimeType != 'text/event-stream') {
        throw HttpException(
          'Release stream returned HTTP ${response.statusCode}',
        );
      }
      yield* decode(
        response.timeout(const Duration(minutes: 2)).transform(utf8.decoder),
      );
    } finally {
      client.close(force: true);
    }
  }

  static Stream<ReleasePublication> decode(Stream<String> bytes) async* {
    var event = '';
    final data = StringBuffer();
    await for (final line in bytes.transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (event == 'put') {
          final message = jsonDecode(data.toString());
          if (message is! Map || message['path'] != '/') {
            throw const FormatException(
              'Expected a complete release announcement',
            );
          }
          final value = message['data'];
          // A database awaiting its first publication sends null.
          if (value is String) yield _catalog(value);
          if (value != null && value is! String) {
            throw const FormatException('Invalid release announcement');
          }
        }
        if (event == 'cancel' || event == 'auth_revoked') {
          throw const HttpException('Firebase closed the release stream');
        }
        if (event == 'patch') {
          throw const FormatException(
            'Expected a complete release announcement',
          );
        }
        event = '';
        data.clear();
      } else if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        data.writeln(line.substring(5).trimLeft());
      }
    }
  }

  static ReleasePublication _catalog(String value) {
    final catalog = jsonDecode(value);
    if (catalog is! Map ||
        catalog['revision'] is! int ||
        (catalog['revision'] as int) <= 0 ||
        catalog['releases'] is! List) {
      throw const FormatException('Invalid release catalog');
    }
    final rows = catalog['releases'] as List;
    for (final row in rows) {
      if (row is! Map ||
          row['tag_name'] is! String ||
          row['body'] is! String ||
          row['assets'] is! List) {
        throw const FormatException('Invalid release record');
      }
      for (final asset in row['assets'] as List) {
        if (asset is! Map || asset['name'] is! String) {
          throw const FormatException('Invalid release asset');
        }
        final expected = Uri(
          scheme: 'https',
          host: 'github.com',
          pathSegments: [
            'EgorPanteleev',
            'Caldo',
            'releases',
            'download',
            row['tag_name'] as String,
            asset['name'] as String,
          ],
        );
        final download = asset['browser_download_url'];
        final url = expected.toString();
        if (download != url && download != url.replaceAll('+', '%2B')) {
          throw const FormatException(
            'Release asset is outside Caldo releases',
          );
        }
      }
    }
    return ReleasePublication(catalog['revision'] as int, rows);
  }
}
