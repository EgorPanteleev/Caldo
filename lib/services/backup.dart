import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/digests/sha256.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../db/database.dart';
import '../models/task.dart';
import '../models/task_list.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../utils/platform.dart';
import 'attachments.dart';
import 'backup_bundle.dart';
import 'desktop.dart';
import 'file_sync.dart';
import 'sealing.dart';

part 'backup_import.dart';

/// Why a file could not be restored.
enum BackupProblem {
  /// Not a backup of Caldo's at all, or one cut short.
  notCaldo,

  /// Written by a Caldo whose database has columns this one does not know.
  newer,

  /// Android could not read or write the file.
  unreadable,
}

class BackupException implements Exception {
  final BackupProblem problem;
  const BackupException(this.problem);

  @override
  String toString() => 'BackupException(${problem.name})';
}

enum BackupFileState { bundled, onDevice, missing }

/// A copy of the groups, tasks, the log of
/// ticks and the settings — as one file the user keeps somewhere else.
///
/// The manifest carries SQLite rows and settings and leaves vault data
/// sealed. Manual backups also stream the referenced files that are on the
/// device. Automatic and older backups carry only the manifest.
///
/// It is written and read through Android's own document picker (the
/// `caldo/backup` channel in `MainActivity`), which can put it on Drive or
/// in Downloads and needs no storage permission. The automatic ones go
/// into a folder picked the same way once, which Caldo is let keep writing
/// into ([autoIfDue]). On a desktop it is the system's file dialog and a
/// plain path (`Desktop`): the folder is kept as where it is, and needs no
/// leave to be written into again.
class Backup {
  /// When the backup was taken.
  final DateTime savedAt;

  /// The database version the rows were written under.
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

  Backup._open({
    required this.savedAt,
    required this.schema,
    required this.tables,
    required this.settings,
    BackupBundle? bundle,
    Directory? openedIn,
  }) : _bundle = bundle,
       _openedIn = openedIn;

  /// The shape of the file itself, apart from the rows in it.
  static const format = 1;
  static const _bundleFormat = 2;

  static const _channel = MethodChannel('caldo/backup');

  int get taskCount => tables['tasks']?.length ?? 0;
  int get groupCount => tables['lists']?.length ?? 0;

  /// What is in Caldo now.
  static Future<Backup> take({DateTime? now}) async => Backup(
    savedAt: now ?? DateTime.now(),
    schema: AppDatabase.backupSchema,
    tables: await AppDatabase.instance.dump(),
    settings: await SettingsProvider.exported(),
  );

  Map<String, Object?> _metadata(int version) => {
    'app': 'caldo',
    'format': version,
    'schema': schema,
    'savedAt': savedAt.millisecondsSinceEpoch,
    'tables': tables,
    'settings': settings,
  };

  String encode() => jsonEncode(_metadata(format));

  /// Reads a legacy JSON backup.
  static Backup decode(String text) {
    try {
      return _fromManifest(jsonDecode(text));
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    }
  }

  static Backup _fromManifest(
    Object? json, {
    BackupBundle? bundle,
    Directory? openedIn,
  }) {
    if (json is! Map ||
        json['app'] != 'caldo' ||
        json['schema'] is! int ||
        json['savedAt'] is! int ||
        json['tables'] is! Map ||
        json['format'] is! int? ||
        json['settings'] is! Map?) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final schema = json['schema'] as int;
    final version = json['format'] as int? ?? 0;
    if (schema > AppDatabase.backupSchema ||
        version > (bundle == null ? format : _bundleFormat)) {
      throw const BackupException(BackupProblem.newer);
    }
    if (bundle != null && version != _bundleFormat) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final tables = <String, List<Map<String, Object?>>>{};
    for (final table in AppDatabase.backedUp) {
      final rows = (json['tables'] as Map)[table];
      if (rows == null) continue;
      if (rows is! List || rows.any((r) => r is! Map)) {
        throw const BackupException(BackupProblem.notCaldo);
      }
      tables[table] = [
        for (final row in rows) Map<String, Object?>.from(row as Map),
      ];
    }
    // Every task names a group and the oldest one is the default; a file
    // with none is not a backup anything could be read back from.
    if (tables['lists']?.isEmpty ?? true) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final backup = Backup._open(
      savedAt: DateTime.fromMillisecondsSinceEpoch(json['savedAt'] as int),
      schema: schema,
      tables: tables,
      settings: Map<String, Object?>.from(json['settings'] as Map? ?? const {}),
      bundle: bundle,
      openedIn: openedIn,
    );
    final named = backup._references;
    if (bundle != null &&
        bundle.files.keys.any((name) => named[name]?.storageFolder == null)) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    return backup;
  }

