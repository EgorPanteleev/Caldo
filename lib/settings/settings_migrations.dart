import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../db/database.dart';
import '../models/task_list.dart';
import '../theme/app_theme.dart';
import '../theme/effect_settings.dart' show Surface;
import '../theme/look.dart';
import '../theme/look_preset.dart';

abstract final class SettingsMigrations {
  // Only an exact match to the original preset can follow its new palette.
  // From v12 on, picking one of these colours is a deliberate edit.
  static const _firstReplyCircles = {
    'Dark': 0xFF655CD6,
    'Light': 0xFF7442AE,
    'Midnight Glass': 0xFFACDAFF,
    'Daylight Glass': 0xFF2A5FAE,
    'Graphite': 0xFFCDD1DB,
    'Forest': 0xFFA4E8BC,
    'Cocoa': 0xFFFFCF96,
    'Rose Paper': 0xFFB43A6D,
    'Dark Frost': 0xFFD6D9FF,
  };

  static bool matchesPreviousBuiltIn(
    LookPreset base,
    ThemeMode mode,
    AppAccent accent,
    Look look,
  ) {
    if (!base.isBuiltIn || look.sourceVersion >= 12) return false;
    final brightness = base.themeMode == ThemeMode.light
        ? Brightness.light
        : Brightness.dark;
    final circle = look.colourOf(Surface.replyCircle, brightness);
    if (circle != null && circle.toARGB32() != _firstReplyCircles[base.name]) {
      return false;
    }
    bool matches(LookPreset preset) => preset.matches(
      mode,
      accent,
      look.withColourOf(preset.look, Surface.replyCircle, brightness),
    );
    // Older Dark shipped with the blur now kept as Dark Frost.
    return matches(base) ||
        (circle == null &&
            base.name == 'Dark' &&
            matches(LookPreset.darkFrost));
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
