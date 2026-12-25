import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'effect_pixels.dart';
import 'effect_settings.dart';

/// Orders and combines effects without loading shaders or allocating layers.
abstract final class EffectComposition {
  /// Whether [effects] need to know where they are drawn.
  static bool placed(List<Effect> effects) =>
      effects.any((e) => e.kind == EffectKind.refraction && hasShaderWork(e));

  /// A shader with no contribution costs no backdrop copy.
  static bool hasShaderWork(Effect effect) => switch (effect.kind) {
    EffectKind.noise => effect.number('noise') > 0,
    EffectKind.image =>
      effect.number('mix') > 0 && effect.number('opacity') > 0,
    EffectKind.refraction =>
      effect.number('strength') > 0 ||
          effect.number('zoom') != 1 ||
          effect.number('glare') > 0 ||
          effect.number('glow') > 0 ||
          effect.number('border') > 0 ||
          effect.number('shadow') > 0 ||
          effect.number('tint') > 0,
    _ => effect.kind.shader != null,
  };

  /// Whether [effects] make a glass: a blur, or the liquid glass, which
  /// has one of its own, reads what is under it — over a surface's own
  /// fill either would draw nothing. Asked 2026-12-07 in place of a switch.
  static bool glassy(List<Effect> effects) => effects.any(
    (e) => e.kind == EffectKind.blur || e.kind == EffectKind.refraction,
  );

  static bool liquidGlass(List<Effect> effects) =>
      effects.any((e) => e.kind == EffectKind.refraction);

  /// Whether [effects] are a plain blur and nothing else, as built: the
  /// head then fades it out in bands.
  static bool plainBlur(List<Effect> effects) =>
      effects.length == 1 &&
      effects.single.kind == EffectKind.blur &&
      effects.single.number('brightness') == 1;

  /// The strongest blur in [effects], or 0.
  static double mostBlur(List<Effect> effects) => effects.fold(
    0.0,
    (most, e) =>
        e.kind == EffectKind.blur ? math.max(most, e.number('radius')) : most,
  );

  /// [effects] with each colour just before a blur that can as well come
  /// after it ([_passesBlur]) put after it, for the same picture at less
  /// cost: before, the colour is laid over every pixel the blur reads, at
  /// the screen's own size, in each of the head's bands; after, over the
  /// blur's small copy of what it covers.
  static List<Effect> blurFirst(List<Effect> effects) {
    if (!effects.any(_passesBlur)) return effects;
    final ordered = <Effect>[];
    final waiting = <Effect>[];
    for (final effect in effects) {
      if (_passesBlur(effect)) {
        waiting.add(effect);
        continue;
      }
      // A blur that dims or brightens does so after it, which a colour
      // laid over does not pass.
      if (effect.kind == EffectKind.blur && effect.number('brightness') == 1) {
        ordered
          ..add(effect)
          ..addAll(waiting);
      } else {
        ordered
          ..addAll(waiting)
          ..add(effect);
      }
      waiting.clear();
    }
    return ordered..addAll(waiting);
  }

  /// Whether [effect] makes the same of a blur of what is under as a blur
  /// makes of it: a colour laid over in a blend that is a sum of each
  /// pixel's own, never past black or white — the same weighted sum the
  /// blur takes, taken before or after. What is under a glass is the
  /// screen, whole. The rest of the blends bend at a pixel's own
  /// brightness, and plus lighter and darker clip there.
  static bool _passesBlur(Effect effect) =>
      effect.kind == EffectKind.color &&
      const {
        'normal',
        'multiply',
        'screen',
        'hardLight',
        'exclusion',
      }.contains(blendModes[effect['blend'] as int]);

  /// Whether [effects] over a fill are drawn from a tile (`paintSolid`):
  /// all but a picture, laid out by the surface's size, and the liquid
  /// glass, which reads where it is.
  static bool tiled(List<Effect> effects) => !effects.any(
    (e) => e.kind == EffectKind.image || e.kind == EffectKind.refraction,
  );

