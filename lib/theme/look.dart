import 'dart:convert';
import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart';

import 'app_theme.dart';
import 'effect_composition.dart';
import 'effect_settings.dart';
import 'pipeline.dart';
import 'tweaks.dart';

/// How the app's surfaces are drawn, as Settings › Appearance › Surfaces
/// sets them: each surface's colour, for the dark theme and the light one,
/// the effects each has — a glass where they blur ([glassOf]) — the
/// signals' colours, the pipelines kept and the surfaces using them, and the cards'
/// ink, edge and corners. Out of the box every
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
  /// Kept for preset upgrades only. Equality compares appearances.
  final num sourceVersion;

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

  /// Whether selecting a tab fills its icon.
  final bool fillSelectedTabIcons;

  /// Whether the phone's tab bar draws its outer outline.
  final bool showTabBarOutline;

  /// The pipelines kept, in the order they were saved.
  final List<Pipeline> pipelines;

  /// The pipeline each surface using one uses, by its id. A surface on one
  /// keeps its own colour and effects under it, back when it leaves.
  final Map<Surface, int> _uses;

  /// Each signal's colour away from its stock, as ARGB: the same in both
  /// themes, as they were built.
  final Map<Signal, int> _signals;

  const Look({
    this.sourceVersion = _version,
    Map<Surface, List<Effect>> effects = const {},
    Map<String, int> colours = const {},
    this.cardInk = 1,
    this.doneInk = 1,
    this.cardRim = 1,
    this.corners = 14,
    this.fillSelectedTabIcons = true,
    this.showTabBarOutline = true,
    this.pipelines = const [],
    Map<Surface, int> uses = const {},
    Map<Signal, int> signals = const {},
  }) : _effects = effects,
       _colours = colours,
       _uses = uses,
       _signals = signals;

  static const defaults = Look();

  /// The look in force. Set by `SettingsProvider`, never elsewhere.
  static Look current = defaults;

  /// Version 12 distinguishes new colour picks from the original built-in
  /// reply circles. At 11 tab islands began to share one style.
  /// At 10 the chat list and open chats got their own island surfaces.
  /// At 9 buttons and the island
  /// selection took their settings from pills and chips. At 8 the
  /// message bar and usage limit card took theirs from Fields and Chat cards.
  /// At 7 the folders' tracks became islands, read in from `folders`.
  /// At 6 they became a surface of their
  /// own, not the fields'. At 5 a surface became a glass
  /// by its blur, not a switch of its own. At 4 the like surfaces were made one
  /// (the tab bar and the plus, the fields and the chat's, the menus for
  /// what was the raised grey) and the sheets given one of their own. At 3
  /// a surface's colour was its own and not an effect; at 2 a glass's
  /// colour was laid by a tint effect; before, the glass's fill and grain,
  /// the cards' frost and the grain's size were sliders of their own. All
  /// are read in ([Look.fromStorage]).
  static const _version = 12;

  static String _keyOf(Surface surface, Brightness brightness) =>
      '${brightness.name}.${surface.name}';

  /// [surface]'s colour as set for [brightness], or null at its stock:
  /// its pipeline's base, if it uses one that has a base for the theme,
  /// else its own.
  Color? colourOf(Surface surface, Brightness brightness) {
    final own = _ownColourOf(surface, brightness);
    final base = pipelineOf(surface)?.baseOf(brightness);
    if (base == null || !surface.coloured) return own;
    // Laid at the pipeline's opacity, else at the surface's own.
    return base.withValues(
      alpha: pipelineOf(surface)!.opacity ?? own?.a ?? stockFillOf(surface),
    );
  }

  Color? _ownColourOf(Surface surface, Brightness brightness) =>
      switch (_colours[_keyOf(surface, brightness)]) {
        final int argb => Color(argb),
        null => null,
      };

  /// The pipeline [surface] uses, if any.
  Pipeline? pipelineOf(Surface surface) => switch (_uses[surface]) {
    final int id => pipelineById(id),
    null => null,
  };

  Pipeline? pipelineById(int id) =>
      pipelines.where((p) => p.id == id).firstOrNull;

  Pipeline? presetPipelineFor(Pipeline pipeline) =>
      switch (pipelineById(pipeline.id)) {
        final saved? when pipeline.matchesPreset(saved) => saved,
        _ => null,
      };

  /// The surfaces using [pipeline], in their order.
  List<Surface> usersOf(Pipeline pipeline) => [
    for (final surface in Surface.values)
      if (_uses[surface] == pipeline.id) surface,
  ];

  /// Whether [surface] is drawn as a glass, its effects over what is under
  /// it, rather than over its own fill: whether they blur, where a blur
  /// reads what is under it ([Surface.frosts]).
  bool glassOf(Surface surface) =>
      surface.frosts && EffectComposition.glassy(effectsOf(surface));

  double stockFillOf(Surface surface, {List<Effect>? effects}) {
    final run = effects ?? effectsOf(surface);
    final fill = surface.fillAs(
      glass: surface.frosts && EffectComposition.glassy(run),
    );
    // An opaque stock tint would cover the lens as soon as it was added.
    return surface.frosts && EffectComposition.liquidGlass(run)
        ? fill.clamp(0, 0.45)
        : fill;
  }

  /// [signal]'s colour as set, or null as built.
  Color? signalOf(Signal signal) => switch (_signals[signal]) {
    final int argb => Color(argb),
    null => null,
  };

  /// [signal] in [colour], or back as built with null.
  Look withSignal(Signal signal, Color? colour) => copyWith(
    signals: {..._signals}
      ..remove(signal)
      ..addAll({
        if (colour != null && colour.toARGB32() != signal.stock.toARGB32())
          signal: colour.toARGB32(),
      }),
  );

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

  /// Reserve IDs held by the preset so deleting a pipeline and making
  /// another cannot give the new pipeline the deleted one's restore target.
  int nextPipelineId({Look? base}) =>
      [
        ...pipelines,
        ...?base?.pipelines,
      ].fold(0, (most, p) => p.id > most ? p.id : most) +
      1;

  /// A new pipeline named [name], made of [surface]'s colour and effects as
  /// they are drawn — its colour for each theme it has one set for, and
  /// [colour], the one drawn now, for [brightness] — and [surface] on it,
  /// so nothing is seen to change.
  Look savePipeline(
    String name, {
    required Surface surface,
    required Brightness brightness,
    required Color colour,
    Look? base,
  }) {
    var pipeline = Pipeline.create(
      id: nextPipelineId(base: base),
      name: name,
      opacity: colour.a,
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

  /// [base] with pipelines created since it was saved still available.
  Look resetTo(Look base) {
    var fresh = nextPipelineId(base: base);
    return base.copyWith(
      pipelines: [
        ...base.pipelines,
        for (final pipeline in pipelines)
          if (base.presetPipelineFor(pipeline) == null)
            base.pipelineById(pipeline.id) == null
                ? pipeline
                : pipeline.copyWith(id: fresh++),
      ],
    );
  }

  bool assignmentAs(Look base, Surface surface) {
    final current = pipelineOf(surface);
    final saved = base.pipelineOf(surface);
    return current == null
        ? saved == null
        : saved != null && current.matchesPreset(saved);
  }

  /// Restores the assignment, bringing back its pipeline if it was deleted.
  Look withAssignmentOf(Look base, Surface surface) {
    if (assignmentAs(base, surface)) return this;
    final saved = base.pipelineOf(surface);
    if (saved == null) return using(surface, null);
    final existing = pipelineById(saved.id);
    if (existing == null) return withPipeline(saved).using(surface, saved);
    if (existing.matchesPreset(saved)) return using(surface, existing);

    // Both pipelines need to survive. Move the live pipeline together with
    // its assignments before restoring the preset's ID for the target surface.
    final fresh = nextPipelineId(base: base);
    return copyWith(
      pipelines: [
        for (final pipeline in pipelines)
          if (pipeline.id == existing.id)
            pipeline.copyWith(id: fresh)
          else
            pipeline,
        saved,
      ],
      uses: {
        for (final entry in _uses.entries)
          entry.key: entry.value == existing.id ? fresh : entry.value,
      },
    ).using(surface, saved);
  }

  /// Restores one pipeline and the assignments that involved it.
  Look withPipelineOf(Look base, int id) {
    final pipeline = pipelineById(id);
    final saved = pipeline == null ? null : base.presetPipelineFor(pipeline);
    if (saved == null) return this;
    var restored = withPipeline(saved);
    for (final surface in Surface.withEffects) {
      if (_uses[surface] == id || base._uses[surface] == id) {
        restored = restored.withAssignmentOf(base, surface);
      }
    }
    return restored;
  }

  /// Restores the active colour controls, including inherited pipeline values.
  Look withColourOf(Look base, Surface surface, Brightness brightness) {
    if (pipelineOf(surface) case final pipeline?) {
      final saved = base.presetPipelineFor(pipeline);
      if (saved == null) return this;
      return withPipeline(
        pipeline
            .withBase(brightness, saved.baseOf(brightness))
            .copyWith(opacity: () => saved.opacity),
      );
    }
    return withColour(surface, brightness, base.colourOf(surface, brightness));
  }

  bool colourAs(Look base, Surface surface, Brightness brightness) =>
      this == withColourOf(base, surface, brightness);

  /// Restores the run being edited, including a shared pipeline's run.
  Look withEffectsOf(Look base, Surface surface) {
    if (pipelineOf(surface) case final pipeline?) {
      final saved = base.presetPipelineFor(pipeline);
      return saved == null ? this : withEffects(surface, saved.effects);
    }
    return withEffects(
      surface,
      base.effectsSet(surface) ? base.effectsOf(surface) : null,
    );
  }

  bool effectsAs(Look base, Surface surface) =>
      this == withEffectsOf(base, surface);

  /// Every signal's colour as [base] has it.
  Look withSignalsOf(Look base) => copyWith(signals: base._signals);

  /// Whether every signal is coloured as in [base].
  bool signalsAs(Look base) => mapEquals(_signals, base._signals);

  /// [surface]'s colour as drawn in [p], a palette of [brightness]: as set,
  /// else as built.
  Color colourIn(Surface surface, AppPalette p, Brightness brightness) =>
      colourOf(surface, brightness) ?? stockIn(surface, p, brightness);

  /// [surface]'s colour as built, in [p], a palette of [brightness], at
  /// the alpha it is built with. One that lays its
  /// colour over the palette's ([Surface.owns]) is built of the palette as
  /// shipped; the rest of [p] as it stands, so a glass over a ground set to
  /// another colour is tinted with it, and the chips follow the fields.
  /// The islands and message bar use the shipped field colour as well.
  /// The outline's unset colour follows the effective field and muted text.
  Color stockIn(Surface surface, AppPalette p, Brightness brightness) {
    if (surface == Surface.outlines) return p.defaultRim;
    if (surface == Surface.selectedTabIcons) {
      return brightness == Brightness.dark
          ? const Color(0xFF35A7F6)
          : const Color(0xFF0062AC);
    }
    final from =
        surface.owns ||
            surface == Surface.islands ||
            surface == Surface.chatIslands ||
            surface == Surface.messageBar
        ? Tweaks.instance.applyTo(
            brightness == Brightness.dark ? AppPalette.dark : AppPalette.light,
            brightness.name,
          )
        : p;
    final colour =
        surface.fixed ?? Tweaks.stockOf(from, surface.palette ?? 'panel');
    return colour.withValues(alpha: colour.a * stockFillOf(surface));
  }

  /// [surface] in [colour] for [brightness], or back at its stock with
  /// null. A surface on a pipeline sets the pipeline's base — with null,
  /// none — and its opacity.
  Look withColour(Surface surface, Brightness brightness, Color? colour) {
    if (pipelineOf(surface) case final pipeline?) {
      return withPipeline(
        pipeline
            .withBase(brightness, colour)
            .copyWith(opacity: colour != null ? () => colour.a : null),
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

  /// [p], a palette of [brightness], with the colours set here of the
  /// surfaces that own one of its colours ([Surface.owns]) laid over it,
  /// opaque: what reads the palette rather than drawing a surface follows
  /// them. The outlines keep their alpha: one is only ever drawn, never
  /// laid under anything, and faded is how it is made quieter or gone.
  AppPalette applyTo(AppPalette p, Brightness brightness) {
    var out = p;
    for (final surface in Surface.values) {
      if (!surface.owns) continue;
      if (colourOf(surface, brightness) case final colour?) {
        out = out.withField(
          surface.palette!,
          surface == Surface.outlines ? colour : colour.withValues(alpha: 1),
        );
      }
    }
    return out;
  }

  /// [surface]'s effects, first to last: its pipeline's, if it uses one.
  List<Effect> effectsOf(Surface surface) =>
      pipelineOf(surface)?.effects ?? _ownEffectsOf(surface);

  List<Effect> _ownEffectsOf(Surface surface) =>
      _effects[surface] ?? surface.stock;

  /// Whether [surface]'s effects have been set, on it or by a pipeline,
  /// rather than being as built.
  bool effectsSet(Surface surface) =>
      pipelineOf(surface) != null || _effects.containsKey(surface);

  /// Whether [surface]'s colour for [brightness] has been set, on it or by
  /// its pipeline.
  bool colourSet(Surface surface, Brightness brightness) =>
      colourOf(surface, brightness) != null;

  /// An untouched calendar can sit directly on a custom Screens surface.
  bool calendarUsesGround(Brightness brightness) =>
      (colourSet(Surface.ground, brightness) || effectsSet(Surface.ground)) &&
      !colourSet(Surface.calendar, brightness) &&
      !effectsSet(Surface.calendar);

  /// [surface] with [effects] — kept as set even at its stock: a place
  /// built apart (the chat's frosted field among the plain ones) keeps its
  /// own only while the surface's are not set, so none picked must stay
  /// picked — or back as built with null, so a later stock still reaches
  /// a user who has it. A surface on a pipeline sets the pipeline's, for
  /// every surface using it.
  Look withEffects(Surface surface, List<Effect>? effects) {
    if (pipelineOf(surface) case final pipeline?) {
      return withPipeline(pipeline.copyWith(effects: effects ?? surface.stock));
    }
    return copyWith(
      effects: {..._effects}
        ..remove(surface)
        ..addAll({surface: ?effects}),
    );
  }

  /// The effects as kept: only the surfaces not at their stock.
  Map<String, Object> get _effectsJson => {
    for (final surface in Surface.values)
      if (_effects[surface] case final effects?)
        surface.name: [for (final e in effects) e.toJson()],
  };

  List<Object> get _pipelinesJson => [for (final p in pipelines) p.toJson()];

  Map<String, int> get _usesJson => {
    for (final surface in Surface.values)
      if (_uses[surface] case final int id) surface.name: id,
  };

  Map<String, int> get _signalsJson => {
    for (final signal in Signal.values)
      if (_signals[signal] case final int argb) signal.name: argb,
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
    if (!fillSelectedTabIcons) 'fillSelectedTabIcons': false,
    if (!showTabBarOutline) 'showTabBarOutline': false,
    if (_effectsJson case final effects when effects.isNotEmpty)
      'effects': effects,
    if (_colours.isNotEmpty) 'colours': _sortedColours,
    if (pipelines.isNotEmpty) 'pipelines': _pipelinesJson,
    if (_uses.isNotEmpty) 'uses': _usesJson,
    if (_signals.isNotEmpty) 'signals': _signalsJson,
  });

  Map<String, int> get _sortedColours => {
    for (final key in _colours.keys.toList()..sort()) key: _colours[key]!,
  };

  /// Reads what [toStorage] wrote; anything unreadable is as built. One
  /// written before the fill was an effect has it read in; one written
  /// before the like surfaces were one has them read into it ([_merge]);
  /// one with glass switches has them read as blurs ([_glassAsBlurs]).
  /// Grain, gone since 2026-12-07, is passed over.
  factory Look.fromStorage(Object? value) {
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
    final version = switch (json['v']) {
      final num v => v,
      _ => 0,
    };
    // By name until the end, as a look of before has surfaces since gone.
    final kept = json['effects'];
    final effects = <String, List<Effect>>{
      if (kept is Map)
        for (final MapEntry(:key, :value) in kept.entries)
          if (key is String && value != null) key: effectsFromJson(value),
    };
    final colours = <String, int>{
      if (json['colours'] case final Map map)
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String && value is int) key: value & 0xFFFFFFFF,
    };
    final uses = <String, int>{
      if (json['uses'] case final Map map)
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String && value is int) key: value,
    };
    // A glass's tints, as their depths, when its colour was an effect.
    final tints = <String, List<double>>{
      for (final name in _oldGlasses.keys)
        if (kept is Map && kept[name] is List)
          name: [
            for (final e in kept[name] as List)
              if (e is Map && e['kind'] == 'tint')
                switch (e['depth']) {
                  final num depth => depth.toDouble(),
                  _ => 100.0,
                },
          ],
    };
    if (version < 2) _readOld(json, effects, tints);
    if (version < 3) _tintsAsColours(tints, colours);
    if (version < 4) _merge(effects, colours, uses);
    final pipelines = <Pipeline>[
      if (json['pipelines'] case final List list)
        for (final item in list) ?Pipeline.fromJson(item),
    ];
    if (version < 5) {
      _glassAsBlurs(json['glass'], effects, colours, uses, pipelines);
    }
    if (version < 6) _foldersOfFields(effects, colours, uses);
    if (version < 7) _islandsOfFolders(effects, colours, uses);
    if (version < 8) {
      _copySurface('field', 'messageBar', effects, colours, uses);
      final fields = pipelines.where((p) => p.id == uses['field']).firstOrNull;
      if (fields != null &&
          fields.id == uses['messageBar'] &&
          fields.opacity == null) {
        // A pipeline base without an opacity used the Fields stock fill
        // of 100%. Keep it as the message bar's fallback for that theme
        // so the shared pipeline can keep each user's own opacity.
        for (final brightness in Brightness.values) {
          if (fields.baseOf(brightness) case final base?) {
            colours.putIfAbsent(
              _keyOf(Surface.messageBar, brightness),
              base.toARGB32,
            );
          }
        }
      }
      _copySurface('chatCards', 'usageLimit', effects, colours, uses);
    }
    if (version < 9) {
      _copySurface('pills', 'buttons', effects, colours, uses);
      _copySurface('chips', 'islandSelection', effects, colours, uses);
    }
    if (version < 10) {
      _copySurface('islands', 'chatIslands', effects, colours, uses);
    }
    final ids = {for (final p in pipelines) p.id};
    // When the two tab styles differ, keep the existing Islands style
    // together. A look with only a chat list style can carry it forward.
    if (version == 10 &&
        !effects.containsKey('islands') &&
        !ids.contains(uses['islands']) &&
        !Brightness.values.any(
          (b) => colours.containsKey('${b.name}.islands'),
        )) {
      uses.remove('islands');
      _copySurface('chatListIslands', 'islands', effects, colours, uses);
    }
    final look = Look(
      sourceVersion: version,
      colours: {
        for (final MapEntry(:key, :value) in colours.entries)
          if (_known.contains(key)) key: value,
      },
      cardInk: read('cardInk', d.cardInk, 0, 2.5),
      doneInk: read('doneInk', d.doneInk, 0, 4),
      cardRim: read('cardRim', d.cardRim, 0, 1.75),
      corners: read('corners', d.corners, 0, 28),
      fillSelectedTabIcons: json['fillSelectedTabIcons'] != false,
      showTabBarOutline: json['showTabBarOutline'] != false,
      pipelines: pipelines,
      uses: {
        for (final surface in Surface.withEffects)
          if (uses[surface.name] case final int id when ids.contains(id))
            surface: id,
      },
      signals: {
        if (json['signals'] case final Map map)
          for (final signal in Signal.values)
            if (map[signal.name] case final int argb) signal: argb & 0xFFFFFFFF,
      },
    );
    return look.copyWith(
      effects: {
        for (final surface in Surface.withEffects)
          surface: ?effects[surface.name],
      },
    );
  }

  static final _known = {
    for (final brightness in Brightness.values)
      for (final surface in Surface.values)
        if (surface.coloured) _keyOf(surface, brightness),
  };

  /// The glasses before the like surfaces were one, by name: the blur each
  /// was built with, the alpha its colour was laid at, and the palette's
  /// colour it was made of.
  static const _oldGlasses = {
    'head': (17.0, 0.65, 'bg'),
    'tabBar': (17.0, 0.6, 'panelHi'),
    'plus': (17.0, 0.6, 'panelHi'),
    'chatField': (12.0, 0.72, 'field'),
  };

  /// Reads the surfaces a look had before the like ones were one into
  /// those they are part of now, by name: the tab bar's — else the plus's —
  /// into the bar's; the raised grey's colour into the menus'; the chat
  /// field's effects, unless as it was built, into the fields' (its colour,
  /// a glass's, is let go: on every field it would have them all see
  /// through); and the ground's effects and pipeline, which the sheets
  /// were drawn with, into the popups', so nothing is seen to change. The
  /// popups' colour is the ground's palette colour already.
  static void _merge(
    Map<String, List<Effect>> effects,
    Map<String, int> colours,
    Map<String, int> uses,
  ) {
    void moveColours(String old, String now) {
      for (final b in Brightness.values) {
        final colour = colours.remove('${b.name}.$old');
        if (colour != null) colours.putIfAbsent('${b.name}.$now', () => colour);
      }
    }

    void moveEffects(String old, String now) {
      final list = effects.remove(old);
      if (list != null) effects.putIfAbsent(now, () => list);
    }

    void moveUses(String old, String now) {
      final id = uses.remove(old);
      if (id != null) uses.putIfAbsent(now, () => id);
    }

    if (effects['ground'] case final list?) effects['popups'] = list;
    if (uses['ground'] case final int id) uses['popups'] = id;
    // As built, the chat's field is still drawn so where it stands.
    if (listEquals(effects['chatField'], [
      Effect(EffectKind.blur, const {'radius': 12.0}),
    ])) {
      effects.remove('chatField');
    }
    for (final old in ['tabBar', 'plus']) {
      moveEffects(old, 'bar');
      moveUses(old, 'bar');
      moveColours(old, 'bar');
    }
    moveColours('raised', 'menus');
    moveEffects('chatField', 'field');
    moveUses('chatField', 'field');
    for (final b in Brightness.values) {
      colours.remove('${b.name}.chatField');
    }
  }

  /// Reads a look of before the folders' tracks were a surface of their own
  /// (v5), when they were drawn as the fields: they are given the fields'
  /// colours, effects and pipeline, so nothing is seen to change but a
  /// field's blur, which no longer reads the screen ([Surface.frosts]).
  static void _foldersOfFields(
    Map<String, List<Effect>> effects,
    Map<String, int> colours,
    Map<String, int> uses,
  ) => _copySurface('field', 'folders', effects, colours, uses);

  static void _copySurface(
    String from,
    String to,
    Map<String, List<Effect>> effects,
    Map<String, int> colours,
    Map<String, int> uses,
  ) {
    if (effects[from] case final list?) {
      effects.putIfAbsent(to, () => list);
    }
    if (uses[from] case final int id) uses.putIfAbsent(to, () => id);
    for (final b in Brightness.values) {
      if (colours['${b.name}.$from'] case final int colour) {
        colours.putIfAbsent('${b.name}.$to', () => colour);
      }
    }
  }

  /// Reads a look of before the folders' tracks were named the islands
  /// (v6): what was set on `folders` is the islands'.
  static void _islandsOfFolders(
    Map<String, List<Effect>> effects,
    Map<String, int> colours,
    Map<String, int> uses,
  ) {
    if (effects.remove('folders') case final list?) effects['islands'] = list;
    if (uses.remove('folders') case final id?) uses['islands'] = id;
    for (final b in Brightness.values) {
      if (colours.remove('${b.name}.folders') case final colour?) {
        colours['${b.name}.islands'] = colour;
      }
    }
  }

  /// Reads a look of before a glass was one with a blur (v4) so each
  /// surface is drawn as it was: a glass where it was one — its switch,
  /// else as built — and not where it was not, its own run and its
  /// pipeline's alike. A run that does not say so already is made to: a
  /// glass's gains a blur of nothing, which reads what is under and draws
  /// it as it is, as a glass without a blur did; a solid one's loses its
  /// blurs, which over its own fill drew next to nothing. A pipeline
  /// shared by glasses and solid surfaces is split in two, as is one whose
  /// opacity, laid by glasses alone then, would reach a solid surface. A
  /// switch set to what the surface is built as is kept as effects set,
  /// so a place built the other way (the chat's frosted field) follows it
  /// as it did; and where the switch had a colour drawn at another alpha
  /// than as built, unset, it is set at that alpha.
  static void _glassAsBlurs(
    Object? json,
    Map<String, List<Effect>> effects,
    Map<String, int> colours,
    Map<String, int> uses,
    List<Pipeline> pipelines,
  ) {
    final glass = json is Map ? json : const {};
    // Unswitched, the fields drew each run — their own or a pipeline's —
    // as the chat's field was built, a glass where it blurs, and over a
    // field's whole colour a glass draws as the solid ones did: each is
    // left as it is.
    bool? glassOf(Surface surface) => switch (glass[surface.name]) {
      final bool g => g,
      _ when surface == Surface.field => null,
      _ => surface.blurred,
    };
    // A solid surface's blur drew next to nothing over its own fill, but
    // its brightness did: kept in its place as a luminosity.
    List<Effect> unblurred(List<Effect> run) => [
      for (final e in run)
        if (e.kind == EffectKind.blur && e.number('brightness') != 1)
          Effect(EffectKind.luminosity, {'multiplier': e.number('brightness')})
        else if (!EffectComposition.glassy([e]))
          e,
    ];
    List<Effect> made(List<Effect> run, bool? g) =>
        switch ((g, EffectComposition.glassy(run))) {
          (true, false) => [
            Effect(EffectKind.blur, const {'radius': 0.0}),
            ...run,
          ],
          (false, true) => unblurred(run),
          _ => run,
        };
    Pipeline madeOf(Pipeline p, bool g) => p.copyWith(
      effects: made(p.effects, g),
      // A solid surface was filled at its own alpha, not the pipeline's.
      opacity: g ? null : () => null,
    );
    // The way [surface] drew [run]: as switched or built, else by the run.
    bool wayOf(Surface surface, List<Effect> run) =>
        glassOf(surface) ?? EffectComposition.glassy(run);

    for (final surface in Surface.withEffects) {
      final g = glassOf(surface);
      final set = g != null && glass[surface.name] is bool;
      final run = effects[surface.name];
      if (run != null) {
        effects[surface.name] = made(run, g);
      } else if (set) {
        effects[surface.name] = [
          if (g) Effect(EffectKind.blur, const {'radius': Surface.blur}),
        ];
      }
      if (!set || !surface.coloured) continue;
      // Laid at the alpha the other way is, or — on the field, whose
      // chat field was built a glass — whole, as the solid ones are.
      final double alpha;
      if (g != surface.blurred) {
        alpha = g ? 0.6 : 1;
      } else if (surface == Surface.field) {
        alpha = surface.fill;
      } else {
        continue;
      }
      for (final (brightness, p) in [
        (Brightness.dark, AppPalette.dark),
        (Brightness.light, AppPalette.light),
      ]) {
        final colour =
            surface.fixed ?? Tweaks.stockOf(p, surface.palette ?? 'panel');
        colours.putIfAbsent(
          _keyOf(surface, brightness),
          () => colour.withValues(alpha: alpha).toARGB32(),
        );
      }
    }

    // Each pipeline made to draw each of its surfaces as it was: in place
    // where they were all one way, else a second for those the other way.
    for (final pipeline in [...pipelines]) {
      final users = {
        for (final surface in Surface.withEffects)
          if (uses[surface.name] == pipeline.id)
            surface: wayOf(surface, pipeline.effects),
      };
      final ways = {...users.values};
      if (ways.isEmpty) continue;
      if (ways.length == 1) {
        final at = pipelines.indexOf(pipeline);
        pipelines[at] = madeOf(pipeline, ways.single);
        continue;
      }
      // The way it already draws keeps it; where neither does, the first.
      final changed = [
        for (final g in ways)
          if (madeOf(pipeline, g) != pipeline) g,
      ];
      for (final g in changed) {
        final other = madeOf(pipeline, g);
        if (changed.length == ways.length && g == changed.first) {
          pipelines[pipelines.indexOf(pipeline)] = other;
          continue;
        }
        final id =
            pipelines.fold(0, (most, p) => p.id > most ? p.id : most) + 1;
        pipelines.add(
          other.copyAs(
            id: id,
            name: '${pipeline.name} (${g ? 'glass' : 'solid'})',
          ),
        );
        for (final MapEntry(key: surface, value: way) in users.entries) {
          if (way == g) uses[surface.name] = id;
        }
      }
    }
  }

  /// Reads a glass's tints, when its colour was an effect laid at a depth,
  /// into its colour: as built (one tint, at 100%) none is set; else the
  /// colour as built at the alpha the tints came to, for either theme.
  static void _tintsAsColours(
    Map<String, List<double>> tints,
    Map<String, int> colours,
  ) {
    for (final MapEntry(key: name, value: (_, fill, palette))
        in _oldGlasses.entries) {
      final depths = tints[name];
      // Never written: the glass was at its stock, tint and all.
      if (depths == null || listEquals(depths, const [100.0])) continue;
      final alpha =
          1 -
          depths.fold(
            1.0,
            (clear, d) => clear * (1 - (fill * d / 100).clamp(0, 1)),
          );
      for (final (brightness, p) in [
        (Brightness.dark, AppPalette.dark),
        (Brightness.light, AppPalette.light),
      ]) {
        colours.putIfAbsent(
          '${brightness.name}.$name',
          () => Tweaks.stockOf(
            p,
            palette,
          ).withValues(alpha: alpha.toDouble()).toARGB32(),
        );
      }
    }
  }

  /// Reads the sliders a look had before they were effects into [effects]
  /// and [tints]: one blur for every glass (before each had its own run)
  /// and the fill laid over the glass. Its grains are passed over.
  static void _readOld(
    Map<String, Object?> json,
    Map<String, List<Effect>> effects,
    Map<String, List<double>> tints,
  ) {
    final fill = switch (json['glassFill']) {
      final num n => n.toDouble().clamp(0, 1.5),
      _ => 1.0,
    };
    final blur = json['blur'];
    for (final MapEntry(key: name, value: (built, _, _))
        in _oldGlasses.entries) {
      final run =
          effects[name] ??
          [
            if (blur is! num)
              Effect(EffectKind.blur, {'radius': built})
            else if (blur > 0)
              Effect(EffectKind.blur, {'radius': blur.toDouble() * built / 17}),
          ];
      // As built, it is not set.
      if (effects.containsKey(name) ||
          !listEquals(run, [
            Effect(EffectKind.blur, {'radius': built}),
          ])) {
        effects[name] = run;
      }
      tints[name] = [...?tints[name], if (fill > 0) fill * 100];
    }
  }

  Look copyWith({
    Map<Surface, List<Effect>>? effects,
    Map<String, int>? colours,
    double? cardInk,
    double? doneInk,
    double? cardRim,
    double? corners,
    bool? fillSelectedTabIcons,
    bool? showTabBarOutline,
    List<Pipeline>? pipelines,
    Map<Surface, int>? uses,
    Map<Signal, int>? signals,
  }) => Look(
    sourceVersion: sourceVersion,
    effects: effects ?? _effects,
    colours: colours ?? _colours,
    cardInk: cardInk ?? this.cardInk,
    doneInk: doneInk ?? this.doneInk,
    cardRim: cardRim ?? this.cardRim,
    corners: corners ?? this.corners,
    fillSelectedTabIcons: fillSelectedTabIcons ?? this.fillSelectedTabIcons,
    showTabBarOutline: showTabBarOutline ?? this.showTabBarOutline,
    pipelines: pipelines ?? this.pipelines,
    uses: uses ?? _uses,
    signals: signals ?? _signals,
  );

  @override
  bool operator ==(Object other) =>
      other is Look &&
      jsonEncode(other._effectsJson) == jsonEncode(_effectsJson) &&
      mapEquals(other._colours, _colours) &&
      mapEquals(other._fields, _fields) &&
      other.fillSelectedTabIcons == fillSelectedTabIcons &&
      other.showTabBarOutline == showTabBarOutline &&
      listEquals(other.pipelines, pipelines) &&
      mapEquals(other._uses, _uses) &&
      mapEquals(other._signals, _signals);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(_fields.values),
    fillSelectedTabIcons,
    showTabBarOutline,
    jsonEncode(_effectsJson),
    jsonEncode(_sortedColours),
    jsonEncode(_pipelinesJson),
    jsonEncode(_usesJson),
    jsonEncode(_signalsJson),
  );
}
