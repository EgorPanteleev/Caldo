import 'package:shared_preferences/shared_preferences.dart';

import '../db/database.dart';
import '../models/task_list.dart';

abstract final class SettingsMigrations {
  /// New tasks now inherit their group's colour. Move the old preference
  /// to the default group before retiring it.
  static Future<void> taskColourToGroup(SharedPreferences prefs) async {
    const key = 'default_task_style';
    final colour = prefs.getString(key);
    if (colour == null) return;
    final db = AppDatabase.instance;
    final lists = await db.getLists();
    if (lists.isNotEmpty) {
      await db.updateList(TaskList.oldest(lists).copyWith(styleId: colour));
    }
    await prefs.remove(key);
  }

  /// The old background and its grain were replaced by per-surface looks.
  static Future<void> retireBackground(SharedPreferences prefs) async {
    const key = 'app_background';
    if (prefs.containsKey(key)) await prefs.remove(key);
  }
}
