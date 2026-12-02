import 'dart:convert';
import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart';

import 'app_theme.dart';
import 'effects.dart';
import 'pipeline.dart';
import 'tweaks.dart';

/// How the app's surfaces are drawn, as Settings › Appearance › Surfaces
/// sets them: each surface's colour, for the dark theme and the light one,
/// the effects each has — the ground, the panels, the cards, each glass —
/// the pipelines kept and the surfaces using them, and the cards' ink,
/// edge and corners. Out of the box every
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

  /// Each surface's colour away from its stock, as ARGB, by
  /// `<brightness>.<surface>`: a dark ground and a light one are both set.
  final Map<String, int> _colours;

  /// How deep a card's colour is, and a done card's, as shares of what was
  /// built.
  final double cardInk;
  final double doneInk;

  /// How strong a card's coloured edge is, as a share of what was built.
  final double cardRim;

  /// The radius a card's corners are cut to.
  final double corners;

  /// The pipelines kept, in the order they were saved.
  final List<Pipeline> pipelines;

  /// The pipeline each surface using one uses, by its id. A surface on one
  /// keeps its own colour and effects under it, back when it leaves.
  final Map<Surface, int> _uses;

  const Look({
    Map<Surface, List<Effect>> effects = const {},
    Map<String, int> colours = const {},
    this.cardInk = 1,
    this.doneInk = 1,
    this.cardRim = 1,
    this.corners = 14,
    this.pipelines = const [],
    Map<Surface, int> uses = const {},
  }) : _effects = effects,
       _colours = colours,
       _uses = uses;

  static const defaults = Look();

  /// The look in force. Set by `SettingsProvider`, never elsewhere.
  static Look current = defaults;

  /// What [toStorage] writes as `v`: 3 since a surface's colour is its
  /// own and not an effect. At 2 a glass's colour was laid by a tint
  /// effect; before, the glass's fill and grain, the cards' frost and the
  /// grain's size were sliders of their own. Both are read in
  /// ([Look.fromStorage]).
  static const _version = 3;

  static String _keyOf(Surface surface, Brightness brightness) =>
      '${brightness.name}.${surface.name}';

  /// [surface]'s colour as set for [brightness], or null at its stock:
  /// its pipeline's base, if it uses one that has a base for the theme,
  /// else its own.
  Color? colourOf(Surface surface, Brightness brightness) {
    final own = _ownColourOf(surface, brightness);
    final base = pipelineOf(surface)?.baseOf(brightness);
    if (base == null || !surface.coloured) return own;
    if (!surface.glass) return base;
    return base.withValues(
      alpha: pipelineOf(surface)!.opacity ?? own?.a ?? surface.fill,
    );
  }

  Color? _ownColourOf(Surface surface, Brightness brightness) =>
      switch (_colours[_keyOf(surface, brightness)]) {
        final int argb => Color(argb),
        null => null,
      };

  /// The pipeline [surface] uses, if any.
  Pipeline? pipelineOf(Surface surface) => switch (_uses[surface]) {
    final int id => pipelines.where((p) => p.id == id).firstOrNull,
    null => null,
  };

  /// The surfaces using [pipeline], in their order.
  List<Surface> usersOf(Pipeline pipeline) => [
    for (final surface in Surface.values)
      if (_uses[surface] == pipeline.id) surface,
  ];

  /// [surface] on [pipeline], or back on its own with null.
  Look using(Surface surface, Pipeline? pipeline) {
    assert(surface.effects, '$surface has no effects to take');
    return copyWith(
      uses: {..._uses}
        ..remove(surface)
        ..addAll({if (pipeline != null) surface: pipeline.id}),
    );
  }

  /// [pipeline] kept in the place of the one of its id, or added after the
  /// rest.
  Look withPipeline(Pipeline pipeline) {
    final at = pipelines.indexWhere((p) => p.id == pipeline.id);
    return copyWith(
      pipelines: at < 0
          ? [...pipelines, pipeline]
          : ([...pipelines]..[at] = pipeline),
    );
  }

  /// Without [pipeline]; the surfaces using it go back to their own.
  Look withoutPipeline(Pipeline pipeline) => copyWith(
    pipelines: [...pipelines.where((p) => p.id != pipeline.id)],
    uses: {..._uses}..removeWhere((_, id) => id == pipeline.id),
  );

  /// The id a pipeline saved now is given: one past the highest, so an id
  /// once deleted is not given again while one past it is kept.
  int get nextPipelineId =>
      pipelines.fold(0, (most, p) => p.id > most ? p.id : most) + 1;

  /// A new pipeline named [name], made of [surface]'s colour and effects as
  /// they are drawn — its colour for each theme it has one set for, and
  /// [colour], the one drawn now, for [brightness] — and [surface] on it,
  /// so nothing is seen to change.
  Look savePipeline(
    String name, {
    required Surface surface,
    required Brightness brightness,
    required Color colour,
  }) {
    var pipeline = Pipeline(
      id: nextPipelineId,
      name: name,
      opacity: surface.glass ? colour.a : null,
      effects: effectsOf(surface),
    );
    if (surface.coloured) {
      for (final b in Brightness.values) {
        pipeline = pipeline.withBase(
          b,
          b == brightness ? colour : colourOf(surface, b),
        );
      }
    }
    return withPipeline(pipeline).using(surface, pipeline);
  }

  /// The look as built, the pipelines still kept but none in use.
  Look get reset => Look(pipelines: pipelines);

  /// [surface]'s colour as drawn in [p], a palette of [brightness]: as set,
  /// else as built — a glass's from [p] as it stands, so a glass over a
  /// ground set to another colour is tinted with it.
  Color colourIn(Surface surface, AppPalette p, Brightness brightness) =>
      colourOf(surface, brightness) ?? stockColour(surface, p);

  /// [surface]'s colour as built, in [p].
  static Color stockColour(Surface surface, AppPalette p) {
    final colour = Tweaks.stockOf(p, surface.palette!);
    return surface.glass ? colour.withValues(alpha: surface.fill) : colour;
  }

  /// [surface] in [colour] for [brightness], or back at its stock with
  /// null. A surface on a pipeline sets the pipeline's base — with null,
  /// none — and a glass its opacity.
  Look withColour(Surface surface, Brightness brightness, Color? colour) {
    if (pipelineOf(surface) case final pipeline?) {
      return withPipeline(
        pipeline
            .withBase(brightness, colour)
            .copyWith(
              opacity: surface.glass && colour != null ? () => colour.a : null,
            ),
      );
    }
    return copyWith(
      colours: {..._colours}
        ..remove(_keyOf(surface, brightness))
        ..addAll({
          if (colour != null) _keyOf(surface, brightness): colour.toARGB32(),
        }),
    );
  }

  /// [p], a palette of [brightness], with the opaque surfaces' colours set
  /// here laid over it.
  AppPalette applyTo(AppPalette p, Brightness brightness) {
    var out = p;
    for (final surface in Surface.values) {
      if (surface.glass || surface.palette == null) continue;
      if (colourOf(surface, brightness) case final colour?) {
        out = out.withField(surface.palette!, colour);
      }
    }
    return out;
  }

  /// [surface]'s effects, first to last: its pipeline's, if it uses one.
  List<Effect> effectsOf(Surface surface) =>
      pipelineOf(surface)?.effects ?? _ownEffectsOf(surface);

  List<Effect> _ownEffectsOf(Surface surface) =>
      _effects[surface] ?? surface.stock;

  /// [surface] with [effects]; its stock is kept as not set, so a later
  /// stock still reaches a user who has it. A surface on a pipeline sets
  /// the pipeline's, for every surface using it.
  Look withEffects(Surface surface, List<Effect> effects) {
    if (pipelineOf(surface) case final pipeline?) {
      return withPipeline(pipeline.copyWith(effects: effects));
    }
    return copyWith(
      effects: {..._effects, surface: effects}
        ..removeWhere((s, list) => listEquals(list, s.stock)),
    );
  }

  /// The effects as kept: only the surfaces not at their stock.
  Map<String, Object> get _effectsJson => {
    for (final surface in Surface.values)
      if (!listEquals(_ownEffectsOf(surface), surface.stock))
        surface.name: [for (final e in _ownEffectsOf(surface)) e.toJson()],
  };

  List<Object> get _pipelinesJson => [for (final p in pipelines) p.toJson()];

  Map<String, int> get _usesJson => {
    for (final surface in Surface.values)
      if (_uses[surface] case final int id) surface.name: id,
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
    if (_colours.isNotEmpty) 'colours': _sortedColours,
    if (pipelines.isNotEmpty) 'pipelines': _pipelinesJson,
    if (_uses.isNotEmpty) 'uses': _usesJson,
  });

  Map<String, int> get _sortedColours => {
    for (final key in _colours.keys.toList()..sort()) key: _colours[key]!,
  };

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
    final colours = <String, int>{
      if (json['colours'] case final Map map)
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String && value is int && _known.contains(key))
            key: value & 0xFFFFFFFF,
    };
    final version = switch (json['v']) {
      final num v => v,
      _ => 0,
    };
    // A glass's tints, as their depths, when its colour was an effect.
    final tints = <Surface, List<double>>{
      for (final surface in Surface.glasses)
        if (kept is Map && kept[surface.name] is List)
          surface: [
            for (final e in kept[surface.name] as List)
              if (e is Map && e['kind'] == 'tint')
                switch (e['depth']) {
                  final num depth => depth.toDouble(),
                  _ => 100.0,
                },
          ],
    };
    if (version < 2) _readOld(json, effects, tints, groundGrain);
    if (version < 3) _tintsAsColours(tints, colours);
    final pipelines = <Pipeline>[
      if (json['pipelines'] case final List list)
        for (final item in list) ?Pipeline.fromJson(item),
    ];
    final ids = {for (final p in pipelines) p.id};
    final uses = <Surface, int>{
      if (json['uses'] case final Map map)
        for (final surface in Surface.values)
          if (map[surface.name] case final int id
              when surface.effects && ids.contains(id))
            surface: id,
    };
    return Look(
      effects: effects..removeWhere((s, list) => listEquals(list, s.stock)),
      colours: colours,
      cardInk: read('cardInk', d.cardInk, 0, 2.5),
      doneInk: read('doneInk', d.doneInk, 0, 4),
      cardRim: read('cardRim', d.cardRim, 0, 1.75),
      corners: read('corners', d.corners, 0, 28),
      pipelines: pipelines,
      uses: uses,
    );
  }

  static final _known = {
    for (final brightness in Brightness.values)
      for (final surface in Surface.values)
        if (surface.coloured) _keyOf(surface, brightness),
  };

  /// Reads a glass's tints, when its colour was an effect laid at a depth,
  /// into its colour: as built (one tint, at 100%) none is set; else the
  /// colour as built at the alpha the tints came to, for either theme.
  static void _tintsAsColours(
    Map<Surface, List<double>> tints,
    Map<String, int> colours,
  ) {
    for (final surface in Surface.glasses) {
      final depths = tints[surface];
      // Never written: the glass was at its stock, tint and all.
      if (depths == null || listEquals(depths, const [100.0])) continue;
      final alpha =
          1 -
          depths.fold(
            1.0,
            (clear, d) => clear * (1 - (surface.fill * d / 100).clamp(0, 1)),
          );
      for (final (brightness, palette) in [
        (Brightness.dark, AppPalette.dark),
        (Brightness.light, AppPalette.light),
      ]) {
        colours.putIfAbsent(
          _keyOf(surface, brightness),
          () => Tweaks.stockOf(
            palette,
            surface.palette!,
          ).withValues(alpha: alpha.toDouble()).toARGB32(),
        );
      }
    }
  }

  /// Reads the sliders a look had before they were effects into [effects]
  /// and [tints]: one blur for every glass (before each had its own run),
  /// the fill laid over the glass and the grain over that, the cards'
  /// frost, the ground's grain, and the grain's size for all of them.
  static void _readOld(
    Map<String, Object?> json,
    Map<Surface, List<Effect>> effects,
    Map<Surface, List<double>> tints,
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
        ...run,
        if (glassGrain > 0) grain(Surface.cardFrost * glassGrain),
      ];
      tints[surface] = [...?tints[surface], if (fill > 0) fill * 100];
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
    Map<String, int>? colours,
    double? cardInk,
    double? doneInk,
    double? cardRim,
    double? corners,
    List<Pipeline>? pipelines,
    Map<Surface, int>? uses,
  }) => Look(
    effects: effects ?? _effects,
    colours: colours ?? _colours,
    cardInk: cardInk ?? this.cardInk,
    doneInk: doneInk ?? this.doneInk,
    cardRim: cardRim ?? this.cardRim,
    corners: corners ?? this.corners,
    pipelines: pipelines ?? this.pipelines,
    uses: uses ?? _uses,
  );

  @override
  bool operator ==(Object other) =>
      other is Look &&
      jsonEncode(other._effectsJson) == jsonEncode(_effectsJson) &&
      mapEquals(other._colours, _colours) &&
      mapEquals(other._fields, _fields) &&
      listEquals(other.pipelines, pipelines) &&
      mapEquals(other._uses, _uses);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(_fields.values),
    jsonEncode(_effectsJson),
    jsonEncode(_sortedColours),
    jsonEncode(_pipelinesJson),
    jsonEncode(_usesJson),
  );
}
