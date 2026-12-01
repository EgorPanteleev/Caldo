import 'dart:convert';
import 'dart:typed_data';

import 'package:caldo/services/chat_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Uint8List bytes(List<int> list) => Uint8List.fromList(list);
  List<int> be16(int v) => [v >> 8, v & 0xFF];
  List<int> le16(int v) => [v & 0xFF, v >> 8];

  /// A JPEG of [width]×[height] as stored, with an EXIF [orientation].
  Uint8List jpeg(int width, int height, {int? orientation}) {
    final tiff = [
      0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00, // II*, IFD at 8
      0x01, 0x00, // one entry
      0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, // orientation, SHORT
      ...le16(orientation ?? 1), 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, // no next IFD
    ];
    final exif = [...'Exif'.codeUnits, 0, 0, ...tiff];
    return bytes([
      0xFF, 0xD8,
      if (orientation != null) ...[
        0xFF,
        0xE1,
        ...be16(exif.length + 2),
        ...exif,
      ],
      0xFF, 0xDB, ...be16(4), 0, 0, // a table before the frame
      0xFF, 0xC0, ...be16(17), 8, ...be16(height), ...be16(width), 3,
      ...List.filled(9, 0),
      0xFF, 0xD9,
    ]);
  }

  test('reads a picture\'s shape from its header', () {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABQAAAAoCAIAAABxU02MAAAAJElEQVR4nGMICW8gGzGMah7V'
      'PKp5VPOo5lHNo5pHNY9qJhcBAGZzpo4L92TVAAAAAElFTkSuQmCC',
    );
    expect(ChatFiles.shapeOf(png), (width: 20, height: 40));
    expect(ChatFiles.shapeOf(jpeg(4032, 3024)), (width: 4032, height: 3024));
    // A phone photo held sideways is stored wide and turned by EXIF.
    expect(ChatFiles.shapeOf(jpeg(4032, 3024, orientation: 6)), (
      width: 3024,
      height: 4032,
    ));
    expect(ChatFiles.shapeOf(jpeg(4032, 3024, orientation: 3)), (
      width: 4032,
      height: 3024,
    ));
    expect(
      ChatFiles.shapeOf(
        bytes([...'GIF89a'.codeUnits, ...le16(300), ...le16(200)]),
      ),
      (width: 300, height: 200),
    );
    final vp8x = bytes([
      ...'RIFF'.codeUnits,
      0,
      0,
      0,
      0,
      ...'WEBP'.codeUnits,
      ...'VP8X'.codeUnits,
      10,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...[639 & 0xFF, 639 >> 8, 0],
      ...[479 & 0xFF, 479 >> 8, 0],
    ]);
    expect(ChatFiles.shapeOf(vp8x), (width: 640, height: 480));
    expect(ChatFiles.shapeOf(bytes('not a picture'.codeUnits)), isNull);
    expect(ChatFiles.shapeOf(bytes([0xFF, 0xD8, 0xFF, 0xC0, 0, 17])), isNull);
  });
}