  static List<Attachment> _in(Map<String, Object?> row) => Task.attachmentsFrom(
    row['attachments'] is String ? row['attachments'] as String : null,
  );

  Map<String, Attachment> get _references => {
    for (final row in tables['tasks'] ?? const [])
      for (final a in _in(row)) a.file: a,
  };

  List<({String name, BackupFileState state})> attachmentPreview() => [
    for (final a in _references.values)
      (
        name: a.name,
        state: _bundle?.files.containsKey(a.file) == true
            ? BackupFileState.bundled
            : _ownedCopy(Attachments.instance.dir, a) != null
            ? BackupFileState.onDevice
            : BackupFileState.missing,
      ),
  ];

  /// Only regular files in app-made directories may be read. In particular,
  /// neither a legacy row nor a symlink can add arbitrary files to a bundle.
  static File? _ownedCopy(String? root, Attachment attachment) {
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

  Future<void> writeBundle(File destination) async {
    final root = Attachments.instance.dir;
    await BackupBundle.write(destination, _metadata(_bundleFormat), {
      for (final a in _references.values) a.file: ?_ownedCopy(root, a),
    }, fileLimit: Desktop.attachmentLimit);
  }

  static Future<Directory> _scratch(String prefix) async {
    if (onDesktop) return Directory.systemTemp.createTemp(prefix);
    final cache = await _channel.invokeMethod<String>('cache');
    if (cache == null) throw const BackupException(BackupProblem.unreadable);
    return Directory(cache).createTemp(prefix);
  }

  /// Takes a full backup and has the user put it somewhere.
  static Future<bool> save(SettingsProvider settings) async {
    Directory? staging;
    try {
      final backup = await take();
      final day = backup.savedAt.toIso8601String().substring(0, 10);
      final name = 'caldo-$day.caldo';
      staging = await _scratch('caldo-export-');
      final file = File(p.join(staging.path, 'backup'));
      await backup.writeBundle(file);
      final saved = onDesktop
          ? await Desktop.saveBackup(name, file)
          : await _channel.invokeMethod<bool>('save', {
              'name': name,
              'path': file.path,
            });
      if (saved != true) return false;
      await settings.backedUp(backup.savedAt);
      return true;
    } on PlatformException {
      throw const BackupException(BackupProblem.unreadable);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } on FormatException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (staging != null) await _discardDocument(staging);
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
  static Future<({String uri, String name})?> chooseFolder() async {
    if (onDesktop) {
      final path = await Desktop.pickFolder();
      return path == null ? null : (uri: path, name: Desktop.shown(path));
    }
    final Map<Object?, Object?>? folder;
    try {
      folder = await _channel.invokeMapMethod<Object?, Object?>('folder');
    } on PlatformException {
      throw const BackupException(BackupProblem.unreadable);
    }
    if (folder == null) return null;
    return (uri: folder['uri'] as String, name: folder['name'] as String);
  }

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
      if (onDesktop) {
        await Desktop.writeInto(
          folder,
          name,
          autoPrefix,
          backup.encode(),
          autoKept,
        );
      } else {
        await _channel.invokeMethod<bool>('write', {
          'folder': folder,
          'name': name,
          'prefix': autoPrefix,
          'text': backup.encode(),
          'keep': autoKept,
        });
      }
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
        final backup = _fromManifest(
          bundle.manifest,
          bundle: bundle,
          openedIn: openedIn,
        );
        await bundle.verify();
        return backup;
      }
      if (await file.length() > BackupBundle.metadataLimit) {
        throw const BackupException(BackupProblem.notCaldo);
      }
      return _fromManifest(
        jsonDecode(await file.readAsString()),
        openedIn: openedIn,
      );
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    }
  }

  /// Android streams the selected document into a private file, rather
  /// than sending attachment bytes across a platform channel.
  static Future<Backup?> open() async {
    Directory? staging;
    var opened = false;
    try {
      if (onDesktop) {
        final file = await Desktop.chooseBackup();
        return file == null ? null : await read(file);
      }
      staging = await _scratch('caldo-import-');
      final file = File(p.join(staging.path, 'backup'));
      final picked = await _channel.invokeMethod<bool>('open', {
        'path': file.path,
      });
      if (picked != true) return null;
      final backup = await read(file, openedIn: staging);
      opened = true;
      return backup;
    } on PlatformException {
      throw const BackupException(BackupProblem.unreadable);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (!opened && staging != null) await _discardDocument(staging);
    }
  }

  /// Lets go of the selected Android document after confirmation or cancel.
  Future<void> close() async {
    if (_openedIn case final staging?) await _discardDocument(staging);
  }

  static Future<void> _discardDocument(Directory staging) async {
    try {
      final file = File(p.join(staging.path, 'backup'));
      if (await file.exists()) await file.delete();
      if (await staging.exists()) await staging.delete();
    } on FileSystemException {
      // The scratch copy is in an application-private temporary directory.
    }
  }

  /// Previews supported data for a separate, additive copy into an account.
  BackupImport prepareImport() {
    try {
      return BackupImport._from(this);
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
    final copies = <({File staged, String folder, bool reuseEmpty})>[];
    final kept = <File>[];
    final replacements = <String, String>{};
    Directory? staging;
    late Map<String, Object?> portable;
    late String settingsJournal;
    try {
      portable = SettingsProvider.checkBackupSettings(this.settings);
      settingsJournal = jsonEncode(portable);
      final bundle = _bundle;
      if (bundle != null && bundle.files.isNotEmpty) {
        if (root == null) throw const BackupException(BackupProblem.unreadable);
        final home = await Directory(root).create(recursive: true);
        if (FileSystemEntity.typeSync(root, followLinks: false) !=
            FileSystemEntityType.directory) {
          throw FileSystemException('attachment directory changed', root);
        }
        staging = await home.createTemp('.caldo-restore-');
        final used = <String>{};
        final named = _references;
        for (final MapEntry(key: path, value: part) in bundle.files.entries) {
          final attachment = named[path]!;
          final existing = _ownedCopy(root, attachment);
          if (existing != null && await BackupBundle.matches(existing, part)) {
            kept.add(existing);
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
          final directory = Directory(p.join(staging.path, key))..createSync();
          final staged = File(p.join(directory.path, name));
          final relative = '$key/$name';
          copies.add((staged: staged, folder: folder, reuseEmpty: reuseEmpty));
          if (relative != path) replacements[path] = relative;
          await bundle.stage(path, staged);
        }
      }
      final restored = {
        ...tables,
        if (tables['tasks'] case final rows?)
          'tasks': [for (final row in rows) _safeRow(row, replacements)],
      };
      await AppDatabase.instance.replaceAll(
        restored,
        portableSettings: settingsJournal,
        publishFiles: () {
          for (final existing in kept) {
            if (FileSystemEntity.typeSync(
                      existing.parent.path,
                      followLinks: false,
                    ) !=
                    FileSystemEntityType.directory ||
                FileSystemEntity.typeSync(existing.path, followLinks: false) !=
                    FileSystemEntityType.file) {
              throw FileSystemException('attachment changed', existing.path);
            }
          }
          for (final copy in copies) {
            if (FileSystemEntity.typeSync(copy.folder, followLinks: false) ==
                FileSystemEntityType.notFound) {
              copy.staged.parent.renameSync(copy.folder);
            } else if (copy.reuseEmpty && _emptyFolder(copy.folder)) {
              copy.staged.renameSync(
                p.join(copy.folder, p.basename(copy.staged.path)),
              );
            } else {
              throw FileSystemException(
                'attachment already exists',
                copy.folder,
              );
            }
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
      try {
        for (final copy in copies) {
          if (await copy.staged.exists()) await copy.staged.delete();
          if (await copy.staged.parent.exists()) {
            await copy.staged.parent.delete();
          }
        }
        await staging?.delete();
      } on FileSystemException {
        // A leftover staged file has no task reference. Sweep can collect it.
      }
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

  static bool _emptyFolder(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.directory &&
      Directory(path).listSync().isEmpty;

  static Map<String, Object?> _safeRow(
    Map<String, Object?> row,
    Map<String, String> replacements,
  ) {
    final attachments = _in(row);
    if (!attachments.any(
      (a) => a.storageFolder == null || replacements.containsKey(a.file),
    )) {
      return row;
    }
    return {
      ...row,
      'attachments': jsonEncode([
        for (final a in attachments)
          if (a.storageFolder != null)
            {...a.toJson(), 'file': replacements[a.file] ?? a.file},
      ]),
    };
  }
}
