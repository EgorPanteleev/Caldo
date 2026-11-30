import 'package:caldo/l10n/strings.dart';
import 'package:caldo/l10n/words_en.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('each glass has its blur as built, and keeps only what differs', () {
    for (final surface in Surface.values) {
      expect(Look.defaults.effectsOf(surface), surface.stock);
    }
    expect(Look.defaults.toStorage(), '{}');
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
      '{}',
    );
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
    expect(Effects.filter(const [], ratio: 2), isNull);
    expect(
      Effects.filter([
        Effect(EffectKind.blur, {'radius': 0.0}),
      ], ratio: 2),
      isNull,
    );
    expect(
      Effects.filter([
        Effect(EffectKind.blur),
        Effect(EffectKind.color),
      ], ratio: 2),
      isNotNull,
    );
    // The liquid glass draws nothing until it knows where it is.
    expect(Effects.filter([Effect(EffectKind.refraction)], ratio: 2), isNull);
  });

  test('a shader after a blur starts a stage of its own', () {
    expect(Effects.stages(Surface.head.stock, ratio: 2), hasLength(1));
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
    expect(Effects.plainBlur(Surface.head.stock), isTrue);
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
