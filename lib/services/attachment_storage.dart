import 'dart:typed_data';

import 'package:supabase/supabase.dart';

import 'attachment_transfer.dart';

/// Use exact metadata if supported. Older Storage servers can resume the
/// bounded name search without assuming a full page proves absence.
class AttachmentStorage implements FileStore {
  AttachmentStorage(this._bucket, this._home);

  final StorageFileApi _bucket;
  final String _home;

  @override
  Future<FileProbe> probe(String key, {int? offset}) async {
    if (offset == null) return _metadata(key);
    const limit = 2;
    final page = await _bucket.list(
      path: _home,
      searchOptions: SearchOptions(limit: limit, offset: offset, search: key),
    );
    for (final entry in page) {
      if (entry.id == null || entry.name != key) continue;
      return FilePresent(_size(entry.metadata?['size']));
    }
    return page.length < limit
        ? const FileAbsent()
        : FileProbeMore(offset + page.length);
  }

  Future<FileProbe> _metadata(String key) async {
    try {
      final exact = await _bucket.info('$_home/$key');
      return FilePresent(_size(exact.size ?? exact.metadata?['size']));
    } on StorageException catch (error) {
      final status = int.tryParse(error.statusCode ?? '');
      // A 400 or 404 can describe either the object or an older gateway's
      // unsupported endpoint. Confirm absence through the listing.
      if (status != 400 && status != 404 && status != 405 && status != 501) {
        rethrow;
      }
    } on FormatException {
      // Some old gateways return a success envelope without file metadata.
    } on TypeError {
      // The SDK expects fields those gateways omit.
    }
    return const FileProbeMore(0);
  }

  static int? _size(Object? value) {
    final size = switch (value) {
      final int bytes => bytes,
      final String bytes => int.tryParse(bytes),
      _ => null,
    };
    return size != null && size >= 0 ? size : null;
  }

  @override
  Future<void> put(String key, Uint8List payload, String mime) async {
    try {
      await _bucket.uploadBinary(
        '$_home/$key',
        payload,
        // A concurrent upload can arrive after the check. Keep its bytes.
        fileOptions: FileOptions(contentType: mime),
        retryAttempts: 0,
      );
    } on FormatException catch (error) {
      throw FileRefused(error);
    } on StorageException catch (error) {
      _refuse(error);
    }
  }

  @override
  Stream<List<int>> get(String key) async* {
    try {
      await for (final chunk in _bucket.downloadStream('$_home/$key')) {
        yield chunk;
      }
    } on StorageException catch (error) {
      _refuse(error);
    }
  }

  static Never _refuse(StorageException error) {
    final status = int.tryParse(error.statusCode ?? '');
    if (status == null || status == 429 || status >= 500) throw error;
    throw FileRefused(error);
  }
}
