import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_screen.dart';
import '../theme/app_theme.dart';
import '../theme/look.dart';
import '../theme/look_preset.dart';

/// A null origin identifies a selection written by a name-only client.
typedef PresetBase = ({String name, bool? builtIn});

/// The stored name and type of a setting.
final class Setting<T extends Object> {
  const Setting._(this.name);

  final String name;

  T? read(SharedPreferences prefs) => this is Setting<List<String>>
      ? prefs.getStringList(name) as T?
      : prefs.get(name) as T?;

  Future<bool> write(SharedPreferences prefs, T? value) =>
      _writeSetting(prefs, name, value);

  bool _accepts(Object value) => this is Setting<List<String>>
      ? value is List<Object?> && value.every((item) => item is String)
      : value is T;
}

Future<bool> _writeSetting(
  SharedPreferences prefs,
  String name,
  Object? value,
) => switch (value) {
  final bool v => prefs.setBool(name, v),
  final int v => prefs.setInt(name, v),
  final String v => prefs.setString(name, v),
  final List<Object?> v => prefs.setStringList(
    name,
    v.whereType<String>().toList(),
  ),
  _ => prefs.remove(name),
};

/// Reads and writes preferences without applying them to the running app.
abstract final class SettingsPreferences {
  static const startScreen = Setting<String>._('start_screen');
  static const hiddenScreens = Setting<List<String>>._('hidden_screens');
  static const themeMode = Setting<String>._('theme_mode');
  static const accent = Setting<String>._('accent_id');
  static const look = Setting<String>._('app_look');
  static const lookPresets = Setting<String>._('look_presets');
  static const lookBase = Setting<String>._('look_preset_base');
  static const _lookBaseSelection = Setting<List<String>>._(
    'look_preset_base_selection',
  );
  static const weekStart = Setting<bool>._('week_starts_monday');
  static const showCompleted = Setting<bool>._('show_completed');
  static const holidayCountry = Setting<String>._('holiday_country');
  static const showHolidays = Setting<bool>._('show_holidays');
  static const reminders = Setting<bool>._('reminders_enabled');
  static const reminderAt = Setting<int>._('reminder_minutes');
  static const reminderLead = Setting<int>._('reminder_lead');
  static const fullScreen = Setting<bool>._('full_screen_reminders');
  static const clock = Setting<bool>._('use_24_hour');
  static const deviceEvents = Setting<bool>._('show_device_events');
  static const hiddenCalendars = Setting<List<String>>._('hidden_calendars');
  static const language = Setting<String>._('language');
  static const lastBackup = Setting<int>._('last_backup');
  static const autoBackup = Setting<int>._('auto_backup_days');
  static const backupFolder = Setting<String>._('auto_backup_folder');
  static const backupFolderName = Setting<String>._('auto_backup_folder_name');
  static const lastAutoBackup = Setting<int>._('last_auto_backup');
  static const autoBackupFailed = Setting<bool>._('auto_backup_failed');
  static const dayAsHours = Setting<bool>._('day_as_hours');
  static const customColours = Setting<List<String>>._('custom_colours');

  // Calendar IDs and automatic backup folders belong to this device.
  static const _portable = <Setting<Object>>[
    startScreen,
    hiddenScreens,
    themeMode,
    accent,
    look,
    lookPresets,
    lookBase,
    _lookBaseSelection,
    weekStart,
    showCompleted,
    holidayCountry,
    showHolidays,
    reminders,
    reminderAt,
    reminderLead,
    fullScreen,
    clock,
    language,
    dayAsHours,
    customColours,
  ];

  static ({AppScreen chosen, Set<AppScreen> hidden}) navigation(
    SharedPreferences prefs,
  ) {
    final byName = AppScreen.values.asNameMap();
    final hidden = {
      for (final name in hiddenScreens.read(prefs) ?? const <String>[])
        ?byName[name],
    };
    return (
      chosen: byName[startScreen.read(prefs)] ?? AppScreen.schedule,
      hidden: hidden.length < AppScreen.values.length ? hidden : const {},
    );
  }

  static ({
    ThemeMode theme,
    AppAccent accent,
    Look look,
    List<LookPreset> presets,
    PresetBase? base,
  })
  appearance(SharedPreferences prefs) => (
    theme:
        ThemeMode.values.asNameMap()[themeMode.read(prefs)] ?? ThemeMode.dark,
    accent: AppAccent.byId(accent.read(prefs)),
    look: Look.fromStorage(prefs.get(look.name)),
    presets: LookPreset.fromStorage(prefs.get(lookPresets.name)),
    base: switch (_lookBaseSelection.read(prefs)) {
      ['built-in', final name] => (name: name, builtIn: true),
      ['saved', final name] => (name: name, builtIn: false),
      [] => null,
      _ => switch (lookBase.read(prefs)) {
        final name? => (name: name, builtIn: null),
        null => null,
      },
    },
  );

  // Keep the origin and name in one preference. An empty selection also
  // overrides a legacy name after the user deletes its saved preset.
  static Future<bool> savePresetBase(
    SharedPreferences prefs,
    LookPreset? preset,
  ) => _lookBaseSelection.write(
    prefs,
    preset == null
        ? []
        : [preset.isBuiltIn ? 'built-in' : 'saved', preset.name],
  );

  static Future<bool> saveLook(SharedPreferences prefs, Look value) =>
      look.write(prefs, value.isDefault ? null : value.toStorage());

  static Future<bool> savePresets(
    SharedPreferences prefs,
    List<LookPreset> presets,
  ) => lookPresets.write(
    prefs,
    presets.isEmpty ? null : LookPreset.toStorage(presets),
  );

  static Map<String, Object?> exportPortable(SharedPreferences prefs) => {
    for (final key in _portable) key.name: ?prefs.get(key.name),
  };

  static Map<String, Object?> checkPortable(Map<String, Object?> values) {
    final portable = <String, Object?>{};
    for (final key in _portable) {
      final value = values[key.name];
      if (value == null) continue;
      if (!key._accepts(value)) {
        throw const FormatException('backup setting type');
      }
      portable[key.name] = value;
    }
    return portable;
  }

  static Future<void> restorePortable(
    SharedPreferences prefs,
    Map<String, Object?> values,
  ) async {
    for (final key in _portable) {
      final saved = await _writeSetting(prefs, key.name, values[key.name]);
      if (!saved) throw PlatformException(code: 'restore_settings');
    }
  }
}
