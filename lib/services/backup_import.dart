import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'backup_attachment_storage.dart';
import 'backup_bundle.dart';
import 'backup_import_plan.dart';
import 'backup_manifest.dart';
import 'file_sync.dart';
import 'sealing.dart';

/// Saves the supported rows and verified files frozen by the preview.
class BackupImport {
  final BackupImportPlan _plan;
  final BackupBundle? _bundle;

  int get groups => _plan.groups.length;
  int get tasks => _plan.tasks.length;
  int get files => _plan.paths.length;
  int get skippedFiles => _plan.skippedFiles;

  BackupImport._(this._plan, this._bundle);

  factory BackupImport.fromManifest(
    BackupManifest manifest,
    BackupBundle? bundle,
  ) => BackupImport._(
    BackupImportPlan.fromManifest(
      manifest,
      bundle?.files ?? const {},
      fileLimit: FileSync.largest,
    ),
    bundle,
  );

  /// A signed-in, already-owned installation can copy offline. The caller
  /// rechecks the previewed session, and SQLite checks its owner at commit.
  Future<BackupCopyResult> save({
    required AppDatabase db,
    required String owner,
    required bool Function() isCurrent,
    required String? root,
  }) async {
    Directory? staging;
    final copies = <String, String>{};
    try {
      if (!isCurrent() || (await db.backupCopyOwner()) != owner) {
        return BackupCopyResult.wrongAccount;
      }
      if (_plan.paths.isNotEmpty) {
        final home = await BackupAttachmentStorage.openRoot(root);
        staging = await home.createTemp('.caldo-copy-');
        for (final path in _plan.paths) {
          final key = Sealing.uuid();
          final directory = await Directory(p.join(staging.path, key)).create();
          copies[path] = '$key/${p.basename(path)}';
          await _bundle!.stage(
            path,
            File(p.join(directory.path, p.basename(path))),
          );
        }
      }
      return await db.copyBackup(
        owner: owner,
        fingerprint: _plan.fingerprint,
        isCurrent: isCurrent,
        groups: _plan.groups,
        tasks: [
          for (final task in _plan.tasks)
            task.copyWith(
              attachments: [
                for (final a in task.attachments)
                  Attachment(
                    file: copies[a.file]!,
                    name: a.name,
                    mime: a.mime,
                    size: a.size,
                  ),
              ],
            ),
        ],
        publishFiles: () {
          if (root != null &&
              copies.isNotEmpty &&
              FileSystemEntity.typeSync(root, followLinks: false) !=
                  FileSystemEntityType.directory) {
            throw FileSystemException('attachment directory changed', root);
          }
          for (final copy in copies.values) {
            final key = p.dirname(copy);
            final to = p.join(root!, key);
            if (FileSystemEntity.typeSync(to, followLinks: false) !=
                FileSystemEntityType.notFound) {
              throw FileSystemException('attachment already exists', to);
            }
            final staged = File(p.join(staging!.path, copy));
            if (FileSystemEntity.typeSync(staged.path, followLinks: false) !=
                FileSystemEntityType.file) {
              throw FileSystemException(
                'staged attachment changed',
                staged.path,
              );
            }
            staged.parent.renameSync(to);
          }
        },
      );
    } on DatabaseException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (staging != null) {
        try {
          for (final copy in copies.values) {
            final file = File(p.join(staging.path, copy));
            if (await file.exists()) await file.delete();
            if (await file.parent.exists()) await file.parent.delete();
          }
          await staging.delete();
        } on FileSystemException {
          // Sweep can collect staged files left behind by a stopped import.
        }
      }
    }
  }
}
