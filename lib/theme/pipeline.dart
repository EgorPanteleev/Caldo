import 'dart:convert';
import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart';

import 'package:caldo_worker/utils/uuid.dart';
import 'effect_settings.dart';

/// A base colour and a run of effects kept under a name, as Blur my Shell
/// keeps its pipelines, for any surface with effects to use: the tab bar
/// and the head on one pipeline are drawn alike, and a change to it
/// reaches every surface using it. Kept in the [Look] (`Look.pipelines`),
/// so a preset and a backup carry them.
@immutable
class Pipeline {
  /// What a surface using it names it by, so a rename keeps it in use.
  final int id;
  final String name;

  /// Older looks can reuse an ID after deletion. Their last known name
  /// supplies the key until a rename records it. New pipelines carry a UUID.
  final String _restoreKey;

  /// Its base colour for each theme, as RGB, by the brightness's name: a
  /// surface's colour is set for dark and light apart, and so is this. A
  /// theme without one leaves each surface its own colour.
  final Map<String, int> _colours;

  /// The alpha the base colour is laid at, over a glass's effects or as
  /// a fill; null keeps each surface's own.
  final double? opacity;

  /// Drawn first to last, as a surface's own are.
  final List<Effect> effects;

  Pipeline({
    required this.id,
    required this.name,
    Map<String, int> colours = const {},
    this.opacity,
    this.effects = const [],
    String? restoreKey,
  }) : _restoreKey = restoreKey ?? _legacyKey(name),
       _colours = {
         for (final MapEntry(:key, :value) in colours.entries)
           key: value & 0xFFFFFF,
       };

  factory Pipeline.create({
    required int id,
    required String name,
    Map<String, int> colours = const {},
    double? opacity,
    List<Effect> effects = const [],
  }) => Pipeline(
    id: id,
    name: name,
    colours: colours,
    opacity: opacity,
    effects: effects,
    restoreKey: newUuid(),
  );

  static String _legacyKey(String name) => 'legacy:$name';

  bool matchesPreset(Pipeline other) =>
      id == other.id && _restoreKey == other._restoreKey;

  /// Its base colour for [brightness], opaque, or null for none.
  Color? baseOf(Brightness brightness) => switch (_colours[brightness.name]) {
    final int rgb => Color(0xFF000000 | rgb),
    null => null,
  };

  /// It with [colour] as its base for [brightness], or none with null.
  Pipeline withBase(Brightness brightness, Color? colour) => copyWith(
    colours: {..._colours}
      ..remove(brightness.name)
      ..addAll({if (colour != null) brightness.name: colour.toARGB32()}),
  );

  /// It kept again under [id] and [name].
  Pipeline copyAs({required int id, required String name}) => Pipeline.create(
    id: id,
    name: name,
    colours: _colours,
    opacity: opacity,
    effects: effects,
  );

  Pipeline copyWith({
    int? id,
    String? name,
    Map<String, int>? colours,
    double? Function()? opacity,
    List<Effect>? effects,
  }) => Pipeline(
    id: id ?? this.id,
    name: name ?? this.name,
    colours: colours ?? _colours,
    opacity: opacity == null ? this.opacity : opacity(),
    effects: effects ?? this.effects,
    restoreKey: _restoreKey,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    if (_restoreKey != _legacyKey(name)) 'restoreKey': _restoreKey,
    if (_colours.isNotEmpty)
      'colours': {
        for (final key in _colours.keys.toList()..sort()) key: _colours[key]!,
      },
    'opacity': ?opacity,
    'effects': [for (final e in effects) e.toJson()],
  };

  /// One kept by [toJson], or null if it is past reading.
  static Pipeline? fromJson(Object? json) {
    if (json is! Map || json['id'] is! int || json['name'] is! String) {
      return null;
    }
    return Pipeline(
      id: json['id'] as int,
      name: json['name'] as String,
      restoreKey: switch (json['restoreKey']) {
        final String key when key.isNotEmpty => key,
        _ => null,
      },
      colours: {
        if (json['colours'] case final Map map)
          for (final brightness in Brightness.values)
            if (map[brightness.name] case final int rgb) brightness.name: rgb,
      },
      opacity: switch (json['opacity']) {
        final num n => n.toDouble().clamp(0, 1),
        _ => null,
      },
      effects: effectsFromJson(json['effects']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Pipeline && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}
