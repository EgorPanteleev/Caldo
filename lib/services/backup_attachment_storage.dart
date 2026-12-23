import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:caldo_worker/models/task.dart';
import 'backup_bundle.dart';
import 'backup_manifest.dart';
import 'sealing.dart';

abstract final class BackupAttachmentStorage {
  /// Only regular files in app-made directories may be read. In particular,
  /// neither a legacy row nor a symlink can add arbitrary files to a bundle.
  static File? ownedCopy(String? root, Attachment attachment) {
    final key = attachment.storageFolder;
    if (root == null || key == null) return null;
    if (FileSystemEntity.typeSync(root, followLinks: false) !=
            FileSystemEntityType.directory ||
        FileSystemEntity.typeSync(p.join(root, key), followLinks: false) !=
            FileSystemEntityType.directory) {
      return null;
    }
    final file = File(p.join(root, attachment.file));
    return FileSystemEntity.typeSync(file.path, followLinks: false) ==
            FileSystemEntityType.file
        ? file
        : null;
  }

  static Future<Directory> openRoot(String? root) async {
    if (root == null) throw const BackupException(BackupProblem.unreadable);
    final home = await Directory(root).create(recursive: true);
    if (FileSystemEntity.typeSync(root, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException('attachment directory changed', root);
    }
    return home;
  }
}

/// One restore's staging directory and publication plan. Publication runs
/// inside the database transaction that makes the new paths visible.
class BackupRestoreFiles {
  final _copies = <({File staged, String folder, bool reuseEmpty})>[];
  final _kept = <File>[];
  final replacements = <String, String>{};
  Directory? _staging;

  Future<void> stage(
    BackupBundle bundle,
    Map<String, Attachment> named,
    String? attachmentRoot,
  ) async {
    if (bundle.files.isEmpty) return;
    final home = await BackupAttachmentStorage.openRoot(attachmentRoot);
    final root = home.path;
    final scratch = await home.createTemp('.caldo-restore-');
    _staging = scratch;
    final used = <String>{};
    for (final MapEntry(key: path, value: part) in bundle.files.entries) {
      final attachment = named[path]!;
      final existing = BackupAttachmentStorage.ownedCopy(root, attachment);
      if (existing != null && await BackupBundle.matches(existing, part)) {
        _kept.add(existing);
        continue;
      }
      var key = attachment.storageKey ?? Sealing.uuid();
      var folder = p.join(root, key);
      var reuseEmpty = _emptyFolder(folder);
      while (used.contains(key) ||
          (!reuseEmpty &&
              FileSystemEntity.typeSync(folder, followLinks: false) !=
                  FileSystemEntityType.notFound)) {
        key = Sealing.uuid();
        folder = p.join(root, key);
        reuseEmpty = false;
      }
      used.add(key);
      final name = p.basename(path);
      final directory = Directory(p.join(scratch.path, key))..createSync();
      final staged = File(p.join(directory.path, name));
      final relative = '$key/$name';
      _copies.add((staged: staged, folder: folder, reuseEmpty: reuseEmpty));
      if (relative != path) replacements[path] = relative;
      await bundle.stage(path, staged);
    }
  }

  void publish() {
    for (final existing in _kept) {
      if (FileSystemEntity.typeSync(existing.parent.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(existing.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw FileSystemException('attachment changed', existing.path);
      }
    }
    for (final copy in _copies) {
      if (FileSystemEntity.typeSync(copy.folder, followLinks: false) ==
          FileSystemEntityType.notFound) {
        copy.staged.parent.renameSync(copy.folder);
      } else if (copy.reuseEmpty && _emptyFolder(copy.folder)) {
        copy.staged.renameSync(
          p.join(copy.folder, p.basename(copy.staged.path)),
        );
      } else {
        throw FileSystemException('attachment already exists', copy.folder);
      }
    }
  }

  Future<void> close() async {
    try {
      for (final copy in _copies) {
        if (await copy.staged.exists()) await copy.staged.delete();
        if (await copy.staged.parent.exists()) {
          await copy.staged.parent.delete();
        }
      }
      await _staging?.delete();
    } on FileSystemException {
      // A leftover staged file has no task reference. Sweep can collect it.
    }
  }

  static bool _emptyFolder(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.directory &&
      Directory(path).listSync().isEmpty;
}
