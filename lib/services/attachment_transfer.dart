import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// The server turning one file down, as against not being reached: the
/// pass goes on to the next file.
class FileRefused implements Exception {
  final Object reason;

  const FileRefused(this.reason);

  @override
  String toString() => 'File refused: $reason';
}

/// The bounded, read/write part of attachment storage. Account deletion
/// owns its separate listing and removal flow.
abstract class FileStore {
  /// One request. An offset resumes the legacy search after an
  /// inconclusive metadata response or a full page.
  Future<FileProbe> probe(String key, {int? offset});

  Future<void> put(String key, Uint8List payload, String mime);

  /// Reports a missing object as a refusal, distinct from an empty file.
  Stream<List<int>> get(String key);
}

sealed class FileProbe {
  const FileProbe();
}

class FilePresent extends FileProbe {
  const FilePresent(this.bytes);
  final int? bytes;
}

class FileAbsent extends FileProbe {
  const FileAbsent();
}

class FileProbeMore extends FileProbe {
  const FileProbeMore(this.offset);
  final int offset;
}

/// Copies bytes for one attachment. The scan owns the budget and supplies
/// the checks that keep a copy tied to its current account and reference.
class AttachmentTransfer {
  final FileStore store;
  final String root;
  final bool Function() active;

  const AttachmentTransfer(this.store, this.root, this.active);

  bool hasLocalCopy(File file) => _type(file.path) == FileSystemEntityType.file;

  /// Returns true if the scan can advance. An interrupted read leaves the
  /// candidate at the current position for the next pass.
  Future<bool> upload(
    String key,
    File file,
    String mime,
    int reservedBytes, {
    required Future<bool> Function() stillReferenced,
  }) async {
    // The SDK buffers one payload. Read only the reserved bytes from the
    // open file so it cannot reopen a changed path.
    final source = await file.open();
    final Uint8List payload;
    try {
      payload = await source.read(reservedBytes);
      if (payload.length != reservedBytes ||
          await source.length() != reservedBytes) {
        return true;
      }
    } finally {
      await source.close();
    }
    if (!active()) return false;
    if (await stillReferenced()) await store.put(key, payload, mime);
    return true;
  }

  Future<bool> download(
    String key,
    File file,
    int limit, {
    required int? expected,
    required Future<bool> Function(bool Function()) publish,
  }) async {
    await Directory(root).create(recursive: true);
    if (!accepts(file)) return false;
    final staging = await Directory(root).createTemp('.caldo-transfer-');
    final part = File(p.join(staging.path, 'download.part'));
    try {
      final sink = await part.open(mode: FileMode.writeOnly);
      var written = 0;
      try {
        await for (final chunk in store.get(key)) {
          if (!active()) return false;
          if (chunk.length > limit - written) {
            throw const FileRefused('Download exceeded its reserved size');
          }
          await sink.writeFrom(chunk);
          written += chunk.length;
        }
        if (expected != null && written != expected) {
          throw const FileRefused('Download size changed');
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      return await publish(() {
        if (!accepts(file) ||
            _type(file.path) != FileSystemEntityType.notFound) {
          return false;
        }
        file.parent.createSync();
        part.renameSync(file.path);
        return true;
      });
    } finally {
      try {
        if (await part.exists()) await part.delete();
        if (await staging.exists()) await staging.delete();
      } on FileSystemException {
        // A later sweep can clear an incomplete transfer.
      }
    }
  }

  static FileSystemEntityType _type(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  bool accepts(File file) {
    final home = _type(root);
    final folder = _type(file.parent.path);
    final copy = _type(file.path);
    return (home == FileSystemEntityType.directory ||
            home == FileSystemEntityType.notFound) &&
        (folder == FileSystemEntityType.directory ||
            folder == FileSystemEntityType.notFound) &&
        (copy == FileSystemEntityType.file ||
            copy == FileSystemEntityType.notFound);
  }
}
