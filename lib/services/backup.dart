import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../db/database.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import 'attachments.dart';
import 'backup_attachment_storage.dart';
import 'backup_bundle.dart';
import 'backup_documents.dart';
import 'backup_import.dart';
import 'backup_manifest.dart';
import 'desktop.dart';

export 'backup_import.dart' show BackupImport;
export 'backup_manifest.dart'
    show BackupException, BackupFileState, BackupProblem;

/// A copy of the groups, tasks, the log of
/// ticks and the settings — as one file the user keeps somewhere else.
///
/// The manifest carries SQLite rows and settings and leaves vault data
/// sealed. Manual backups also stream the referenced files that are on the
/// device. Automatic and older backups carry only the manifest.
///
/// It is written and read through Android's own document picker (the
/// `caldo/backup` channel), which can put it on Drive or
/// in Downloads and needs no storage permission. The automatic ones go
/// into a folder picked the same way once, which Caldo is let keep writing
/// into ([autoIfDue]). On a desktop it is the system's file dialog and a
/// plain path (`Desktop`): the folder is kept as where it is, and needs no
/// leave to be written into again.
class Backup {
  final DateTime savedAt;
  final int schema;
  final Map<String, List<Map<String, Object?>>> tables;
  final Map<String, Object?> settings;
  final BackupBundle? _bundle;
  final Directory? _openedIn;

  const Backup({
    required this.savedAt,
    required this.schema,
    required this.tables,
    required this.settings,
  }) : _bundle = null,
       _openedIn = null;

  Backup._open(
    BackupManifest manifest, {
    BackupBundle? bundle,
    Directory? openedIn,
  }) : savedAt = manifest.savedAt,
       schema = manifest.schema,
       tables = manifest.tables,
       settings = manifest.settings,
       _bundle = bundle,
       _openedIn = openedIn;

  static const format = BackupManifest.legacyFormat;

  BackupManifest get _manifest => BackupManifest(
    savedAt: savedAt,
    schema: schema,
    tables: tables,
    settings: settings,
  );

  int get taskCount => tables['tasks']?.length ?? 0;
  int get groupCount => tables['lists']?.length ?? 0;

  /// What is in Caldo now.
  static Future<Backup> take({DateTime? now}) async => Backup(
    savedAt: now ?? DateTime.now(),
    schema: AppDatabase.backupSchema,
    tables: await AppDatabase.instance.dump(),
    settings: await SettingsProvider.exported(),
  );

  String encode() => _manifest.encode();

  static BackupManifest _decodeManifest(String text) => BackupManifest.decode(
    text,
    maxSchema: AppDatabase.backupSchema,
    supportedTables: AppDatabase.backedUp,
  );

  /// Reads a legacy JSON backup.
  static Backup decode(String text) => Backup._open(_decodeManifest(text));

  List<({String name, BackupFileState state})> attachmentPreview() {
    final root = Attachments.instance.dir;
    return _manifest.attachmentPreview(
      isBundled: (path) => _bundle?.files.containsKey(path) == true,
      onDevice: (attachment) =>
          BackupAttachmentStorage.ownedCopy(root, attachment) != null,
    );
  }

  Future<void> writeBundle(File destination) async {
    final root = Attachments.instance.dir;
    await BackupBundle.write(
      destination,
      _manifest.metadata(BackupManifest.bundleFormat),
      {
        for (final a in _manifest.references.values)
          a.file: ?BackupAttachmentStorage.ownedCopy(root, a),
      },
      fileLimit: Desktop.attachmentLimit,
    );
  }

