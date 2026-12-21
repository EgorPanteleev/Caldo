import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../utils/platform.dart';
import 'backup_manifest.dart';
import 'desktop.dart';

/// Platform picking and transport for a portable backup document.
abstract final class BackupDocuments {
  static const _channel = MethodChannel('caldo/backup');

  static File stagedFile(Directory staging) =>
      File(p.join(staging.path, 'backup'));

  static Future<Directory> scratch(String prefix) async {
    if (onDesktop) return Directory.systemTemp.createTemp(prefix);
    final cache = await _channel.invokeMethod<String>('cache');
    if (cache == null) throw const BackupException(BackupProblem.unreadable);
    return Directory(cache).createTemp(prefix);
  }

  static Future<bool> save(String name, File file) async => onDesktop
      ? Desktop.saveBackup(name, file)
      : await _channel.invokeMethod<bool>('save', {
              'name': name,
              'path': file.path,
            }) ==
            true;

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

  static Future<void> write(
    String folder,
    String name,
    String prefix,
    String text,
    int keep,
  ) async {
    if (onDesktop) {
      await Desktop.writeInto(folder, name, prefix, text, keep);
    } else {
      await _channel.invokeMethod<bool>('write', {
        'folder': folder,
        'name': name,
        'prefix': prefix,
        'text': text,
        'keep': keep,
      });
    }
  }

  /// Android streams the selected document into a private file rather than
  /// sending bytes across the platform channel.
  static Future<({File file, Directory? staging})?> pick() async {
    if (onDesktop) {
      final file = await Desktop.chooseBackup();
      return file == null ? null : (file: file, staging: null);
    }
    final staging = await scratch('caldo-import-');
    var picked = false;
    try {
      final file = stagedFile(staging);
      picked =
          await _channel.invokeMethod<bool>('open', {'path': file.path}) ==
          true;
      return picked ? (file: file, staging: staging) : null;
    } finally {
      if (!picked) await discard(staging);
    }
  }

  static Future<void> discard(Directory staging) async {
    try {
      final file = stagedFile(staging);
      if (await file.exists()) await file.delete();
      if (await staging.exists()) await staging.delete();
    } on FileSystemException {
      // The scratch copy is in an application-private temporary directory.
    }
  }
}
