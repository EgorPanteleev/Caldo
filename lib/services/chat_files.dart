import 'dart:io';
import 'dart:typed_data';

import 'package:supabase/supabase.dart';

/// Private Storage objects shared by the app and the worker.
abstract final class ChatFiles {
  static const bucket = 'chat-files';
  static const largestFile = 50 * 1024 * 1024;

  /// A message stores a key relative to the account, never a URL or local path.
  static String? objectId(String chat, Object? key) {
    if (key is! String) return null;
    final parts = key.split('/');
    if (parts.length != 2 ||
        parts.first != chat ||
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(parts.last)) {
      return null;
    }
    return parts.last;
  }

  static Future<Map<String, Object?>> upload(
    SupabaseClient client,
    String key,
    File file, {
    required String name,
    required String mime,
    required int size,
    bool upsert = false,
  }) async {
    final user = client.auth.currentUser!.id;
    await client.storage
        .from(bucket)
        .upload(
          '$user/$key',
          file,
          fileOptions: FileOptions(contentType: mime, upsert: upsert),
        );
    final shape = mime.startsWith('image/')
        ? await file.readAsBytes().then(shapeOf, onError: (_) => null)
        : null;
    return {
      'key': key,
      'name': name,
      'mime': mime,
      'size': size,
      'width': ?shape?.width,
      'height': ?shape?.height,
    };
  }

  /// A picture's width and height as it is shown, read from its header:
  /// told in the message, so the chat holds the photo's room before the
  /// photo comes and nothing is shoved when it does. PNG, JPEG (turned by
  /// its EXIF orientation, as decoders show it), GIF and WebP; else null.
  static ({int width, int height})? shapeOf(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    bool starts(List<int> magic, [int at = 0]) {
      if (bytes.length < at + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[at + i] != magic[i]) return false;
      }
      return true;
    }

    ({int width, int height})? shape(int width, int height) =>
        width > 0 && height > 0 ? (width: width, height: height) : null;
    try {
      if (starts(const [0x89, 0x50, 0x4E, 0x47])) {
        return shape(data.getUint32(16), data.getUint32(20));
      }
      if (starts('GIF'.codeUnits)) {
        return shape(
          data.getUint16(6, Endian.little),
          data.getUint16(8, Endian.little),
        );
      }
      if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) {
        if (starts('VP8 '.codeUnits, 12)) {
          return shape(
            data.getUint16(26, Endian.little) & 0x3FFF,
            data.getUint16(28, Endian.little) & 0x3FFF,
          );
        }
        if (starts('VP8L'.codeUnits, 12)) {
          final bits = data.getUint32(21, Endian.little);
          return shape((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
        }
        if (starts('VP8X'.codeUnits, 12)) {
          int three(int at) =>
              bytes[at] | bytes[at + 1] << 8 | bytes[at + 2] << 16;
          return shape(three(24) + 1, three(27) + 1);
        }
        return null;
      }
      if (starts(const [0xFF, 0xD8])) return _jpegShape(bytes, data);
    } on RangeError {
      // Cut short: no shape rather than a wrong one.
    }
    return null;
  }

  static ({int width, int height})? _jpegShape(Uint8List bytes, ByteData data) {
    var turned = false;
    var at = 2;
    while (at + 4 <= bytes.length) {
      if (bytes[at] != 0xFF) return null;
      final marker = bytes[at + 1];
      if (marker == 0xFF) {
        at++;
        continue;
      }
      final length = data.getUint16(at + 2);
      if (marker == 0xE1 &&
          String.fromCharCodes(bytes, at + 4, at + 8) == 'Exif') {
        turned = _turned(ByteData.sublistView(bytes, at + 10, at + 2 + length));
      }
      // Frame headers, all but DHT (C4), JPG (C8) and DAC (CC).
      if (marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC) {
        final height = data.getUint16(at + 5), width = data.getUint16(at + 7);
        if (width == 0 || height == 0) return null;
        return turned
            ? (width: height, height: width)
            : (width: width, height: height);
      }
      at += 2 + length;
    }
    return null;
  }

  /// Whether a TIFF block's orientation (5–8) turns the picture on its side.
  static bool _turned(ByteData tiff) {
    try {
      final order = tiff.getUint16(0) == 0x4949 ? Endian.little : Endian.big;
      final first = tiff.getUint32(4, order);
      final count = tiff.getUint16(first, order);
      for (var i = 0; i < count; i++) {
        final entry = first + 2 + i * 12;
        if (tiff.getUint16(entry, order) == 0x0112) {
          return tiff.getUint16(entry + 8, order) >= 5;
        }
      }
    } on RangeError {
      // A broken EXIF block leaves the picture as stored.
    }
    return false;
  }
}
