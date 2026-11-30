import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'effects.dart';

/// How the app's surfaces are drawn, as Settings › Appearance › Surfaces
/// sets them: the effects each surface has — the ground, the cards, each
/// glass — and the cards' colour, edge and corners. Out of the box every
/// number is what was built and judged on the phone, so a user who never
/// opens the page sees nothing change.
///
/// Read statically ([current]) by the painters and the few widgets that
/// had these as constants, as [AppColors]' signals read `Tweaks`: the
/// whole app's theme is built again when it changes (`main.dart` selects
/// it), so whatever reads the theme is redrawn with it. Kept by
/// `SettingsProvider`, and carried by a backup.
@immutable
class Look {
  /// What each surface draws, first to last ([Surface.stock] for one not
  /// set). One with none reads no copy of anything, which costs nothing.
  final Map<Surface, List<Effect>> _effects;

  /// How deep a card's colour is, and a done card's, as shares of what was
  /// built.
  final double cardInk;
  final double doneInk;

  /// How strong a card's coloured edge is, as a share of what was built.
  final double cardRim;

  /// The radius a card's corners are cut to.
  final double corners;

  const Look({
    Map<Surface, List<Effect>> effects = const {},
    this.cardInk = 1,
    this.doneInk = 1,
    this.cardRim = 1,
    this.corners = 14,
  }) : _effects = effects;

  static const defaults = Look();

  /// The look in force. Set by `SettingsProvider`, never elsewhere.
  static Look current = defaults;

  /// What [toStorage] writes as `v`: 2 since the fill and the grain were
  /// effects. Before, the glass's fill and grain, the cards' frost and the
  /// grain's size were sliders of their own, read into effects
  /// ([Look.fromStorage]).
  static const _version = 2;

  /// [surface]'s effects, first to last.
  List<Effect> effectsOf(Surface surface) => _effects[surface] ?? surface.stock;

  /// [surface] with [effects]; its stock is kept as not set, so a later
  /// stock still reaches a user who has it.
  Look withEffects(Surface surface, List<Effect> effects) => copyWith(
    effects: {..._effects, surface: effects}
      ..removeWhere((s, list) => listEquals(list, s.stock)),
  );

  /// The effects as kept: only the surfaces not at their stock.
  Map<String, Object> get _effectsJson => {
    for (final surface in Surface.values)
      if (!listEquals(effectsOf(surface), surface.stock))
        surface.name: [for (final e in effectsOf(surface)) e.toJson()],
  };

  bool get isDefault => this == defaults;

  Map<String, double> get _fields => {
    'cardInk': cardInk,
    'doneInk': doneInk,
    'cardRim': cardRim,
    'corners': corners,
  };

  /// Only what differs from [defaults], so a later default still reaches
  /// a user who never moved it.
  String toStorage() => jsonEncode({
    'v': _version,
    for (final MapEntry(:key, :value) in _fields.entries)
      if (value != defaults._fields[key]) key: value,
    if (_effectsJson case final effects when effects.isNotEmpty)
      'effects': effects,
  });

  /// Reads what [toStorage] wrote; anything unreadable is as built. One
  /// written before the fill and the grain were effects has them read in:
  /// [groundGrain] is the ground's grain as the Background sheet had it,
  /// 0–100, 30 as built.
  factory Look.fromStorage(Object? value, {int? groundGrain}) {
    final Map<String, Object?> json;
    try {
      json = value is String
          ? jsonDecode(value) as Map<String, Object?>
          : const {};
    } catch (_) {
      return defaults;
    }
    double read(String key, double stock, double least, double most) =>
        switch (json[key]) {
          final num n => n.toDouble().clamp(least, most),
          _ => stock,
        };
    const d = defaults;
    final kept = json['effects'];
    final effects = {
      for (final surface in Surface.values)
        if (kept is Map && kept[surface.name] != null)
          surface: effectsFromJson(kept[surface.name]),
    };
    if (json['v'] case final num v when v >= _version) {
      // As written.
    } else {
      _readOld(json, effects, groundGrain);
    }
    return Look(
      effects: effects..removeWhere((s, list) => listEquals(list, s.stock)),
      cardInk: read('cardInk', d.cardInk, 0, 2.5),
      doneInk: read('doneInk', d.doneInk, 0, 4),
      cardRim: read('cardRim', d.cardRim, 0, 1.75),
      corners: read('corners', d.corners, 0, 28),
    );
  }

  /// Reads the sliders a look had before they were effects into [effects]:
  /// one blur for every glass (before each had its own run), the fill laid
  /// over the glass and the grain over that, the cards' frost, the ground's
  /// grain, and the grain's size for all of them.
  static void _readOld(
    Map<String, Object?> json,
    Map<Surface, List<Effect>> effects,
    int? groundGrain,
  ) {
    double read(String key, double stock, double most) => switch (json[key]) {
      final num n => n.toDouble().clamp(0, most),
      _ => stock,
    };
    final fill = read('glassFill', 1, 1.5);
    final glassGrain = read('glassGrain', 0, 4);
    final cardGrain = read('cardGrain', 1, 4);
    final size = read('grainSize', 1, 8).clamp(1, 8).roundToDouble();
    Effect grain(double depth) =>
        Effect(EffectKind.grain, {'depth': depth, if (size != 1) 'size': size});
    final blur = json['blur'];
    for (final surface in Surface.glasses) {
      final run =
          effects[surface] ??
          [
            if (blur is! num)
              Effect(EffectKind.blur, {'radius': surface.built})
            else if (blur > 0)
              Effect(EffectKind.blur, {
                'radius': blur.toDouble() * surface.built / 17,
              }),
          ];
      effects[surface] = [
        for (final e in run)
          // Its noise's grain was the look's size.
          if (e.kind == EffectKind.noise && size != 1)
            e.withValue('size', size)
          else
            e,
        if (fill > 0) Effect(EffectKind.tint, {'depth': fill * 100}),
        if (glassGrain > 0) grain(Surface.cardFrost * glassGrain),
      ];
    }
    effects[Surface.cards] = [
      if (cardGrain > 0) grain(Surface.cardFrost * cardGrain),
    ];
    // The ground's grain was the Background sheet's, 0.22% a step.
    final ground = (groundGrain ?? 30).clamp(0, 100);
    effects[Surface.ground] = [if (ground > 0) grain(ground * 22 / 100)];
  }

  Look copyWith({
    Map<Surface, List<Effect>>? effects,
    double? cardInk,
    double? doneInk,
    double? cardRim,
    double? corners,
  }) => Look(
    effects: effects ?? _effects,
    cardInk: cardInk ?? this.cardInk,
    doneInk: doneInk ?? this.doneInk,
    cardRim: cardRim ?? this.cardRim,
    corners: corners ?? this.corners,
  );

  @override
  bool operator ==(Object other) =>
      other is Look &&
      jsonEncode(other._effectsJson) == jsonEncode(_effectsJson) &&
      mapEquals(other._fields, _fields);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(_fields.values), jsonEncode(_effectsJson));
}
