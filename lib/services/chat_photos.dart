import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:supabase/supabase.dart';

import 'chat_cache.dart';
import 'chat_transfer.dart';

typedef ChatPhoto = ({ImageProvider image, Size size});

/// Reuses a device copy of a private photo across the transcript and profile.
/// Cache files are disposable and kept out of the task attachment directory.
class ChatPhotos {
  ChatPhotos._();
  static final instance = ChatPhotos._();

  static const _budget = 256 * 1024 * 1024;
  static const _maxFiles = 512;
  final _known = <String, ChatPhoto>{};
  final _copies = <String, Future<void>>{};
  final _reads = <String, Future<ChatPhoto>>{};
  final _downloads = <String, ChatTransfer>{};
  final _videos = <String, Future<File>>{};
  final _sending = <String, Future<void>>{};
  Future<String?>? _directory;
  Future<void> _maintenance = Future.value();
  bool _trimQueued = false;

  Future<String?> _findDirectory() async {
    final cache = await chatCacheRoot();
    return cache == null ? null : p.join(cache, 'chat-photos');
  }

  String _id(SupabaseClient client, String user, String key) =>
      chatCacheKey([client.storage.url, user, key]);

  Future<File?> _file(String id) async {
    final dir = await (_directory ??= _findDirectory());
    if (dir == null) _directory = null;
    return dir == null ? null : File(p.join(dir, id));
  }

  /// Stage the picked file before its draft is discarded. Readers arriving
  /// during the copy wait for the local file only.
  Future<void> remember(
    SupabaseClient client,
    String user,
    String key,
    File source,
  ) {
    final id = _id(client, user, key);
    return _copies[id] ??=
        _save(id, (file) async {
          await source.copy(file.path);
        }).whenComplete(() {
          _copies.remove(id);
        });
  }

  Future<ChatPhoto> read(
    SupabaseClient client,
    String user,
    String key,
    Future<void> Function() beforeDownload, {
    bool refresh = false,
    int? bytes,
  }) {
    final id = _id(client, user, key);
    if (refresh) _known.remove(id);
    return _reads[id] ??=
        _read(
              id,
              client,
              user,
              key,
              beforeDownload,
              _downloads[id] = ChatTransfer(),
              bytes,
              refresh: refresh,
            )
            .then((photo) {
              final image = photo.image;
              // Flutter bounds decoded frames. Also bound compressed bytes here
              // when the device cache is unavailable.
              if (image is! MemoryImage || image.bytes.length <= 256 * 1024) {
                _known.remove(id);
                _known[id] = photo;
                if (_known.length > 64) _known.remove(_known.keys.first);
              }
              return photo;
            })
            .whenComplete(() {
              _reads.remove(id);
              _downloads.remove(id);
            });
  }

  ChatPhoto? known(SupabaseClient client, String user, String key) =>
      _known[_id(client, user, key)];

  void sending(
    SupabaseClient client,
    String user,
    String key,
    Future<void> sent,
  ) {
    final id = _id(client, user, key);
    _sending[id] = sent;
    void forget() {
      if (identical(_sending[id], sent)) _sending.remove(id);
    }

    unawaited(sent.then((_) => forget(), onError: (Object _) => forget()));
  }

