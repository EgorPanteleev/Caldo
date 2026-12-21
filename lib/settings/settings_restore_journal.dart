import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';

import '../db/database.dart';
import 'settings_preferences.dart';

/// Serializes a confirmed restore with startup replay of its SQLite journal.
abstract final class SettingsRestoreJournal {
  static Future<void> _restores = Future<void>.value();

  /// Order the SQLite replacement, preference replay and journal cleanup.
  /// A failed operation reports to its caller and releases the next one.
  static Future<void> serialize(Future<void> Function() restore) {
    final result = _restores.then((_) => restore());
    _restores = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static Future<void> recover() => serialize(() async {
    final db = AppDatabase.instance;
    final pending = await db.pendingBackupSettings();
    if (pending == null) return;
    try {
      await SettingsPreferences.restorePortable(
        await SharedPreferences.getInstance(),
        Map<String, Object?>.from(jsonDecode(pending) as Map),
      );
      await db.finishBackupSettings(pending);
    } on PlatformException {
      // Keep the committed journal for the next startup.
    }
  });
}
