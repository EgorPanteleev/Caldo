import 'dart:io';

import 'desktop.dart';
import 'release_catalog.dart';

/// Stages a Linux download and hands it to the desktop's updater.
abstract final class LinuxUpdateInstaller {
  static const _page = 'https://github.com/EgorPanteleev/Caldo/releases/tag';

  static String releasePage(Update update) => '$_page/v${update.version}';

  /// Unpacks the program over the installed one if its directory can be
  /// updated. A package-managed copy opens the release page instead.
  static Future<void> install(
    Update update, {
    required Future<String?> Function() directory,
    required void Function(double?) onProgress,
  }) async {
    final linuxSha256 = update.linuxSha256;
    if (linuxSha256 == null || !await Desktop.canUpdate()) {
      await Desktop.open(releasePage(update));
      return;
    }
    final dir = await directory();
    if (dir == null) throw StateError('no download directory');
    final file = File('$dir/Caldo-${update.version}.tar.gz');

    if (!file.existsSync()) {
      // Whatever an earlier update left behind goes first: each is twenty
      // megabytes of a version that is either installed already or never
      // will be.
      final folder = Directory(dir)..createSync(recursive: true);
      for (final old in folder.listSync()) {
        if (old is File) old.deleteSync();
      }
      final partial = File('${file.path}.part');
      onProgress(0);
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 10);
        try {
          final request = await client.getUrl(update.file);
          final response = await request.close();
          if (response.statusCode != 200) {
            throw HttpException('download failed: ${response.statusCode}');
          }
          final total = response.contentLength;
          var received = 0;
          final sink = partial.openWrite();
          try {
            // A connection that stops sending without closing would hold
            // the prompt at its last percent for good.
            await for (final chunk in response.timeout(
              const Duration(seconds: 30),
            )) {
              sink.add(chunk);
              received += chunk.length;
              if (total > 0) onProgress(received / total);
            }
          } finally {
            await sink.close();
          }
          // A connection dropped early ends the stream as if it were done.
          // Renamed into place, that half of a bundle was taken for a finished
          // download on every tap after, and every install of it failed.
          if (total > 0 && received != total) {
            throw HttpException('download cut short: $received of $total');
          }
        } finally {
          client.close(force: true);
        }
        // Renamed into place only once it is whole, so a download cut off
        // half way is never mistaken for one that finished.
        await partial.rename(file.path);
      } finally {
        onProgress(null);
      }
    }

    try {
      // Ends this program; the new one opens in its place.
      if (!await Desktop.replaceWith(file.path, linuxSha256)) {
        await Desktop.open(releasePage(update));
      }
    } on FileSystemException {
      // Not a download worth keeping: the next tap fetches it again.
      if (file.existsSync()) file.deleteSync();
      rethrow;
    }
  }
}
