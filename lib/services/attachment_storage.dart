import 'dart:typed_data';

import 'package:supabase/supabase.dart';

import 'file_sync.dart';

/// The same Storage contract as older Caldo servers. The existing list
/// search only returns a small page for this one UUID.
class AttachmentStorage implements FileStore {
  AttachmentStorage(this._bucket, this._home);

  final StorageFileApi _bucket;
  final String _home;

  @override
  Future<({int? bytes})?> probe(String key) async {
    const limit = 2;
    final page = await _bucket.list(
      path: _home,
      searchOptions: SearchOptions(limit: limit, search: key),
    );
    for (final entry in page) {
      if (entry.id == null || entry.name != key) continue;
      final size = switch (entry.metadata?['size']) {
        final int value => value,
        final String value => int.tryParse(value),
        _ => null,
      };
      return (bytes: size != null && size >= 0 ? size : null);
    }
    // A full page of substring matches cannot establish absence.
    if (page.length >= limit) {
      throw const FileRefused('Storage lookup did not resolve the exact key');
    }
    return null;
  }

  @override
  Future<void> put(String key, Uint8List payload, String mime) async {
    try {
      await _bucket.uploadBinary(
        '$_home/$key',
        payload,
        fileOptions: FileOptions(contentType: mime, upsert: true),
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
