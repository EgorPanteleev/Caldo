import 'dart:convert';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import 'app_theme.dart';
import 'effect_composition.dart';
import 'effect_settings.dart';
import 'look.dart';
import 'pipeline.dart';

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

  /// The presets the app comes with, listed apart from those kept and never
  /// renamed or deleted: Dark and Light, the app's own greys, and Indigo,
  /// Telegram's night blue. Each draws what floats over the screen — the
  /// head, the tab bar and its plus, the islands, the bars in the
  /// add field's place, menus and popups — as a glass, on one pipeline, so
  /// one edit to it reaches them all. Only looks, nothing drawn apart for
  /// them: what one sets can be set by hand on the Surfaces pages.
  static final builtIn = [
    LookPreset(
      name: 'Dark',
      themeMode: ThemeMode.dark,
      accent: AppAccent.byId('violet'),
      look: _frosted,
    ),
    LookPreset(
      name: 'Light',
      themeMode: ThemeMode.light,
      accent: AppAccent.byId('violet'),
      look: _frosted,
    ),
    LookPreset(
      name: 'Indigo',
      themeMode: ThemeMode.dark,
      accent: AppAccent.byId('blue'),
      look: _indigo,
    ),
  ];

  /// Whether it is one the app comes with ([builtIn]).
  bool get isBuiltIn => builtIn.contains(this);

  /// What floats over the screen, the surfaces on a built-in preset's
  /// glass. The fields are left out: a blur on them is never a glass.
  static const floating = [
    Surface.head,
    Surface.bar,
    Surface.islands,
    Surface.chatListIslands,
    Surface.chatIslands,
    Surface.actionBars,
    Surface.menus,
    Surface.popups,
  ];

  /// Dark's and Light's: a plain blur on a pipeline without a colour of its
  /// own, so each surface is laid in its own grey, let through enough to
  /// see what passes under — the menus and popups least, as words stand
  /// on them. The grey of a surface that lays its own over the palette
  /// (the menus') is the palette's own, so nothing else reading it moves.
  static final _frosted = Look(
    pipelines: [
      Pipeline(
        id: 1,
        name: 'Frost',
        effects: [
          Effect(EffectKind.blur, const {'radius': 24.0}),
        ],
      ),
    ],
    uses: {for (final surface in floating) surface: 1},
    colours: const {
      'dark.head': 0xB8111112,
      'dark.bar': 0xAD26262A,
      'dark.islands': 0x8C2C2C31,
      'dark.chatListIslands': 0x8C2C2C31,
      'dark.chatIslands': 0x8C2C2C31,
      'dark.actionBars': 0xCC2C2C31,
      'dark.menus': 0xD626262A,
      'dark.popups': 0xDB18181A,
      'light.head': 0xBFF7F7F8,
      'light.bar': 0xB8FFFFFF,
      'light.islands': 0x99E6E6EB,
      'light.chatListIslands': 0x99E6E6EB,
      'light.chatIslands': 0x99E6E6EB,
      'light.actionBars': 0xD1E6E6EB,
      'light.menus': 0xDBF1F1F3,
      'light.popups': 0xE0F7F7F8,
    },
  );

  /// Indigo: Telegram's night blue for the ground, the greys and the
  /// words, its blue for what the user wrote and the picked tab. Its glass
  /// blurs, then multiplies what is under by a steel blue — a blend that
  /// passes the blur, laid on its small copy ([EffectComposition.blurFirst]) — and
  /// lays a little noise over, under one navy for every surface on it.
  static final _indigo = Look(
    pipelines: [
      Pipeline(
        id: 1,
        name: 'Indigo glass',
        colours: const {'dark': 0x232F3D},
        opacity: 0.62,
        effects: [
          Effect(EffectKind.blur, const {'radius': 26.0}),
          Effect(EffectKind.color, {
            'colour': 0xFF7FA3CC,
            'blend': blendModes.indexOf('multiply'),
          }),
          Effect(EffectKind.noise, const {'noise': 0.12}),
        ],
      ),
    ],
    uses: {for (final surface in floating) surface: 1},
    colours: const {
      'dark.ground': 0xFF17212B,
      'dark.sidebar': 0xFF1D2733,
      'dark.panel': 0xFF1F2B38,
      'dark.calendar': 0xFF17212B,
      'dark.field': 0xFF263445,
      'dark.messageBar': 0xFF263445,
      'dark.text': 0xFFF5F7FA,
      'dark.muted': 0xFF7F91A4,
      'dark.faint': 0xFF566779,
      'dark.lines': 0xFF253242,
      'dark.selection': 0xFF2B4A6B,
      'dark.bubble': 0xFF2B5278,
    },
  );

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

  /// [presets] as text to hand on — pasted into a chat with an agent, or
  /// into another Caldo ([fromText]). The look is spelled out rather than
  /// kept as a string within, so it reads. A picture an Image effect lays
  /// is a path on this device and does not go with it.
  static String toText(List<LookPreset> presets) =>
      const JsonEncoder.withIndent('  ').convert({
        'caldo': 'presets',
        'presets': [
          for (final preset in presets)
            {...preset.toJson(), 'look': jsonDecode(preset.look.toStorage())},
        ],
      });

  /// The presets in [text]: as [toText] wrote it, or one or a list of them
  /// bare. Words around (a chat's, a code fence) are passed over, and so
  /// is anything without a name and a look.
  static List<LookPreset> fromText(String text) {
    final start = text.indexOf(RegExp(r'[{\[]'));
    final end = max(text.lastIndexOf('}'), text.lastIndexOf(']'));
    if (start < 0 || end < start) return const [];
    final Object? json;
    try {
      json = jsonDecode(text.substring(start, end + 1));
    } catch (_) {
      return const [];
    }
    final List<Object?> items = switch (json) {
      {'presets': final List list} => list,
      final List list => list,
      final Map one => [one],
      _ => const [],
    };
    return [
      for (final item in items)
        if (item is Map && item.containsKey('look'))
          ?fromJson({
            ...item,
            // [Look.fromStorage] reads the string it keeps.
            if (item['look'] is Map) 'look': jsonEncode(item['look']),
          }),
    ];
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
