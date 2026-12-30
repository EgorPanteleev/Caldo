import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../db/database.dart';
import '../models/task_list.dart';
import '../theme/app_theme.dart';
import '../theme/look.dart';
import '../theme/look_preset.dart';

abstract final class SettingsMigrations {
  // The full Caldo palettes before adopting Chagen's Dark and Graphite.
  static const _darkV12 = Look(
    showTabBarOutline: false,
    colours: {'dark.islands': 0x8C2C2C31},
  );

  static const graphiteV12 = Look(
    corners: 10,
    fillSelectedTabIcons: false,
    showTabBarOutline: false,
    colours: {
      'dark.ground': 0xFF18191B,
      'dark.sidebar': 0xFF202124,
      'dark.panel': 0xFF282A2E,
      'dark.head': 0xFF18191B,
      'dark.bar': 0xFF303238,
      'dark.field': 0xFF33353B,
      'dark.menus': 0xFF323439,
      'dark.popups': 0xFF282A2E,
      'dark.islands': 0xFF282A2E,
      'dark.selection': 0xFF494C55,
      'dark.islandSelection': 0xFF494C55,
      'dark.selectedTabIcons': 0xFFE1D9FF,
      'dark.lines': 0xFF42444A,
      'dark.text': 0xFFF5F5F6,
      'dark.muted': 0xFFAAADB6,
      'dark.faint': 0xFF9397A2,
    },
  );

  static bool matchesPreviousBuiltIn(
    LookPreset base,
    ThemeMode mode,
    AppAccent accent,
    Look look,
  ) {
    if (!base.isBuiltIn || look.sourceVersion >= 13) return false;
    if (mode != ThemeMode.dark || accent.id != 'violet') return false;
    return switch (base.name) {
      'Dark' =>
        look == _darkV12 ||
            (look.sourceVersion < 12 && look == LookPreset.darkFrost.look),
      'Graphite' => look == graphiteV12,
      _ => false,
    };
  }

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