  /// [effects] as the renderer draws them over a fill, pixel by pixel: a blur
  /// of one colour all over is that colour.
  static List<PixelStep> pixelSteps(
    List<Effect> effects, {
    required bool noiseAvailable,
  }) => [
    for (final e in blurFirst(effects))
      ?switch (e.kind) {
        EffectKind.blur when e.number('brightness') != 1 => MatrixStep(
          brightness(e.number('brightness')),
        ),
        EffectKind.color => _colourStep(
          Color(e['colour'] as int),
          e['blend'] as int,
        ),
        EffectKind.luminosity => MatrixStep(
          luminosity(
            shift: e.number('shift'),
            multiplier: e.number('multiplier'),
            contrast: e.number('contrast'),
            centre: e.number('centre'),
            saturation: e.number('saturation'),
          ),
        ),
        // Drawn as the shader is, and only where it would be.
        EffectKind.noise when noiseAvailable && hasShaderWork(e) => NoiseStep(
          e.number('noise'),
          e.number('lightness'),
        ),
        _ => null,
      },
  ];

  /// The colour effect as the renderer draws it, pixel by pixel.
  static PixelStep _colourStep(Color colour, int blend) {
    if (blendOf(blend) case final mode?) {
      return BlendStep([
        colour.r,
        colour.g,
        colour.b,
        colour.a,
      ], PixelBlend.values.byName(mode.name));
    }
    return MatrixStep(plusDarker(colour));
  }

  /// How strong [noise] is drawn over a glass's [colour] when folded into
  /// it in the renderer: (1 − a) / a of its own. Null where the colour can't
  /// carry it, or it is not noise that draws anything.
  static double? foldedStrength(Effect noise, Color colour) {
    if (noise.kind != EffectKind.noise || !hasShaderWork(noise)) return null;
    final alpha = colour.a;
    if (alpha <= 0) return null;
    final strength = noise.number('noise') * (1 - alpha) / alpha;
    final lightness = noise.number('lightness');
    // How far the noise moves a pixel each way, as the shader has it: its
    // own, and folded.
    final down = -(lightness - 2).clamp(-1.0, 0.0) * 0.2;
    final up = lightness.clamp(0.0, 1.0) * 0.2;
    final darkest = -down * strength, lightest = up * strength;
    // The tile is as the copy was but where either would be taken past
    // black or white. The copy stops short at what is under: over black
    // its darkening shows not at all, where the tile's still shows, by
    // (1 − a) of the noise's own. The tile stops short at its colour, by
    // what it is taken past, at a. The two add up at worst, each way.
    // Three steps of the screen's are let pass.
    const steps = 3 / 255;
    final under = (1 - alpha) * noise.number('noise');
    for (final c in [colour.r, colour.g, colour.b]) {
      final darker = under * down + math.max(0, -(c + darkest)) * alpha;
      final lighter = under * up + math.max(0, c + lightest - 1) * alpha;
      if (math.max(darker, lighter) > steps) return null;
    }
    return strength;
  }

  /// Whether [effect] is a colour laid over in the normal blend: over what
  /// is under a glass, which is whole, the same as painting it over.
  static bool _laidOver(Effect effect) =>
      effect.kind == EffectKind.color && effect['blend'] == 0;

  /// [effects], of a glass whose blur is graded — the head's — as its one
  /// blur and what comes after it ([after]), which is the same however much
  /// it is blurred: drawn once over the bands, not again in each. Null
  /// where it has more blurs than one, or anything that must come before.
  static ({Effect blur, List<Effect> after})? gradedBlur(List<Effect> effects) {
    final run = blurFirst(effects);
    if (run.isEmpty || run.first.kind != EffectKind.blur) return null;
    final after = run.sublist(1);
    if (after.any((e) => e.kind == EffectKind.blur)) return null;
    return (blur: run.first, after: after);
  }

  /// The colours at the end of [effects] laid over in the normal blend,
  /// which are painted over rather than run by the renderer, and the rest.
  static ({List<Effect> run, List<Color> over}) laidOver(List<Effect> effects) {
    var run = effects;
    final over = <Color>[];
    while (run.isNotEmpty && _laidOver(run.last)) {
      over.insert(0, Color(run.last['colour'] as int));
      run = run.sublist(0, run.length - 1);
    }
    return (run: run, over: over);
  }

