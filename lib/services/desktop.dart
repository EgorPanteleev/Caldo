import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:file_selector_linux/file_selector_linux.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_linux/path_provider_linux.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../db/database.dart';
import 'attachment_ingestion.dart';
import 'local_attachment_files.dart';

/// What the activity does for the app on a phone, done on a desktop by the
/// app itself: where its files are kept, the system's dialogs for picking
/// and saving one, and handing a file to whatever program reads it.
///
/// On Android each of these is a channel answered in Kotlin, because each
/// needs an activity — a picker's result comes back to one, a file is
/// served to another app through a provider. A desktop handles those files
/// directly and talks to the runner for its native window (`onDesktop`).
class Desktop {
  Desktop._();

  /// Where Caldo keeps what it holds: the database, the attachments and,
  /// through `shared_preferences`, the settings — `~/.local/share/` and the
  /// application's id, unless XDG says otherwise.
  static String? _data;
  static String? _cache;

  static final _dialogs = FileSelectorLinux();
  static const _window = OptionalMethodChannel('caldo/window');

  static Future<void> setWindowGround({
    required int rgb,
    required bool lightControls,
  }) => _window.invokeMethod<void>('setGround', {
    'rgb': rgb,
    'lightControls': lightControls,
  });

  static bool get _inUpdateTrial =>
      Platform.environment['CALDO_UPDATE_TRIAL'] == '1';

  static Future<void>? _acceptance;

  /// Enables startup effects only after the runner has received the
  /// supervisor's durably recorded acceptance. The runner's private pipe
  /// carries that acknowledgement into Dart without waiting on GTK.
  static Future<void>? get updateAcceptance =>
      _inUpdateTrial ? _acceptance ??= _waitForAcceptance() : null;

  static Future<void> _waitForAcceptance() async {
    final fd = int.tryParse(
      Platform.environment['CALDO_UPDATE_ACCEPT_FD'] ?? '',
    );
    if (fd == null || fd < 3) {
      throw StateError('The Linux update runner did not provide acceptance.');
    }
    final signal = await File('/proc/self/fd/$fd').openRead().first;
    if (signal.length != 1 || signal.single != 0x63) {
      throw StateError('The Linux update was not accepted.');
    }
  }

  /// Finds the directories and points sqflite at them. Before anything
  /// reads a task: sqflite has no Linux side of its own, and without this
  /// the first read has nothing to answer it.
  static Future<void> start() async {
    final paths = PathProviderLinux();
    _data = await paths.getApplicationSupportPath();
    _cache = await paths.getApplicationCachePath();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(_data!);
    // A trial must open or upgrade SQLite before its first frame can
    // authorize dropping the previous bundle and database snapshot.
    if (_inUpdateTrial) {
      await AppDatabase.instance.database;
    }
  }

  /// The directory the attachments' copies are kept in.
  static String get attachments => p.join(_data!, 'attachments');

  static String? get cache => _cache;

  /// Where an update is downloaded to.
  static String get updates => p.join(_cache!, 'updates');

  /// The directory the program was installed as: the executable, and
  /// beside it the libraries and data it was built with.
  static String get bundle => p.dirname(Platform.resolvedExecutable);

  /// The version this build was labelled with, which Flutter writes beside
  /// the app's assets; null if it cannot be read.
  static Future<String?> version() async {
    try {
      final file = File(p.join(bundle, 'data/flutter_assets/version.json'));
      final json = jsonDecode(await file.readAsString());
      return json is Map ? json['version'] as String? : null;
    } on Object {
      return null;
    }
  }

  /// The icon installed beside the program, for a notification to wear;
  /// null when it is not there, as under `flutter run`.
  static String? get icon {
    final file = File(p.join(bundle, 'data/caldo.png'));
    return file.existsSync() ? file.path : null;
  }

  static const _images = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'];

  /// Has the user pick files — images only for [images] — and gives back
  /// where they are. Empty when they back out.
  static Future<List<String>> pickFiles({required bool images}) async {
    final picked = await _dialogs.openFiles(
      acceptedTypeGroups: [
        if (images) const XTypeGroup(label: 'Images', extensions: _images),
      ],
    );
    return [for (final file in picked) file.path];
  }

  static const attachmentLimit = attachmentFileLimit;

  static Future<IngestedAttachments> attach(
    List<String> paths, {
    String? into,
    int limit = attachmentLimit,
  }) => copyLocalAttachments(paths, into: into ?? attachments, limit: limit);

  static String mimeOf(String name) => mimeOfLocalAttachment(name);

