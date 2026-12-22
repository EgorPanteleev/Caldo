import 'dart:io';

import 'package:path/path.dart' as p;

import 'attachment_ingestion.dart';

Future<IngestedAttachments> copyLocalAttachments(
  Iterable<String> paths, {
  required String into,
  int limit = attachmentFileLimit,
}) => ingestAttachments(
  paths.map((path) {
    final file = File(path);
    final name = p.basename(path);
    return (
      name: name,
      mime: mimeOfLocalAttachment(name),
      length: file.length,
      open: () async {
        final reader = await file.open();
        return (read: reader.read, close: reader.close);
      },
    );
  }),
  into: into,
  limit: limit,
);

/// A file's type, from its name. Only the images Flutter can draw are
/// called images: the form draws those as thumbnails, and one it could
/// not decode would be a broken tile rather than a file with a name.
String mimeOfLocalAttachment(String name) {
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' || 'gif' || 'webp' || 'bmp' => 'image/$ext',
    'pdf' => 'application/pdf',
    'txt' || 'log' => 'text/plain',
    'md' => 'text/markdown',
    'html' || 'htm' => 'text/html',
    'csv' => 'text/csv',
    'json' => 'application/json',
    'jsonl' => 'application/jsonl',
    'zip' => 'application/zip',
    'mp3' => 'audio/mpeg',
    'mp4' => 'video/mp4',
    _ => 'application/octet-stream',
  };
}