  /// The renderer's blend for Blur my Shell's [blend]; null for "plus
  /// darker", which it has none of.
  static BlendMode? blendOf(int blend) => switch (blendModes[blend]) {
    'normal' => BlendMode.srcOver,
    'multiply' => BlendMode.multiply,
    'screen' => BlendMode.screen,
    'overlay' => BlendMode.overlay,
    'darken' => BlendMode.darken,
    'lighten' => BlendMode.lighten,
    'plusLighter' => BlendMode.plus,
    'colorDodge' => BlendMode.colorDodge,
    'colorBurn' => BlendMode.colorBurn,
    'hardLight' => BlendMode.hardLight,
    'softLight' => BlendMode.softLight,
    'difference' => BlendMode.difference,
    'exclusion' => BlendMode.exclusion,
    'hue' => BlendMode.hue,
    'saturation' => BlendMode.saturation,
    'color' => BlendMode.color,
    'luminosity' => BlendMode.luminosity,
    _ => null,
  };

  /// "Plus darker": [colour] less one added on.
  static List<double> plusDarker(Color colour) {
    final a = colour.a;
    double less(double c) => (c - 1) * a * 255;
    return [
      1, 0, 0, 0, less(colour.r), //
      0, 1, 0, 0, less(colour.g),
      0, 0, 1, 0, less(colour.b),
      0, 0, 0, 1, 0,
    ];
  }

  static List<double> brightness(double gain) => [
    gain, 0, 0, 0, 0, //
    0, gain, 0, 0, 0,
    0, 0, gain, 0, 0,
    0, 0, 0, 1, 0,
  ];

  /// Blur my Shell's luminosity as one colour matrix: the brightness
  /// multiplied and shifted, the contrast spread about [centre], then the
  /// saturation. Offsets are on 0–255, as the renderer takes them.
  static List<double> luminosity({
    double shift = 0,
    double multiplier = 1,
    double contrast = 1,
    double centre = 0.5,
    double saturation = 1,
  }) {
    // c' = (c·m + shift − centre)·k + centre
    final gain = multiplier * contrast;
    final offset = ((shift - centre) * contrast + centre) * 255;
    // Rec. 709 weights, as a luminance.
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final s = saturation, t = 1 - saturation;
    final rows = [
      [t * lr + s, t * lg, t * lb],
      [t * lr, t * lg + s, t * lb],
      [t * lr, t * lg, t * lb + s],
    ];
    return [
      for (final row in rows) ...[
        for (final w in row) w * gain,
        0,
        // The saturation's rows each sum to one, so the offset passes
        // through as it is.
        offset,
      ],
      0,
      0,
      0,
      1,
      0,
    ];
  }

  /// Effects left as filters and flat tints to paint over their result.
  static ({List<Effect> run, List<Color> over}) glassLayers(
    List<Effect> effects,
    Color own, {
    required bool opaqueBackdrop,
    bool lensReady = false,
  }) {
    final (:run, :over) = laidOver(effects);
    if (opaqueBackdrop &&
        lensReady &&
        run.length == 2 &&
        _laidOver(run.first) &&
        run.last.kind == EffectKind.refraction &&
        run.last.number('blurRadius') > 0 &&
        run.last.number('tint') == 0 &&
        hasShaderWork(run.last)) {
      // A constant tint commutes with the Gaussian and lens sampling.
      // Let the lens apply it before lighting, saving a full-size colour
      // filter ahead of each chat island's blur.
      final lens = run.last
          .withValue('tint', 1.0)
          .withValue('tintColour', run.first['colour']);
      return (run: [lens], over: [...over, if (own.a > 0) own]);
    }
    if (opaqueBackdrop && run.isNotEmpty && run.last.kind == EffectKind.blur) {
      final blur = run.last;
      final brightness = blur.number('brightness');
      final before = run.take(run.length - 1);
      if (brightness < 1 && before.every(_laidOver)) {
        // A Gaussian of an opaque backdrop commutes with a flat tint.
        // Dimming is then a black coat, so Impeller only filters the blur.
        var tint = const Color(0x00000000);
        for (final effect in before) {
          tint = Color.alphaBlend(Color(effect['colour'] as int), tint);
        }
        tint = Color.alphaBlend(
          Color.from(alpha: 1 - brightness, red: 0, green: 0, blue: 0),
          tint,
        );
        for (final colour in over) {
          tint = Color.alphaBlend(colour, tint);
        }
        tint = Color.alphaBlend(own, tint);
        return (run: [blur.withValue('brightness', 1.0)], over: [tint]);
      }
    }
    return (run: run, over: [...over, if (own.a > 0) own]);
  }
}
