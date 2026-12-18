import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';

/// The bundle is a magic line, a run of raw file bytes, a JSON manifest and
/// a four-byte big-endian manifest length. Putting the manifest last lets
/// the exporter hash and copy each file once. There is no archive path
/// extraction. The caller checks every name against the task snapshot.
class BackupBundle {
  static const _magic = 'CALDO-BACKUP\n';
  static const _lengthBytes = 4;
  static const _chunk = 64 * 1024;
  static const metadataLimit = 64 * 1024 * 1024;

  final File source;
  final Map<String, Object?> manifest;
  final Map<String, BackupPart> files;

  BackupBundle._(this.source, this.manifest, this.files);

  static Future<void> write(
    File destination,
    Map<String, Object?> metadata,
    Map<String, File> sources, {
    required int fileLimit,
  }) async {
    final out = await destination.open(mode: FileMode.write);
    try {
      await out.writeFrom(ascii.encode(_magic));
      final parts = <Map<String, Object?>>[];
      for (final MapEntry(key: name, value: file) in sources.entries) {
        final size = await file.length();
        if (size > fileLimit) continue;
        final input = await file.open();
        try {
          final digest = await _hash(input, size, into: out);
          if ((await input.read(1)).isNotEmpty) {
            throw FileSystemException(
              'attachment changed during backup',
              file.path,
            );
          }
          parts.add({'file': name, 'size': size, 'sha256': digest});
        } finally {
          await input.close();
        }
      }
      final bytes = utf8.encode(jsonEncode({...metadata, 'files': parts}));
      if (bytes.length > metadataLimit) {
        throw FileSystemException(
          'backup metadata too large',
          destination.path,
        );
      }
      await out.writeFrom(bytes);
      final tail = ByteData(_lengthBytes)..setUint32(0, bytes.length);
      await out.writeFrom(tail.buffer.asUint8List());
      await out.flush();
    } finally {
      await out.close();
    }
  }

  /// Legacy backups use JSON from the first byte. A bundle carries its
  /// format in the manifest, validated by the caller before restoring rows.
  static Future<BackupBundle?> read(File file, {required int fileLimit}) async {
    final input = await file.open();
    try {
      final head = await input.read(_magic.length);
      if (ascii.decode(head, allowInvalid: true) != _magic) return null;
      final size = await input.length();
      if (size < _magic.length + _lengthBytes) throw const FormatException();
      await input.setPosition(size - _lengthBytes);
      final tail = await input.read(_lengthBytes);
      if (tail.length != _lengthBytes) throw const FormatException();
      final length = ByteData.sublistView(tail).getUint32(0);
      final manifestAt = size - _lengthBytes - length;
      if (length > metadataLimit || manifestAt < _magic.length) {
        throw const FormatException();
      }
      await input.setPosition(manifestAt);
      final bytes = await input.read(length);
      if (bytes.length != length) throw const FormatException();
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, Object?>) throw const FormatException();
      final descriptors = json['files'];
      if (descriptors is! List) throw const FormatException();
      var offset = _magic.length;
      final parts = <String, BackupPart>{};
      for (final descriptor in descriptors) {
        if (descriptor is! Map ||
            descriptor['file'] is! String ||
            descriptor['size'] is! int ||
            descriptor['sha256'] is! String) {
          throw const FormatException();
        }
        final name = descriptor['file'] as String;
        final count = descriptor['size'] as int;
        final hash = descriptor['sha256'] as String;
        if (parts.containsKey(name) ||
            count < 0 ||
            count > fileLimit ||
            count > manifestAt - offset ||
            !_digest.hasMatch(hash)) {
          throw const FormatException();
        }
        parts[name] = BackupPart(offset, count, hash);
        offset += count;
      }
      if (offset != manifestAt) throw const FormatException();
      return BackupBundle._(file, json, parts);
    } finally {
      await input.close();
    }
  }

  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  /// Validates the payload before the preview says a file is recoverable.
  Future<void> verify() async {
    final input = await source.open();
    try {
      for (final part in files.values) {
        await input.setPosition(part.offset);
        if (await _hash(input, part.size) != part.digest) {
          throw const FormatException('attachment digest');
        }
      }
    } finally {
      await input.close();
    }
  }

  /// Copies exactly this part and verifies its digest before it can become
  /// a live file. The selected bundle may have changed since preview.
  Future<void> stage(String name, File destination) async {
    final part = files[name]!;
    final input = await source.open();
    try {
      await input.setPosition(part.offset);
      final output = await destination.open(mode: FileMode.write);
      try {
        if (await _hash(input, part.size, into: output) != part.digest) {
          throw const FormatException('attachment digest');
        }
        await output.flush();
      } finally {
        await output.close();
      }
    } finally {
      await input.close();
    }
  }

  static Future<bool> matches(File file, BackupPart part) async {
    final input = await file.open();
    try {
      return await input.length() == part.size &&
          await _hash(input, part.size) == part.digest;
    } finally {
      await input.close();
    }
  }

  static Future<String> _hash(
    RandomAccessFile input,
    int size, {
    RandomAccessFile? into,
  }) async {
    final digest = SHA256Digest();
    var left = size;
    while (left > 0) {
      final bytes = await input.read(left < _chunk ? left : _chunk);
      if (bytes.isEmpty) throw const FormatException('short attachment');
      digest.update(bytes, 0, bytes.length);
      await into?.writeFrom(bytes);
      left -= bytes.length;
    }
    final result = Uint8List(digest.digestSize);
    digest.doFinal(result, 0);
    return result.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class BackupPart {
  final int offset;
  final int size;
  final String digest;

  const BackupPart(this.offset, this.size, this.digest);
}
