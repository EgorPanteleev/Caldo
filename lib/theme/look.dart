import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'effects.dart';

/// How the app's surfaces are drawn, as Settings › Appearance › Surfaces
/// sets them: the effects each glass lays over what is under it, the
/// grain, and the cards' glass. Out of the box every number is what was
/// built and judged on the phone, so a user who never opens the page sees
/// nothing change.
///
/// Read statically ([current]) by the painters and the few widgets that
/// had these as constants, as [AppColors]' signals read `Tweaks`: the
/// whole app's theme is built again when it changes (`main.dart` selects
/// it), so whatever reads the theme is redrawn with it. Kept by
/// `SettingsProvider`, and carried by a backup.
@immutable
class Look {
  /// What each glass does to what passes under it, first to last
  /// ([Surface.stock] for one not set): a blur as built. One with none
  /// reads no copy of the screen, which costs nothing.
  final Map<Surface, List<Effect>> _effects;

  /// How much of the ground is laid over the blur, as a share of what was
  /// built (65% under the head, 60% in the bar).
  final double glassFill;

  /// How many of the screen's pixels one grain takes across. One is as
  /// built: grain at the finest the screen has.
  final double grainSize;

  /// The cards' frost, as a share of what was built.
  final double cardGrain;

  /// The grain on the glass — the head's, the tab bar's, the plus's, the
  /// chat field's — as a share of a card's. None as built: the glass was
  /// judged clear, and a grain on it was asked for as a choice.
  final double glassGrain;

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
    this.glassFill = 1,
    this.grainSize = 1,
    this.cardGrain = 1,
    this.glassGrain = 0,
    this.cardInk = 1,
    this.doneInk = 1,
    this.cardRim = 1,
    this.corners = 14,
  }) : _effects = effects;

  static const defaults = Look();

  /// The look in force. Set by `SettingsProvider`, never elsewhere.
  static Look current = defaults;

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

  /// What [glassFill] makes of a fill built at [alpha].
  double fillOf(double alpha) => (alpha * glassFill).clamp(0, 1);

  bool get isDefault => this == defaults;

  Map<String, double> get _fields => {
    'glassFill': glassFill,
    'grainSize': grainSize,
    'cardGrain': cardGrain,
    'glassGrain': glassGrain,
    'cardInk': cardInk,
    'doneInk': doneInk,
    'cardRim': cardRim,
    'corners': corners,
  };

  /// Only what differs from [defaults], so a later default still reaches
  /// a user who never moved it.
  String toStorage() => jsonEncode({
    for (final MapEntry(:key, :value) in _fields.entries)
      if (value != defaults._fields[key]) key: value,
    if (_effectsJson case final effects when effects.isNotEmpty)
      'effects': effects,
  });

  /// Reads what [toStorage] wrote; anything unreadable is as built.
  factory Look.fromStorage(Object? value) {
    if (value is! String) return defaults;
    try {
      final json = jsonDecode(value) as Map<String, Object?>;
      double read(String key, double stock, double least, double most) =>
          switch (json[key]) {
            final num n => n.toDouble().clamp(least, most),
            _ => stock,
          };
      const d = defaults;
      final kept = json['effects'];
      // Before each glass had effects of its own there was one blur for
      // them all, the chat field's at its share of it.
      final blur = json['blur'];
      return Look(
        effects: {
          for (final surface in Surface.values)
            if (kept is Map && kept[surface.name] != null)
              surface: effectsFromJson(kept[surface.name])
            else if (blur is num)
              surface: [
                if (blur > 0)
                  Effect(EffectKind.blur, {
                    'radius': blur.toDouble() * surface.built / 17,
                  }),
              ],
        }..removeWhere((s, list) => listEquals(list, s.stock)),
        glassFill: read('glassFill', d.glassFill, 0, 1.5),
        grainSize: read('grainSize', d.grainSize, 1, 8),
        cardGrain: read('cardGrain', d.cardGrain, 0, 4),
        glassGrain: read('glassGrain', d.glassGrain, 0, 4),
        cardInk: read('cardInk', d.cardInk, 0, 2.5),
        doneInk: read('doneInk', d.doneInk, 0, 4),
        cardRim: read('cardRim', d.cardRim, 0, 1.75),
        corners: read('corners', d.corners, 0, 28),
      );
    } catch (_) {
      return defaults;
    }
  }

  Look copyWith({
    Map<Surface, List<Effect>>? effects,
    double? glassFill,
    double? grainSize,
    double? cardGrain,
    double? glassGrain,
    double? cardInk,
    double? doneInk,
    double? cardRim,
    double? corners,
  }) => Look(
    effects: effects ?? _effects,
    glassFill: glassFill ?? this.glassFill,
    grainSize: grainSize ?? this.grainSize,
    cardGrain: cardGrain ?? this.cardGrain,
    glassGrain: glassGrain ?? this.glassGrain,
    cardInk: cardInk ?? this.cardInk,
    doneInk: doneInk ?? this.doneInk,
    cardRim: cardRim ?? this.cardRim,
    corners: corners ?? this.corners,
  );

  @override
  bool operator ==(Object other) =>
      other is Look &&
      mapEquals(other._fields, _fields) &&
      jsonEncode(other._effectsJson) == jsonEncode(_effectsJson);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(_fields.values), jsonEncode(_effectsJson));
}
