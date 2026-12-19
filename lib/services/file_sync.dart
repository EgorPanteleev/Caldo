import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../db/database.dart';
import '../models/task.dart';
import 'attachments.dart';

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

typedef FilePass = ({bool changed, bool more, Object? interruption});

/// Carries referenced copies after their rows, without using a local or
/// remote inventory as evidence that any cloud copy can be deleted.
class FileSync {
  final AttachmentScan _scan;
  final String? Function() _dir;

  FileSync(AppDatabase db, {String? Function()? dir})
    : _scan = AttachmentScan(db),
      _dir = dir ?? (() => Attachments.instance.dir);

  static const referencesPerPass = 100;
  static const lookupsPerPass = 100;
  static const transfersPerPass = 4;
  static const largest = 50 * 1024 * 1024;

  static String? keyOf(Attachment a) => a.storageKey;

  /// Checkpoints the next reference. Leave it pending if it needs a fresh
  /// byte budget, or if this pass was interrupted before the copy settled.
  Future<FilePass> carry(
    FileStore store,
    String account, {
    bool Function()? active,
  }) async {
    final root = _dir();
    final window = root == null ? null : await _scan.start(account);
    if (window == null) {
      return (changed: false, more: false, interruption: null);
    }
    final budget = _FileBudget();
    var position = window.from;
    AttachmentTask? task;
    var changed = false;
    bool running() => active?.call() ?? true;
    try {
      while (running() &&
          budget.references < referencesPerPass &&
          budget.lookups < lookupsPerPass &&
          budget.transfers < transfersPerPass &&
          budget.bytes < largest) {
        if (task == null || task.id != position.task) {
          task = await _scan.next(window, position.task);
          if (task == null) {
            return (
              changed: changed,
              more: await _scan.finish(window.id),
              interruption: null,
            );
          }
          if (task.id != position.task) position = (task: task.id, offset: 0);
        }
        final offset = position.offset;
        final item = offset < task.items.length ? task.items[offset] : null;
        final attachment = Attachment.fromJson(item);
        budget.references++;
        if (attachment != null && keyOf(attachment) != null) {
          try {
            final (downloaded, deferred) = await _copy(
              store,
              budget,
              root!,
              window,
              position,
              task,
              attachment,
              running,
            );
            changed |= downloaded;
            if (deferred) break;
          } on FileSystemException {
            // The local copy changed, or storage is full. A later scan
            // revisits it without holding up the references after it.
          } on FileRefused {
            // An object-level refusal cannot stall the inventory.
          }
        }
        if (!running()) break;
        position = offset + 1 < task.items.length
            ? (task: task.id, offset: offset + 1)
            : (task: task.id + 1, offset: 0);
        if (!await _scan.advance(window.id, position)) {
          // A restore replaced the inventory while the copy was in flight.
          return (changed: changed, more: true, interruption: null);
        }
      }
      return (changed: changed, more: true, interruption: null);
    } catch (error) {
      // The next pass resumes this reference, including after process death.
      return (changed: changed, more: true, interruption: error);
    }
  }

  /// The bools say whether a local copy was published and whether the same
  /// candidate needs a new pass with a fresh budget.
  Future<(bool, bool)> _copy(
    FileStore store,
    _FileBudget budget,
    String root,
    AttachmentWindow window,
    AttachmentPosition position,
    AttachmentTask task,
    Attachment attachment,
    bool Function() running,
  ) async {
    final file = File(p.join(root, attachment.file));
    if (!_availablePath(root, file)) return (false, false);
    final local = _type(file.path) == FileSystemEntityType.file;
    // A row that changed during the sync round must reach the server first.
    if (local && task.dirty) return (false, false);
    final key = keyOf(attachment)!;
    final remote = await _probe(store, budget, window, position, key, running);
    if (remote == null) return (false, true);
    if ((remote is FilePresent) == local) return (false, false);

    final length = local ? await file.length() : (remote as FilePresent).bytes;
    if (length != null && length > largest) return (false, false);
    final reserve = length ?? largest;
    if (reserve > largest - budget.bytes) return (false, true);
    budget.transfers++;
    budget.bytes += reserve;
    if (local) {
      // Read at most the reserved bytes. The SDK's upload buffers a single
      // payload, so do not pass it a path it could reopen after a change.
      final source = await file.open();
      final Uint8List payload;
      try {
        payload = await source.read(reserve);
        if (payload.length != reserve || await source.length() != reserve) {
          return (false, false);
        }
      } finally {
        await source.close();
      }
      if (!running()) return (false, true);
      final current = await _scan.withReference(
        window.id,
        task,
        attachment.file,
        running,
        requireClean: true,
      );
      if (current) await store.put(key, payload, attachment.mime);
      return (false, false);
    }
    final downloaded = await _download(
      store,
      key,
      root,
      file,
      reserve,
      expected: length,
      active: running,
      publish: (install) => _scan.withReference(
        window.id,
        task,
        attachment.file,
        () => running() && install(),
      ),
    );
    return (downloaded, false);
  }

  /// The page position belongs to the account, attachment and scan. Save
  /// it before another request so a restart never loses a completed page.
  Future<FileProbe?> _probe(
    FileStore store,
    _FileBudget budget,
    AttachmentWindow window,
    AttachmentPosition position,
    String key,
    bool Function() running,
  ) async {
    final saved = position == window.from ? window.lookup : null;
    var offset = saved?.key == key ? saved?.offset : null;
    while (running() && budget.lookups < lookupsPerPass) {
      budget.lookups++;
      final result = await store.probe(key, offset: offset);
      if (!running()) return null;
      if (result is! FileProbeMore) return result;
      offset = result.offset;
      if (!await _scan.saveLookup(window.id, position, key, offset)) {
        return null;
      }
    }
    return null;
  }

  static Future<bool> _download(
    FileStore store,
    String key,
    String root,
    File file,
    int limit, {
    required int? expected,
    required bool Function() active,
    required Future<bool> Function(bool Function()) publish,
  }) async {
    await Directory(root).create(recursive: true);
    if (!_availablePath(root, file)) return false;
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
        if (!_availablePath(root, file) ||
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

  static bool _availablePath(String root, File file) {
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

class _FileBudget {
  int references = 0;
  int lookups = 0;
  int transfers = 0;
  int bytes = 0;
}
