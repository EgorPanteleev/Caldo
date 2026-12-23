import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:caldo_worker/models/task.dart';
import 'package:caldo_worker/utils/uuid.dart';

const attachmentFileLimit = 100 * 1024 * 1024;

typedef LocalAttachmentReader = ({
  Future<List<int>> Function(int) read,
  Future<void> Function() close,
});

typedef LocalAttachmentInput = ({
  String name,
  String mime,
  Future<int> Function() length,
  Future<LocalAttachmentReader> Function() open,
});

typedef IngestedAttachments = ({
  List<Attachment> attached,
  List<String> tooBig,
});

/// Stages one owned copy per input. The supplied length is a preflight
/// check, since the source can change between measuring and opening it.
Future<IngestedAttachments> ingestAttachments(
  Iterable<LocalAttachmentInput> inputs, {
  required String into,
  int limit = attachmentFileLimit,
}) async {
  final attached = <Attachment>[];
  final tooBig = <String>[];
  for (final input in inputs) {
    try {
      if (await input.length() > limit) {
        tooBig.add(input.name);
        continue;
      }
      final attachment = await _stage(input, into, limit);
      if (attachment == null) {
        tooBig.add(input.name);
      } else {
        attached.add(attachment);
      }
    } on FileSystemException {
      // A file can disappear or lose its grant while the batch is read.
    }
  }
  return (attached: attached, tooBig: tooBig);
}

Future<Attachment?> _stage(
  LocalAttachmentInput input,
  String into,
  int limit,
) async {
  final folder = await Directory(
    p.join(into, newUuid()),
  ).create(recursive: true);
  final target = File(p.join(folder.path, _safeName(input.name)));
  var kept = false;
  try {
    var size = 0;
    final source = await input.open();
    try {
      final output = await target.open(mode: FileMode.writeOnly);
      try {
        while (true) {
          final bytes = await source.read(64 * 1024);
          if (bytes.isEmpty) break;
          size += bytes.length;
          if (size > limit) return null;
          await output.writeFrom(bytes);
        }
      } finally {
        await output.close();
      }
    } finally {
      await source.close();
    }
    kept = true;
    return Attachment(
      file: p.relative(target.path, from: into),
      name: input.name,
      mime: input.mime,
      size: size,
    );
  } finally {
    if (!kept) {
      // Only this input's staged file belongs to this failed copy.
      try {
        if (await target.exists()) await target.delete();
        await folder.delete();
      } on FileSystemException {
        // The orphan sweep can retry if the filesystem is unavailable.
      }
    }
  }
}

String _safeName(String name) {
  final safe = name.replaceAll(RegExp(r'[/\\\x00]'), '_').trim();
  final cut = safe.length > 120 ? safe.substring(0, 120) : safe;
  return cut.isEmpty || cut == '.' || cut == '..' ? 'file' : cut;
}
