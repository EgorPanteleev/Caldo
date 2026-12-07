import 'package:caldo/l10n/strings.dart';
import 'package:caldo/l10n/words_en.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/theme/pipeline.dart';
import 'package:flutter/material.dart'
    show Brightness, Color, ColorFilter, ThemeMode;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('presets keep theme, accent and look, and skip what is unreadable', () {
    final look = Look.defaults
        .withColour(Surface.panel, Brightness.light, const Color(0xFF336699))
        .copyWith(corners: 20);
    final kept = LookPreset.toStorage([
      LookPreset(
        name: 'Day',
        themeMode: ThemeMode.light,
        accent: AppAccent.byId('amber'),
        look: look,
      ),
    ]);
    final back = LookPreset.fromStorage(kept).single;
    expect(back.name, 'Day');
    expect(
      back.matches(ThemeMode.light, AppAccent.byId('amber'), look),
      isTrue,
    );
    expect(
      back.matches(ThemeMode.dark, AppAccent.byId('amber'), look),
      isFalse,
    );
    expect(
      LookPreset.fromStorage('[{"name":" "},7,{"name":"X"}]').single.look,
      Look.defaults,
    );
    expect(LookPreset.fromStorage('nonsense'), isEmpty);
    expect(LookPreset.fromStorage(null), isEmpty);
  });

  test('each surface is as built, and keeps only what differs', () {
    for (final surface in Surface.values) {
      expect(Look.defaults.effectsOf(surface), surface.stock);
    }
    expect(Look.defaults.toStorage(), '{"v":4}');
    final look = Look.defaults.withEffects(Surface.head, [
      Effect(EffectKind.luminosity),
      Effect(EffectKind.blur, {'radius': 30.0}),
    ]);
    expect(look.isDefault, isFalse);
    final back = Look.fromStorage(look.toStorage());
    expect(back, look);
    expect(back.effectsOf(Surface.head).map((e) => e.kind), [
      EffectKind.luminosity,
      EffectKind.blur,
    ]);
    expect(back.effectsOf(Surface.bar), Surface.bar.stock);
    // Put back as built, it is not kept at all.
    expect(
      look.withEffects(Surface.head, Surface.head.stock).toStorage(),
      '{"v":4}',
    );
    // A setting put back at its stock is as one never set.
    expect(
      Effect(EffectKind.luminosity, {'contrast': 1.0}),
      Effect(EffectKind.luminosity),
    );
  });

  test('each surface has a colour for each theme, kept apart', () {
    const red = Color(0xFFCC2222);
    final look = Look.defaults.withColour(Surface.panel, Brightness.dark, red);
    expect(look.colourOf(Surface.panel, Brightness.dark), red);
    expect(look.colourOf(Surface.panel, Brightness.light), isNull);
    expect(look.applyTo(AppPalette.dark, Brightness.dark).panel, red);
    expect(
      look.applyTo(AppPalette.light, Brightness.light).panel,
      AppPalette.light.panel,
    );
    expect(Look.fromStorage(look.toStorage()), look);
    // A glass's colour is its own, laid over its effects, and as built
    // follows the colour it is made of.
    expect(
      Look.defaults.colourIn(Surface.head, AppPalette.dark, Brightness.dark),
      AppPalette.dark.bg.withValues(alpha: 0.65),
    );
    final glass = Look.defaults.withColour(
      Surface.head,
      Brightness.dark,
      const Color(0x33FFFFFF),
    );
    expect(
      glass.colourIn(Surface.head, AppPalette.dark, Brightness.dark),
      const Color(0x33FFFFFF),
    );
    // Back to its stock, nothing is kept.
    expect(
      look.withColour(Surface.panel, Brightness.dark, null).toStorage(),
      '{"v":4}',
    );
    // Only those that are coloured are read.
    expect(
      Look.fromStorage('{"v":3,"colours":{"dark.cards":1,"dark.nope":1}}'),
      Look.defaults,
    );
  });

  test('a pipeline is shared by the surfaces using it, and kept', () {
    const blue = Color(0x8C2244AA);
    final run = [
      Effect(EffectKind.color),
      Effect(EffectKind.blur, {'radius': 24.0}),
      Effect(EffectKind.noise),
    ];
    final own = Look.defaults
        .withEffects(Surface.head, run)
        .withColour(Surface.head, Brightness.dark, blue);
    // Saved from the head, the head is on it and looks as it did.
    var look = own.savePipeline(
      'Frost',
      surface: Surface.head,
      brightness: Brightness.dark,
      colour: blue,
    );
    final frost = look.pipelines.single;
    expect(frost.name, 'Frost');
    expect(look.pipelineOf(Surface.head), frost);
    expect(look.effectsOf(Surface.head), run);
    expect(look.colourOf(Surface.head, Brightness.dark), blue);
    expect(look.colourOf(Surface.head, Brightness.light), isNull);

    // The tab bar on it is drawn alike; the panel, opaque, takes its
    // colour whole.
    look = look.using(Surface.bar, frost).using(Surface.panel, frost);
    expect(look.usersOf(frost), [Surface.head, Surface.bar, Surface.panel]);
    expect(look.effectsOf(Surface.bar), run);
    expect(look.colourOf(Surface.bar, Brightness.dark), blue);
    expect(
      look.applyTo(AppPalette.dark, Brightness.dark).panel,
      blue.withValues(alpha: 1),
    );

    // A change from any of them is the pipeline's, for all.
    look = look.withEffects(Surface.bar, [Effect(EffectKind.grain)]);
    expect(look.effectsOf(Surface.head), [Effect(EffectKind.grain)]);
    look = look.withColour(
      Surface.panel,
      Brightness.light,
      const Color(0xFFEEDDCC),
    );
    expect(
      look.colourOf(Surface.head, Brightness.light),
      const Color(0xFFEEDDCC).withValues(alpha: blue.a),
    );

    // Kept and read back whole.
    expect(Look.fromStorage(look.toStorage()), look);

    // Off it, a surface is its own again, as it was under it.
    expect(
      look.using(Surface.bar, null).effectsOf(Surface.bar),
      Surface.bar.stock,
    );
    final gone = look.withoutPipeline(look.pipelines.single);
    expect(gone.pipelines, isEmpty);
    expect(gone.effectsOf(Surface.head), run);
    expect(gone.colourOf(Surface.head, Brightness.dark), blue);
    expect(gone.colourOf(Surface.panel, Brightness.dark), isNull);

    // Reset puts every surface back but keeps the pipelines made.
    expect(look.reset.pipelines, look.pipelines);
    expect(look.reset.pipelineOf(Surface.head), isNull);
    expect(look.reset.effectsOf(Surface.head), Surface.head.stock);

    // A use of one not kept, or by a surface without effects, is dropped;
    // so is a pipeline past reading.
    expect(
      Look.fromStorage(
        '{"v":3,"pipelines":[{"id":1,"name":"A","effects":[]},{"id":"x"}],'
        '"uses":{"head":1,"tabBar":2,"text":1}}',
      ),
      Look(
        pipelines: [Pipeline(id: 1, name: 'A')],
        uses: const {Surface.head: 1},
      ),
    );
    expect(look.nextPipelineId, 2);
  });

  test('a look of before the like surfaces were one is read into them', () {
    const blue = 0xFF223344;
    final old = Look.fromStorage(
      '{"v":3,'
      '"effects":{"plus":[{"kind":"noise"}],"chatField":[{"kind":"grain"}],'
      '"ground":[{"kind":"noise"}]},'
      '"colours":{"dark.raised":$blue,"light.tabBar":2164260863,'
      '"dark.chatField":$blue},'
      '"pipelines":[{"id":1,"name":"A","effects":[]}],"uses":{"tabBar":1}}',
    );
    // The plus's run is the bar's, the tab bar's pipeline too.
    expect(old.effectsOf(Surface.bar), Pipeline(id: 1, name: 'A').effects);
    expect(old.using(Surface.bar, null).effectsOf(Surface.bar), [
      Effect(EffectKind.noise),
    ]);
    expect(
      old.colourOf(Surface.bar, Brightness.light),
      const Color(0x80FFFFFF),
    );
    // The raised grey is the menus'; the chat field's colour is let go,
    // its effects are the fields'.
    expect(old.colourOf(Surface.menus, Brightness.dark), const Color(blue));
    expect(old.colourOf(Surface.field, Brightness.dark), isNull);
    expect(old.effectsOf(Surface.field), [Effect(EffectKind.grain)]);
    // The sheets were drawn with the ground's effects, and still are.
    expect(old.effectsOf(Surface.popups), [Effect(EffectKind.noise)]);
    // The chat field as built leaves the fields as built.
    expect(
      Look.fromStorage(
        '{"v":3,"effects":{"chatField":[{"kind":"blur","radius":12}]}}',
      ),
      Look.defaults,
    );
    // Kept, it is read back as it is.
    expect(Look.fromStorage(old.toStorage()), old);
  });

  test('a surface is made a glass or solid, its stock following', () {
    expect(Surface.head.stockGlass, isTrue);
    expect(Surface.panel.stockGlass, isFalse);
    // Made a glass, the panel's stock gains the blur and keeps nothing it
    // had not; its colour is laid at the glass's alpha.
    final glass = Look.defaults.withGlass(Surface.panel, true);
    expect(glass.glassOf(Surface.panel), isTrue);
    expect(glass.effectsOf(Surface.panel).single.kind, EffectKind.blur);
    expect(
      glass.stockIn(Surface.panel, AppPalette.dark, Brightness.dark).a,
      closeTo(Surface.glassFill, 0.01),
    );
    // A sheet made a glass keeps its grain under the blur.
    expect(
      Look.defaults
          .withGlass(Surface.popups, true)
          .effectsOf(Surface.popups)
          .map((e) => e.kind),
      [EffectKind.blur, EffectKind.grain],
    );
    // The head made solid loses its blur, and is whole.
    final solid = Look.defaults.withGlass(Surface.head, false);
    expect(solid.effectsOf(Surface.head), isEmpty);
    expect(solid.stockIn(Surface.head, AppPalette.dark, Brightness.dark).a, 1);
    // Picked back to its stock, it stays picked — a place built the other
    // way must follow it — and is drawn as built.
    final back = glass.withGlass(Surface.panel, false);
    expect(back, isNot(Look.defaults));
    expect(back.glassSet(Surface.panel), isTrue);
    expect(back.glassOf(Surface.panel), isFalse);
    expect(back.effectsOf(Surface.panel), Surface.panel.stock);
    expect(Look.fromStorage(back.toStorage()), back);
    expect(Look.fromStorage(back.toStorage()).glassSet(Surface.panel), isTrue);
    // Kept and read back.
    expect(Look.fromStorage(glass.toStorage()), glass);
    expect(Look.fromStorage(solid.toStorage()), solid);
  });

  test('the signals are set for both themes and read by AppColors', () {
    addTearDown(() => Look.current = Look.defaults);
    expect(AppColors.overdue, Signal.overdue.stock);
    const teal = Color(0xFF119988);
    final look = Look.defaults.withSignal(Signal.overdue, teal);
    Look.current = look;
    expect(AppColors.overdue, teal);
    expect(AppColors.danger, Signal.danger.stock);
    expect(Look.fromStorage(look.toStorage()), look);
    // Set to its stock, it is as built.
    expect(
      look.withSignal(Signal.overdue, Signal.overdue.stock),
      Look.defaults,
    );
  });

  test('a glass tinted by an effect has the tint read as its colour', () {
    // As built, the one tint at its full depth: nothing set.
    final stock = Look.fromStorage(
      '{"v":2,"effects":{"head":[{"kind":"noise"},{"kind":"tint"}]}}',
    );
    expect(stock.effectsOf(Surface.head), [Effect(EffectKind.noise)]);
    expect(stock.colourOf(Surface.head, Brightness.dark), isNull);
    // At half its depth, the colour at half its alpha, for either theme.
    final half = Look.fromStorage(
      '{"v":2,"effects":{"plus":[{"kind":"blur"},{"kind":"tint","depth":50}]}}',
    );
    expect(half.effectsOf(Surface.bar), Surface.bar.stock);
    expect(half.colourOf(Surface.bar, Brightness.dark)!.a, closeTo(0.3, 0.01));
    expect(
      half.colourOf(Surface.bar, Brightness.light)!.toARGB32() & 0xFFFFFF,
      AppPalette.light.panelHi.toARGB32() & 0xFFFFFF,
    );
    // Taken out, none.
    final none = Look.fromStorage(
      '{"v":2,"effects":{"tabBar":[{"kind":"blur"}]}}',
    );
    expect(none.colourOf(Surface.bar, Brightness.dark)!.a, 0);
  });

  test('the old sliders are read into effects', () {
    // As built, before they were effects: nothing differs.
    expect(Look.fromStorage('{}'), Look.defaults);
    expect(Look.fromStorage(null, groundGrain: 30), Look.defaults);
    final old = Look.fromStorage(
      '{"blur":34,"glassFill":0.5,"glassGrain":2,"cardGrain":0,'
      '"grainSize":3,"corners":6,'
      '"effects":{"tabBar":[{"kind":"noise"}]}}',
      groundGrain: 50,
    );
    expect(old.corners, 6);
    expect(old.effectsOf(Surface.head), [
      Effect(EffectKind.blur, {'radius': 34.0}),
      Effect(EffectKind.grain, {'depth': Surface.cardFrost * 2, 'size': 3}),
    ]);
    // The fill at half is the head's colour at half its alpha.
    expect(
      old.colourOf(Surface.head, Brightness.dark)!.a,
      closeTo(0.65 / 2, 0.01),
    );
    expect(old.effectsOf(Surface.field).first.number('radius'), 24);
    expect(old.effectsOf(Surface.bar).map((e) => e.kind), [
      EffectKind.noise,
      EffectKind.grain,
    ]);
    expect(old.effectsOf(Surface.cards), isEmpty);
    expect(old.effectsOf(Surface.ground), [
      Effect(EffectKind.grain, {'depth': 11.0, 'size': 3}),
    ]);
    // Kept, it is read back as it is.
    expect(Look.fromStorage(old.toStorage(), groundGrain: 0), old);
  });

  test('a noise kept with its old amount keeps its strength', () {
    expect(
      effectsFromJson([
        {'kind': 'noise', 'amount': 0.7, 'lightness': 0.3, 'size': 4},
      ]),
      [
        Effect(EffectKind.noise, {'noise': 0.7}),
      ],
    );
    expect(Effect(EffectKind.noise).toJson(), {'kind': 'noise'});
    expect(EffectKind.noise.params.map((p) => p.key), ['noise', 'lightness']);
  });

  test('settings are held within what each takes', () {
    final e = Effect(EffectKind.image, {'mix': 9, 'blend': 70, 'nonsense': 1});
    expect(e['mix'], 1);
    expect(e['blend'], blendModes.length - 1);
    expect(e.toJson().containsKey('nonsense'), isFalse);
    // Unset, a setting reads its stock.
    expect(Effect(EffectKind.luminosity).number('contrast'), 1);
    // Unknown effects are passed over, the rest read.
    expect(
      effectsFromJson([
        {'kind': 'sparkles'},
        {'kind': 'luminosity', 'contrast': 1.5},
      ]),
      [
        Effect(EffectKind.luminosity, {'contrast': 1.5}),
      ],
    );
  });

  test('effects that draw nothing read no copy of the screen', () {
    expect(Effects.stages(const [], ratio: 2), isEmpty);
    expect(
      Effects.stages([
        Effect(EffectKind.blur, {'radius': 0.0}),
      ], ratio: 2),
      isEmpty,
    );
    expect(
      Effects.stages([
        Effect(EffectKind.blur),
        Effect(EffectKind.color),
      ], ratio: 2),
      hasLength(1),
    );
    // The liquid glass draws nothing until it knows where it is, and a
    // clear colour nothing at all.
    expect(Effects.stages([Effect(EffectKind.refraction)], ratio: 2), isEmpty);
    expect(
      Effects.stages(const [], ratio: 2, colour: const Color(0x00000000)),
      isEmpty,
    );
  });

  test('a grain is painted between the filters it stands between', () {
    final stages = Effects.stages(
      [
        Effect(EffectKind.blur),
        Effect(EffectKind.grain, {'depth': 10.0, 'size': 2}),
      ],
      ratio: 2,
      colour: const Color(0x99000000),
      grainShare: 0.5,
    );
    expect(stages, [isA<FilterStage>(), isA<GrainStage>(), isA<FilterStage>()]);
    final grain = stages[1] as GrainStage;
    expect(grain.alpha, closeTo(0.05, 1e-9));
    expect(grain.size, 2);
    // A done card's frost is none: its grain is passed over.
    expect(
      Effects.stages(Surface.cards.stock, ratio: 2, grainShare: 0),
      isEmpty,
    );
    expect(Effects.grainOf(Surface.head.stock), 0);
  });

  test('a shader after a blur starts a stage of its own', () {
    expect(
      Effects.stages(
        Surface.head.stock,
        ratio: 2,
        colour: const Color(0xA6111112),
      ),
      hasLength(1),
    );
    // Without the shaders (tests, the desktop) they draw nothing, so only
    // the blurs and colour filters stay, in one stage.
    expect(
      Effects.stages([
        Effect(EffectKind.blur),
        Effect(EffectKind.image, {'path': '/none.png'}),
        Effect(EffectKind.color),
      ], ratio: 2),
      hasLength(1),
    );
  });

  test('the head fades a plain blur, and grades the rest', () {
    expect(
      Effects.plainBlur([
        for (final e in Surface.head.stock)
          if (!Effects.laid(e.kind)) e,
      ]),
      isTrue,
    );
    expect(
      Effects.plainBlur([
        Effect(EffectKind.blur, {'brightness': 0.5}),
      ]),
      isFalse,
    );
    expect(
      Effects.mostBlur([
        Effect(EffectKind.blur, {'radius': 5.0}),
        Effect(EffectKind.luminosity),
        Effect(EffectKind.blur, {'radius': 9.0}),
      ]),
      9,
    );
    expect(Effects.placed([Effect(EffectKind.refraction)]), isTrue);
  });

  test('luminosity at its stock changes nothing', () {
    final m = Effects.luminosity();
    const identity = [
      1, 0, 0, 0, 0, //
      0, 1, 0, 0, 0,
      0, 0, 1, 0, 0,
      0, 0, 0, 1, 0,
    ];
    for (var i = 0; i < 20; i++) {
      expect(m[i], closeTo(identity[i].toDouble(), 1e-9), reason: 'at $i');
    }
    // Brightness shifted by a half is half of 255 on every colour.
    final up = Effects.luminosity(shift: 0.5);
    expect(up[4], closeTo(127.5, 1e-9));
    expect(up[9], closeTo(127.5, 1e-9));
  });

  test('every blend mode has a filter', () {
    for (var i = 0; i < blendModes.length; i++) {
      expect(
        Effects.colourFilter(const Color(0x80FF0000), i),
        isA<ColorFilter>(),
      );
    }
  });

  test('every effect, setting and choice has its words', () {
    final keys = <String>{
      for (final surface in Surface.values) 'fx_surface_${surface.name}',
      for (final kind in EffectKind.values) ...[
        'fx_e_${kind.name}',
        'fx_h_${kind.name}',
        for (final param in kind.params) ...[
          'fx_p_${param.key}',
          for (final choice in param.choices) 'fx_c_$choice',
        ],
      ],
    };
    for (final key in keys) {
      expect(en.containsKey(key), isTrue, reason: key);
    }
    S.use('en');
    expect(EffectKind.refraction.label(S.current), 'Liquid glass');
  });
}