  Future<ChatPhoto> _read(
    String id,
    SupabaseClient client,
    String user,
    String key,
    Future<void> Function() beforeDownload,
    ChatTransfer transfer,
    int? length, {
    required bool refresh,
  }) async {
    await _copies[id];
    final known = refresh ? null : _known[id];
    if (known?.image is MemoryImage) return known!;
    final file = await _file(id);
    if (!refresh && file != null) {
      try {
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.file) {
          final photo =
              known ??
              (
                image: FileImage(file),
                size: await _size(ui.ImmutableBuffer.fromFilePath(file.path)),
              );
          final now = DateTime.now();
          // Reopening a photo keeps it ahead of older, unused downloads.
          if (now.difference(stat.modified) > const Duration(minutes: 1)) {
            unawaited(_touch(file, now));
          }
          return photo;
        }
      } on Exception {
        // A purged or unreadable cache entry can be fetched again.
      }
    }
    await _sending[id];
    await beforeDownload();
    if (client.auth.currentUser?.id != user) {
      throw StateError('Photo unavailable');
    }
    final buffer = BytesBuilder(copy: false);
    await transfer.download(
      client,
      user,
      key,
      (stream) => stream.forEach(buffer.add),
      size: length,
    );
    final bytes = buffer.takeBytes();
    final size = await _size(ui.ImmutableBuffer.fromUint8List(bytes));
    if (file != null) {
      await (_copies[id] ??=
          _save(id, (file) async {
            await file.writeAsBytes(bytes);
          }).whenComplete(() {
            _copies.remove(id);
          }));
      if (await file.exists()) return (image: FileImage(file), size: size);
    }
    return (image: MemoryImage(bytes), size: size);
  }

  ChatTransfer? downloadOf(SupabaseClient client, String user, String key) =>
      _downloads[_id(client, user, key)];

  /// Videos are fetched only on tap. Keep partial files outside the cache
  /// index until the entire stream has reached disk.
  Future<File> video(
    SupabaseClient client,
    String user,
    String key,
    int? size,
    Future<void> Function() beforeDownload,
  ) {
    final id = _id(client, user, key);
    return _videos[id] ??=
        _video(
          id,
          client,
          user,
          key,
          size,
          beforeDownload,
          _downloads[id] = ChatTransfer(),
        ).whenComplete(() {
          _videos.remove(id);
          _downloads.remove(id);
        });
  }

  Future<File> _video(
    String id,
    SupabaseClient client,
    String user,
    String key,
    int? size,
    Future<void> Function() beforeDownload,
    ChatTransfer transfer,
  ) async {
    await _copies[id];
    final file = await _file(id);
    if (file == null) throw StateError('Cache unavailable');
    if (!await file.exists()) {
      await _sending[id];
      await beforeDownload();
      if (client.auth.currentUser?.id != user) {
        throw StateError('Video unavailable');
      }
      await _save(
        id,
        (partial) => transfer.download(client, user, key, (stream) async {
          final sink = partial.openWrite();
          try {
            await sink.addStream(stream);
          } finally {
            await sink.close();
          }
        }, size: size),
      );
      if (!await file.exists()) throw StateError('Video unavailable');
    }
    return file;
  }

  Future<void> _touch(File file, DateTime now) async {
    try {
      await file.setLastModified(now);
    } on FileSystemException {
      // The file can disappear between the read and the timestamp update.
    }
  }

  static Future<Size> _size(Future<ui.ImmutableBuffer> loading) async {
    final buffer = await loading;
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        return Size(descriptor.width.toDouble(), descriptor.height.toDouble());
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Future<void> _save(String id, Future<void> Function(File) write) async {
    final file = await _file(id);
    if (file == null) return;
    Directory? staging;
    try {
      await file.parent.create(recursive: true);
      staging = await file.parent.createTemp('copy-');
      final partial = File(p.join(staging.path, id));
      try {
        await write(partial);
        await partial.rename(file.path);
      } finally {
        if (await partial.exists()) await partial.delete();
      }
    } on FileSystemException {
      // Cache writes never hold up a send or make a download fail.
    } finally {
      if (staging != null) {
        try {
          await staging.delete();
        } on FileSystemException {
          // The system can clean the cache independently.
        }
      }
    }
    if (_trimQueued) return;
    _trimQueued = true;
    _maintenance = _maintenance.then((_) {
      _trimQueued = false;
      return _trim(file.parent);
    });
  }

  Future<void> _trim(Directory dir) async {
    try {
      final files = <(File, FileStat)>[];
      var total = 0;
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File) continue;
        final stat = await entry.stat();
        files.add((entry, stat));
        total += stat.size;
      }
      var count = files.length;
      if (total <= _budget && count <= _maxFiles) return;
      files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (file, stat) in files) {
        if (total <= _budget && count <= _maxFiles) break;
        await file.delete();
        _known.remove(p.basename(file.path));
        total -= stat.size;
        count--;
      }
    } on FileSystemException {
      // The next write checks the budget again.
    }
  }
}
