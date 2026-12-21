import 'dart:io';
import 'dart:typed_data';

import 'package:supabase/supabase.dart';

typedef ChatFileShape = ({int width, int height});

/// Private Storage objects shared by the app and the worker.
abstract final class ChatFiles {
  static bool isPhotoReference(Object? file) =>
      file is Map &&
      file['key'] is String &&
      '${file['mime']}'.startsWith('image/');

  static const bucket = 'chat-files';
  static const largestFile = 50 * 1024 * 1024;

  static ChatFileShape? shapeIn(Map file) {
    final width = file['width'], height = file['height'];
    return width is int && height is int && width > 0 && height > 0
        ? (width: width, height: height)
        : null;
  }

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
    final shape = mime.startsWith('image/') ? await _readShape(file) : null;
    await client.storage
        .from(bucket)
        .upload(
          '$user/$key',
          file,
          fileOptions: FileOptions(contentType: mime, upsert: upsert),
        );
    return {
      'key': key,
      'name': name,
      'mime': mime,
      'size': size,
      'width': ?shape?.width,
      'height': ?shape?.height,
    };
  }

  static Future<ChatFileShape?> _readShape(File file) async {
    try {
      final handle = await file.open();
      try {
        return shapeOf(await handle.read(256 * 1024));
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return null;
    }
  }

  /// Read the dimensions from common image headers in the Dart-only worker
  /// and app, without decoding pixels or reading the whole attachment.
  static ChatFileShape? shapeOf(Uint8List header) {
    final data = ByteData.sublistView(header);
    bool starts(List<int> magic, [int at = 0]) {
      if (header.length < at + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (header[at + i] != magic[i]) return false;
      }
      return true;
    }

    ChatFileShape? shape(int width, int height) =>
        width > 0 && height > 0 ? (width: width, height: height) : null;
    const little = Endian.little;
    try {
      if (starts(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) &&
          starts('IHDR'.codeUnits, 12)) {
        return shape(data.getUint32(16), data.getUint32(20));
      }
      if (starts('GIF87a'.codeUnits) || starts('GIF89a'.codeUnits)) {
        return shape(data.getUint16(6, little), data.getUint16(8, little));
      }
      if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) {
        if (starts('VP8 '.codeUnits, 12) &&
            starts(const [0x9D, 0x01, 0x2A], 23)) {
          return shape(
            data.getUint16(26, little) & 0x3FFF,
            data.getUint16(28, little) & 0x3FFF,
          );
        }
        if (starts('VP8L'.codeUnits, 12) && data.getUint8(20) == 0x2F) {
          final bits = data.getUint32(21, little);
          return shape((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
        }
        if (starts('VP8X'.codeUnits, 12)) {
          int three(int at) =>
              header[at] | header[at + 1] << 8 | header[at + 2] << 16;
          return shape(three(24) + 1, three(27) + 1);
        }
      }
      if (starts('BM'.codeUnits)) {
        final dibSize = data.getUint32(14, little);
        if (dibSize == 12) {
          return shape(data.getUint16(18, little), data.getUint16(20, little));
        }
        if (dibSize >= 40) {
          return shape(
            data.getInt32(18, little),
            data.getInt32(22, little).abs(),
          );
        }
      }
      if (starts(const [0xFF, 0xD8])) return _jpegShape(header, data);
    } on RangeError {
      // The receiving client can read the complete image when it arrives.
    }
    return null;
  }

  static ChatFileShape? _jpegShape(Uint8List header, ByteData data) {
    var turned = false;
    var at = 2;
    while (at + 4 <= header.length) {
      if (header[at++] != 0xFF) return null;
      while (at < header.length && header[at] == 0xFF) {
        at++;
      }
      final marker = header[at++];
      if (marker == 0xDA || marker == 0xD9) return null;
      final length = data.getUint16(at);
      if (length < 2 || at + length > header.length) return null;
      if (marker == 0xE1 &&
          length >= 8 &&
          String.fromCharCodes(header, at + 2, at + 8) == 'Exif\u0000\u0000') {
        turned = _turned(ByteData.sublistView(header, at + 8, at + length));
      }
      // Frame headers, except DHT (C4), JPG (C8) and DAC (CC).
      if (marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC &&
          length >= 8) {
        final height = data.getUint16(at + 3), width = data.getUint16(at + 5);
        if (width == 0 || height == 0) return null;
        return turned
            ? (width: height, height: width)
            : (width: width, height: height);
      }
      at += length;
    }
    return null;
  }

  static bool _turned(ByteData tiff) {
    try {
      final order = switch (tiff.getUint16(0)) {
        0x4949 => Endian.little,
        0x4D4D => Endian.big,
        _ => null,
      };
      if (order == null || tiff.getUint16(2, order) != 42) return false;
      final first = tiff.getUint32(4, order);
      final count = tiff.getUint16(first, order);
      for (var i = 0; i < count; i++) {
        final entry = first + 2 + i * 12;
        if (tiff.getUint16(entry, order) == 0x0112 &&
            tiff.getUint16(entry + 2, order) == 3 &&
            tiff.getUint32(entry + 4, order) == 1) {
          final orientation = tiff.getUint16(entry + 8, order);
          return orientation >= 5 && orientation <= 8;
        }
      }
    } on RangeError {
      // A broken EXIF block leaves the photo as stored.
    }
    return false;
  }
}