  /// Takes a full backup and has the user put it somewhere.
  static Future<bool> save(SettingsProvider settings) async {
    Directory? staging;
    try {
      final backup = await take();
      final day = backup.savedAt.toIso8601String().substring(0, 10);
      final name = 'caldo-$day.caldo';
      staging = await BackupDocuments.scratch('caldo-export-');
      final file = BackupDocuments.stagedFile(staging);
      await backup.writeBundle(file);
      if (!await BackupDocuments.save(name, file)) return false;
      await settings.backedUp(backup.savedAt);
      return true;
    } on PlatformException {
      throw const BackupException(BackupProblem.unreadable);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } on FormatException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (staging != null) await BackupDocuments.discard(staging);
    }
  }

  /// What the automatic backups are called, ahead of their date. Kept apart
  /// from a saved one's name so that clearing out the old ones can never
  /// take a file the user saved by hand into the same folder.
  static const autoPrefix = 'caldo-auto-';

  /// How many automatic backups are left in the folder: a week of them
  /// daily, about two months weekly. Each is a few hundred kilobytes.
  static const autoKept = 7;

  /// One automatic backup at a time: the app can come back to the front
  /// while the last one is still being written.
  static bool _writing = false;

  /// Has the user pick a folder for the automatic backups and lets Caldo
  /// keep writing into it, or null if they backed out.
  static Future<({String uri, String name})?> chooseFolder() =>
      BackupDocuments.chooseFolder();

  /// Whether a backup taken every [every] days, the last at [last], is due
  /// again at [now]. Counted in days on the calendar, so a daily one is
  /// due on the first opening of each day rather than 24 hours after the
  /// last.
  static bool due(int every, DateTime? last, DateTime now) {
    if (every <= 0) return false;
    if (last == null) return true;
    // In UTC, so a clock change between the two is not an hour short of a
    // day.
    final from = DateTime.utc(last.year, last.month, last.day);
    final to = DateTime.utc(now.year, now.month, now.day);
    return to.difference(from).inDays >= every;
  }

  /// Saves a backup into the chosen folder if one is due, or at once when
  /// [now] is asked for — a folder just chosen should have one in it.
  ///
  /// Asked on opening and on every return to the app, rather than by a job
  /// in the background: nothing changes while Caldo is shut but what a
  /// reminder's buttons or the widget's ticks do, and those are in the next
  /// one. A copy that cannot be written is said in Settings and tried again
  /// on the next return.
  static Future<void> autoIfDue(
    SettingsProvider settings, {
    bool now = false,
  }) async {
    if (Desktop.updateAcceptance case final accepted?) await accepted;
    if (_writing) return;
    final plan = await SettingsProvider.storedAutoBackup();
    final folder = plan.folder;
    if (_writing || folder == null || plan.every <= 0) return;
    if (!now && !due(plan.every, plan.last, DateTime.now())) return;
    _writing = true;
    try {
      final backup = await take();
      final day = backup.savedAt.toIso8601String().substring(0, 10);
      final name = '$autoPrefix$day.json';
      await BackupDocuments.write(
        folder,
        name,
        autoPrefix,
        backup.encode(),
        autoKept,
      );
      await settings.autoBackedUp(backup.savedAt);
    } on PlatformException {
      await settings.autoBackupNotSaved();
    } on FileSystemException {
      await settings.autoBackupNotSaved();
    } finally {
      _writing = false;
    }
  }

  /// Verifies the contents and reads the task snapshot for preview.
  /// Staging waits until the user confirms the restore.
  static Future<Backup> read(File file, {Directory? openedIn}) async {
    try {
      final bundle = await BackupBundle.read(
        file,
        fileLimit: Desktop.attachmentLimit,
      );
      if (bundle != null) {
        final manifest = BackupManifest.fromJson(
          bundle.manifest,
          maxSchema: AppDatabase.backupSchema,
          supportedTables: AppDatabase.backedUp,
          bundlePaths: bundle.files.keys,
        );
        await bundle.verify();
        return Backup._open(manifest, bundle: bundle, openedIn: openedIn);
      }
      if (await file.length() > BackupBundle.metadataLimit) {
        throw const BackupException(BackupProblem.notCaldo);
      }
      return Backup._open(
        _decodeManifest(await file.readAsString()),
        openedIn: openedIn,
      );
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    }
  }

  /// Opens a selected backup and keeps its Android scratch copy for restore.
  static Future<Backup?> open() async {
    Directory? staging;
    var opened = false;
    try {
      final picked = await BackupDocuments.pick();
      if (picked == null) return null;
      staging = picked.staging;
      final backup = await read(picked.file, openedIn: staging);
      opened = true;
      return backup;
    } on PlatformException {
      throw const BackupException(BackupProblem.unreadable);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (!opened && staging != null) await BackupDocuments.discard(staging);
    }
  }

  /// Lets go of the selected Android document after confirmation or cancel.
  Future<void> close() async {
    if (_openedIn case final staging?) await BackupDocuments.discard(staging);
  }

  /// Previews supported data for a separate, additive copy into an account.
  BackupImport prepareImport() {
    try {
      return BackupImport.fromManifest(_manifest, _bundle);
    } on TypeError {
      throw const BackupException(BackupProblem.notCaldo);
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on ArgumentError {
      throw const BackupException(BackupProblem.notCaldo);
    }
  }

  /// Stages verified files before replacing the SQLite snapshot. A failed
  /// publication rolls back the rows. Complete copies published before a
  /// crash can remain unreferenced, with existing copies left intact.
  Future<void> restore(SettingsProvider settings, TaskProvider tasks) =>
      SettingsProvider.serializeBackupRestore(() => _restore(settings, tasks));

  Future<void> _restore(SettingsProvider settings, TaskProvider tasks) async {
    final root = Attachments.instance.dir;
    final attachments = BackupRestoreFiles();
    late Map<String, Object?> portable;
    late String settingsJournal;
    try {
      portable = SettingsProvider.checkBackupSettings(this.settings);
      settingsJournal = jsonEncode(portable);
      if (_bundle case final bundle? when bundle.files.isNotEmpty) {
        await attachments.stage(bundle, _manifest.references, root);
      }
      await AppDatabase.instance.replaceAll(
        _manifest.restoreTables(attachments.replacements),
        portableSettings: settingsJournal,
        publishFiles: attachments.publish,
      );
    } on DatabaseException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      await attachments.close();
    }
    try {
      await settings.restore(portable);
      await AppDatabase.instance.finishBackupSettings(settingsJournal);
    } on PlatformException {
      // The committed task snapshot is usable. Startup can finish applying
      // its preferences from the journal.
    }
    await tasks.reloadRestored();
  }
}
