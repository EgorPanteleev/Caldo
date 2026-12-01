import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import 'app_theme.dart';
import 'look.dart';

/// An appearance kept under a name (Settings › Appearance › Presets): the
/// theme, the accent and the whole [Look]. The theme goes with it because a
/// surface's colour is set for dark and light apart, so the same look under
/// the other theme is not what was saved.
@immutable
class LookPreset {
  final String name;
  final ThemeMode themeMode;
  final AppAccent accent;
  final Look look;

  const LookPreset({
    required this.name,
    required this.themeMode,
    required this.accent,
    required this.look,
  });

  /// Whether the app is drawn as this preset has it.
  bool matches(ThemeMode themeMode, AppAccent accent, Look look) =>
      themeMode == this.themeMode &&
      accent.id == this.accent.id &&
      look == this.look;

  LookPreset named(String name) =>
      LookPreset(name: name, themeMode: themeMode, accent: accent, look: look);

  Map<String, Object> toJson() => {
    'name': name,
    'theme': themeMode.name,
    'accent': accent.id,
    'look': look.toStorage(),
  };

  /// One kept by [toJson], or null if it is past reading.
  static LookPreset? fromJson(Object? json) {
    if (json is! Map || json['name'] is! String) return null;
    final name = (json['name'] as String).trim();
    if (name.isEmpty) return null;
    return LookPreset(
      name: name,
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == json['theme'],
        orElse: () => ThemeMode.dark,
      ),
      accent: AppAccent.byId(json['accent'] as String?),
      look: Look.fromStorage(json['look']),
    );
  }

  /// The presets as one string, so a backup carries them as it does any
  /// other setting.
  static String toStorage(List<LookPreset> presets) =>
      jsonEncode([for (final preset in presets) preset.toJson()]);

  /// Reads what [toStorage] wrote, skipping what can't be read.
  static List<LookPreset> fromStorage(Object? value) {
    if (value is! String) return const [];
    try {
      final list = jsonDecode(value);
      if (list is! List) return const [];
      return [...list.map(fromJson).nonNulls];
    } catch (_) {
      return const [];
    }
  }
}