  /// Opens the file or address at [target] in whatever program the desktop
  /// has for it. False when there is none, or nothing to ask.
  ///
  /// `xdg-open` answers once it has handed the file on, on every desktop
  /// that has a way to; where it has none of its own it runs the program
  /// itself and only returns when that is closed, so it is given a moment
  /// and then taken to have worked.
  static Future<bool> open(String target) async {
    try {
      final process = await Process.start('xdg-open', [target]);
      // Nothing reads what it prints; left unread, a full pipe would stop it.
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      final code = await process.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () => 0,
      );
      return code == 0;
    } on ProcessException {
      return false;
    }
  }

  static const _backupTypes = [
    XTypeGroup(label: 'Caldo', extensions: ['caldo', 'json']),
  ];

  /// Copies a complete bundle beside the chosen document before replacing it.
  static Future<bool> saveBackup(String name, File source) async {
    final place = await _dialogs.getSaveLocation(
      acceptedTypeGroups: _backupTypes,
      options: SaveDialogOptions(suggestedName: name),
    );
    if (place == null) return false;
    final destination = File(place.path);
    final staging = await destination.parent.createTemp('.caldo-backup-');
    final copy = File(p.join(staging.path, 'backup'));
    try {
      await source.copy(copy.path);
      await copy.rename(destination.path);
    } finally {
      if (await copy.exists()) await copy.delete();
      await staging.delete();
    }
    return true;
  }

  static Future<File?> chooseBackup() async {
    final picked = await _dialogs.openFile(
      acceptedTypeGroups: const [
        ..._backupTypes,
        XTypeGroup(label: '*'),
      ],
    );
    return picked == null ? null : File(picked.path);
  }

  /// Has the user pick a folder, or null if they back out.
  static Future<String?> pickFolder() => _dialogs.getDirectoryPath();

  /// A path as it is written for someone to read: from `~` where it is
  /// under their home. A folder's own name, which is what a phone shows,
  /// says too little here — every other one is called "Backups".
  static String shown(String path, {String? home}) {
    home ??= Platform.environment['HOME'];
    if (home == null || home.isEmpty) return path;
    if (path == home) return '~';
    return p.isWithin(home, path)
        ? p.join('~', p.relative(path, from: home))
        : path;
  }

  /// Writes [text] into [folder] as [name], and then deletes all but the
  /// latest [keep] of the files there starting with [prefix]. Their names
  /// carry the date, so the latest sort last; a file of any other name is
  /// never touched. A folder that has gone is not made again: the user
  /// chose a place, and one made in its stead is not it.
  static Future<void> writeInto(
    String folder,
    String name,
    String prefix,
    String text,
    int keep,
  ) async {
    final dir = Directory(folder);
    if (!await dir.exists()) {
      throw FileSystemException('no such folder', folder);
    }
    await File(p.join(folder, name)).writeAsString(text, flush: true);
    final ours = <String>[];
    await for (final entry in dir.list()) {
      final child = p.basename(entry.path);
      if (entry is File &&
          child.startsWith(prefix) &&
          child.endsWith('.json')) {
        ours.add(child);
      }
    }
    ours.sort();
    for (final old in ours.take(max(0, ours.length - keep))) {
      await File(p.join(folder, old)).delete();
    }
  }

  /// Bundles with a recovery launcher can update on a writable filesystem.
  static Future<bool> canUpdate() async {
    if (!File(_updater).existsSync()) return false;
    final parent = Directory(bundle).parent;
    try {
      final probe = await parent.createTemp('.caldo-write-');
      await probe.delete();
      return (await Process.run('python3', ['--version'])).exitCode == 0;
    } on FileSystemException {
      return false;
    } on ProcessException {
      return false;
    }
  }

  static String get _updater => p.join(bundle, 'data', 'caldo_update.py');

  /// Leaves after the supervisor has verified and staged the archive.
  /// Its stdin closes with this process, letting it take over the bundle
  /// and SQLite only after this instance has stopped using them. Returns
  /// false if the release needs a manual install.
  static Future<bool> replaceWith(String archive, String sha256) async {
    final helper = await Process.start('python3', [
      '-I',
      _updater,
      'install',
      bundle,
      archive,
      sha256,
      _data!,
    ], mode: ProcessStartMode.detachedWithStdio);
    // Keep diagnostics drained while preparing the bundle. This process
    // exits before the helper starts the replacement.
    helper.stderr.drain<void>().ignore();
    try {
      final ready = await helper.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((_) => true, orElse: () => '')
          .timeout(const Duration(minutes: 2));
      if (ready == 'manual') {
        helper.stdin.close().ignore();
        return false;
      }
      if (ready != 'ready') {
        throw FileSystemException('could not stage Linux update', archive);
      }
      helper.stdin.writeln('install');
      await helper.stdin.flush();
    } catch (_) {
      // On an aborted handoff the supervisor receives EOF without a commit.
      helper.stdin.close().ignore();
      rethrow;
    }
    // Leave stdin open until the process exits.
    exit(0);
  }
}
