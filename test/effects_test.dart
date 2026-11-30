import 'package:caldo/l10n/strings.dart';
import 'package:caldo/l10n/words_en.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:flutter/material.dart' show Brightness, Color, ColorFilter;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('each surface is as built, and keeps only what differs', () {
    for (final surface in Surface.values) {
      expect(Look.defaults.effectsOf(surface), surface.stock);
    }
    expect(Look.defaults.toStorage(), '{"v":3}');
    final look = Look.defaults.withEffects(Surface.head, [
      Effect(EffectKind.noise),
      Effect(EffectKind.blur, {'radius': 30.0}),
    ]);
    expect(look.isDefault, isFalse);
    final back = Look.fromStorage(look.toStorage());
    expect(back, look);
    expect(back.effectsOf(Surface.head).map((e) => e.kind), [
      EffectKind.noise,
      EffectKind.blur,
    ]);
    expect(back.effectsOf(Surface.tabBar), Surface.tabBar.stock);
    // Put back as built, it is not kept at all.
    expect(
      look.withEffects(Surface.head, Surface.head.stock).toStorage(),
      '{"v":3}',
    );
    // A setting put back at its stock is as one never set.
    expect(
      Effect(EffectKind.noise, {'amount': 0.15}),
      Effect(EffectKind.noise),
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
      '{"v":3}',
    );
    // Only those that are coloured are read.
    expect(
      Look.fromStorage('{"v":3,"colours":{"dark.cards":1,"dark.nope":1}}'),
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
    expect(half.effectsOf(Surface.plus), Surface.plus.stock);
    expect(half.colourOf(Surface.plus, Brightness.dark)!.a, closeTo(0.3, 0.01));
    expect(
      half.colourOf(Surface.plus, Brightness.light)!.toARGB32() & 0xFFFFFF,
      AppPalette.light.panelHi.toARGB32() & 0xFFFFFF,
    );
    // Taken out, none.
    final none = Look.fromStorage(
      '{"v":2,"effects":{"tabBar":[{"kind":"blur"}]}}',
    );
    expect(none.colourOf(Surface.tabBar, Brightness.dark)!.a, 0);
  });

  test('the old sliders are read into effects', () {
    // As built, before they were effects: nothing differs.
    expect(Look.fromStorage('{}'), Look.defaults);
    expect(Look.fromStorage(null, groundGrain: 30), Look.defaults);
    final old = Look.fromStorage(
      '{"blur":34,"glassFill":0.5,"glassGrain":2,"cardGrain":0,'
      '"grainSize":3,"corners":6,'
      '"effects":{"plus":[{"kind":"noise"}]}}',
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
    expect(old.effectsOf(Surface.chatField).first.number('radius'), 24);
    expect(old.effectsOf(Surface.plus).map((e) => e.kind), [
      EffectKind.noise,
      EffectKind.grain,
    ]);
    expect(old.effectsOf(Surface.plus).first.number('size'), 3);
    expect(old.effectsOf(Surface.cards), isEmpty);
    expect(old.effectsOf(Surface.ground), [
      Effect(EffectKind.grain, {'depth': 11.0, 'size': 3}),
    ]);
    // Kept, it is read back as it is.
    expect(Look.fromStorage(old.toStorage(), groundGrain: 0), old);
  });

  test('settings are held within what each takes', () {
    final e = Effect(EffectKind.pixelize, {
      'factor': 900,
      'sampling': 7,
      'nonsense': 1,
    });
    expect(e['factor'], 50);
    expect(e['sampling'], 2);
    expect(e.toJson().containsKey('nonsense'), isFalse);
    // Unset, a setting reads its stock.
    expect(Effect(EffectKind.noise).number('amount'), 0.15);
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
        Effect(EffectKind.noise),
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
        Effect(EffectKind.noise),
        Effect(EffectKind.blur, {'radius': 9.0}),
      ]),
      9,
    );
    expect(Effects.placed([Effect(EffectKind.refraction)]), isTrue);
    expect(Effects.flowing([Effect(EffectKind.wave)]), isFalse);
    expect(
      Effects.flowing([
        Effect(EffectKind.wave, {'flow': 1}),
      ]),
      isTrue,
    );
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
