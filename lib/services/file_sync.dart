import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'attachment_transfer.dart';
import 'attachments.dart';

export 'attachment_transfer.dart'
    show
        FileAbsent,
        FilePresent,
        FileProbe,
        FileProbeMore,
        FileRefused,
        FileStore;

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
    final transfer = AttachmentTransfer(store, root, running);
    final file = File(p.join(root, attachment.file));
    if (!transfer.accepts(file)) return (false, false);
    final local = transfer.hasLocalCopy(file);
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
      final advanced = await transfer.upload(
        key,
        file,
        attachment.mime,
        reserve,
        stillReferenced: () => _scan.withReference(
          window.id,
          task,
          attachment.file,
          running,
          requireClean: true,
        ),
      );
      return (false, !advanced);
    }
    final downloaded = await transfer.download(
      key,
      file,
      reserve,
      expected: length,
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
}

class _FileBudget {
  int references = 0;
  int lookups = 0;
  int transfers = 0;
  int bytes = 0;
}
