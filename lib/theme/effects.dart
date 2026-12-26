import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'effect_composition.dart';
import 'effect_pixels.dart';
import 'effect_settings.dart';
import 'effect_tiles.dart';

export 'effect_settings.dart';
export 'effect_tiles.dart' show EffectTile, TileSlot;

/// Where a run of effects is drawn, for the liquid glass: the glass's
/// rectangle on the screen and its corners in physical pixels.
typedef Placing = ({Rect rect, double radius});

/// Building a surface's effects into the one filter the renderer runs over
/// what is under it.
abstract final class Effects {
  /// Whether this renderer can run our shaders over the screen.
  static bool get shaders => ui.ImageFilter.isShaderFilterSupported;

  static bool supports(EffectKind kind) =>
      kind.shader == null || kind == EffectKind.refraction || shaders;

  static List<PixelStep> _pixelSteps(List<Effect> effects) =>
      EffectComposition.pixelSteps(
        effects,
        noiseAvailable:
            shaders && _programs.containsKey(EffectKind.noise.shader),
      );

  static final _programs = <String, ui.FragmentProgram>{};
  static Future<void>? _loading;

  /// Ticks when a shader or a picture comes in, so the glass is drawn again
  /// with it.
  static final ready = ValueNotifier(0);

  /// Loads the shaders, once; until they are in, the effects drawn by them
  /// are passed over.
  static Future<void> load() => _loading ??= () async {
    if (!shaders) return;
    for (final kind in EffectKind.values) {
      final asset = kind.shader;
      if (asset == null || _programs.containsKey(asset)) continue;
      try {
        _programs[asset] = await ui.FragmentProgram.fromAsset(asset);
      } catch (_) {
        // One that will not build is passed over, the rest still drawn.
      }
    }
    _changed();
  }();

  /// A shader or a picture has come in: what was built without it is
  /// built again.
  static void _changed() {
    _built.clear();
    // Tiles, made or still being made, were made without it: let go of,
    // their holders built or painted again from new ones.
    EffectTiles.invalidate();
    ready.value++;
  }

  static final _pictures = <String, ui.Image?>{};

  /// The picture at [path], once it has been read; null until then, and
  /// for one that cannot be.
  static ui.Image? _picture(String path) {
    if (path.isEmpty) return null;
    if (_pictures.containsKey(path)) return _pictures[path];
    _pictures[path] = null;
    () async {
      try {
        final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
        );
        _pictures[path] = (await codec.getNextFrame()).image;
        _changed();
      } catch (_) {}
    }();
    return null;
  }

  /// Whether any of [effects] is drawn by a shader of ours. Those read a
  /// copy of the screen of their own: in a [BackdropGroup], sharing its
  /// copy, Impeller drew nothing at all for them.
  static bool shaded(List<Effect> effects) =>
      shaders && effects.any(EffectComposition.hasShaderWork);

  /// [effects] as they are drawn, first to last: filters, a new one at
  /// each shader that comes after a blur. Composed after a blur, a shader
  /// was handed the blur's own smaller copy of the screen, and drew in
  /// blocks the blur's size; run over what the blur left, it draws at the
  /// screen's own pixels. A blur alone, or a blur and the colour over it,
  /// is one stage.
  ///
  /// Each blur at [blurShare] of its own, for the head's bands. [colour]
  /// is a glass's own, laid over all of them. [ratio] is the screen's
  /// pixels to a point: the settings are in points, the shaders draw in
  /// pixels.
  ///
  /// The same run asked for again is handed the same filters: a surface is
  /// built again on every frame of the calendar opening and a card painted
  /// on every frame of a scroll, and new filters each time were a shader
  /// made afresh for each, and a layer the renderer could not keep.
  static List<ui.ImageFilter> stages(
    List<Effect> effects, {
    required double ratio,
    double blurShare = 1,
    Color? colour,
    Placing? at,
  }) {
    // Only the liquid glass reads where it is: a run without it is the
    // same wherever it is drawn.
    final key = _StagesKey(
      effects,
      ratio,
      blurShare,
      colour,
      EffectComposition.placed(effects) ? at : null,
    );
    final kept = _built.remove(key);
    if (kept != null) return _built[key] = kept;
    final made = _stages(
      effects,
      ratio: ratio,
      blurShare: blurShare,
      colour: colour,
      at: at,
    );
    _built[key] = made;
    if (_built.length > _kept) _built.remove(_built.keys.first);
    return made;
  }

  /// The blur, as a share of its own, of the [serial]th glass: a hair
  /// short of it, each of eight in turn a hair further. Where every glass
  /// reading one copy of the screen ([BackdropGroup]) has the same filter,
  /// Impeller filters the whole copy once for them all — the whole screen,
  /// for a head, a bar and a plus that cover a fifth of it, or the cards
  /// in sight; that cost a frame on Agents a third more than filtering
  /// each glass's own. Consecutive glasses with the same blur settings
  /// get different filters, so a group containing both can filter each
  /// glass's area separately. The eight values repeat to reuse filters.
  static double apart(int serial) => 1 - (serial % 8 + 1) / 10000;

  /// The head's, apart from every other glass's ([apart]): it reads the
  /// shell's copy with the tab bar and the plus.
  static const headApart = 0.998;

  /// The plus uses the bar's surface and shares the shell's backdrop copy.
  static const plusApart = 0.997;

  /// Runs built lately, the latest last.
  static final _built = <_StagesKey, List<ui.ImageFilter>>{};

  /// How many are kept: the head's bands, the bar, each size of card on a
  /// screen, a liquid glass moving.
  static const _kept = 96;

  static List<ui.ImageFilter> _stages(
    List<Effect> effects, {
    required double ratio,
    required double blurShare,
    required Color? colour,
    required Placing? at,
  }) {
    final all = <ui.ImageFilter>[];
    ui.ImageFilter? stage;
    var blurred = false, withShader = false, withLens = false;
    void close() {
      if (stage case final filter?) {
        all.add(filter);
        if (withShader) _withShaders[filter] = true;
        if (withLens) _withLenses[filter] = true;
      }
      stage = null;
      blurred = false;
      withShader = false;
      withLens = false;
    }

    void add(ui.ImageFilter filter, {bool blur = false, EffectKind? shader}) {
      if (blurred && shader != null) close();
      stage = switch (stage) {
        final inner? => ui.ImageFilter.compose(outer: filter, inner: inner),
        null => filter,
      };
      blurred |= blur;
      withShader |= shader != null;
      withLens |= shader == EffectKind.refraction;
    }

    for (final effect in EffectComposition.blurFirst(effects)) {
      if (effect.kind == EffectKind.refraction) {
        // Frost the backdrop with a Gaussian before the lens bends it and
        // lights the rim. The frost also draws without runtime shaders.
        final sigma = effect.number('blurRadius') * blurShare;
        if (sigma > 0) add(_gaussian(sigma), blur: true);
      }
      if (_filter(effect, ratio, blurShare, at) case final filter?) {
        add(
          filter,
          blur: effect.kind == EffectKind.blur,
          shader: effect.kind.shader == null ? null : effect.kind,
        );
      }
    }
    if (colour != null && colour.a > 0) {
      add(ColorFilter.mode(colour, BlendMode.srcOver));
    }
    close();
    return all;
  }

  /// Stages ([stages]) with a shader of ours in them.
  static final _withShaders = Expando<bool>();

  /// Whether [stage], one of [stages]', has a shader of ours in it, and so
  /// must read a copy of the screen of its own ([shaded]).
  static bool shadedStage(ui.ImageFilter stage) => _withShaders[stage] ?? false;

  static final _withLenses = Expando<bool>();

  /// Whether this stage's shader uses screen coordinates.
  static bool placedStage(ui.ImageFilter stage) => _withLenses[stage] ?? false;

  /// Paints [shape] filled with [colour] and [effects] drawn over that
  /// fill alone: a surface without a blur, a card's pane.
  ///
  /// A fill is the same everywhere, so what the effects make of it is too —
  /// one colour, painted as it is ([fillOf]) — but for the noise, which
  /// only differs pixel by pixel. That is drawn once, into a tile
  /// ([tileOf]), and the shape is painted with the tile laid edge to edge:
  /// one plain draw. Run as filters over a layer of its own,
  /// as before, each card and each solid surface cost a pass of the GPU
  /// off the screen, every frame; with noise on the cards, the ground and
  /// the calendar, those were most of what a frame of a scroll cost.
  /// [ratio] is the screen's pixels to a point: the tile is drawn a pixel
  /// of it to a pixel of the screen. Until the tile is made, the effects
  /// are run over a layer as they were; its [TileSlot] tells when it is in.
  /// [opacity] lets it through at that much; [origin], where the tile is
  /// laid from, is the shape's corner unless a surface painted in parts
  /// lays them all from one; those parts are not [smooth]ed at their
  /// edges. [grainBounds] limits the tile work for partially visible surfaces.
  static void paintSolid(
    Canvas canvas,
    RRect shape,
    Color colour,
    List<Effect> effects,
    double ratio, {
    double opacity = 1,
    Offset? origin,
    bool smooth = true,
    Rect? grainBounds,
  }) {
    final stages = Effects.stages(
      effects,
      ratio: ratio,
      // A layer's shader is handed the layer, not the screen.
      at: (
        rect: Offset.zero & shape.outerRect.size * ratio,
        radius: shape.tlRadiusX * ratio,
      ),
    );
    if (stages.isEmpty) {
      if (colour.a > 0) {
        canvas.drawRRect(
          shape,
          Paint()
            ..color = colour.withValues(alpha: colour.a * opacity)
            ..isAntiAlias = smooth,
        );
      }
      return;
    }
    if (fillOf(effects, colour) case final fill?) {
      if (fill.a > 0) {
        canvas.drawRRect(
          shape,
          Paint()
            ..color = fill.withValues(alpha: fill.a * opacity)
            ..isAntiAlias = smooth,
        );
      }
      return;
    }
    if (tileOf(effects, colour, ratio)?.tile case final tile?) {
      tile.paint(
        canvas,
        shape,
        origin: origin ?? shape.outerRect.topLeft,
        ratio: ratio,
        opacity: opacity,
        smooth: smooth,
        bounds: grainBounds,
      );
      return;
    }
    canvas.save();
    canvas.clipRRect(shape);
    if (opacity < 1) {
      canvas.saveLayer(
        shape.outerRect,
        Paint()..color = Color.fromRGBO(0, 0, 0, opacity),
      );
    }
    paintThrough(canvas, shape.outerRect, stages, () {
      if (colour.a > 0) canvas.drawRRect(shape, Paint()..color = colour);
    });
    if (opacity < 1) canvas.restore();
    canvas.restore();
  }

  /// The one colour [effects] make of a fill of [colour] where they have
  /// no noise ([paintSolid]). Effects that need a tile or a layer return null.
  static Color? fillOf(List<Effect> effects, Color colour) {
    if (!EffectComposition.tiled(effects) || shaded(effects)) return null;
    final fill = effectFill([
      colour.r,
      colour.g,
      colour.b,
      colour.a,
    ], _pixelSteps(effects));
    return Color.from(
      alpha: fill[3],
      red: fill[0],
      green: fill[1],
      blue: fill[2],
    );
  }

  /// The tile [effects] over a fill of [colour] are drawn from
  /// ([paintSolid]), made or being made; null for those a tile can't stand
  /// in for ([EffectComposition.tiled]), or those that are one colour all
  /// over ([fillOf]). Its painters listen for it and hold it while in use.
  static TileSlot? tileOf(List<Effect> effects, Color colour, double ratio) {
    if (!EffectComposition.tiled(effects) || !shaded(effects)) return null;
    if (stages(effects, ratio: ratio).isEmpty) return null;
    // The noise is the only thing that differs from pixel to pixel; a
    // tile this size repeats too far apart to be seen in it.
    return EffectTiles.slot(
      effects,
      colour,
      () => _pixelSteps(effects),
      folded: false,
    );
  }

  /// The noise at the end of a glass's [effects] folded into its [colour]
  /// ([EffectComposition.foldedStrength]): the colour, its speckles in it, a tile to be laid
  /// over the glass in the colour's place, made or being made. Null where
  /// it can't be. Whatever builds the glass ([foldNoise]) listens to it,
  /// to be built again with it when it is in.
  static TileSlot? foldedSlot(List<Effect> effects, Color colour) {
    if (!shaders || !_programs.containsKey(EffectKind.noise.shader)) {
      return null;
    }
    final run = EffectComposition.blurFirst(effects);
    if (run.isEmpty) return null;
    final noise = run.last;
    final strength = EffectComposition.foldedStrength(noise, colour);
    if (strength == null) return null;
    return EffectTiles.slot(
      [noise],
      colour,
      () => [NoiseStep(strength, noise.number('lightness'))],
      folded: true,
    );
  }

  /// [effects] of a glass in [colour] as they are drawn ([EffectComposition.blurFirst]),
  /// their noise at the end folded into the colour as a [tile]
  /// ([foldedSlot]), once it is made, and left out of the [rest] where it can be: it comes
  /// after a blur, so it read a copy of the screen of its own, after the
  /// blur's — for example, the tab bar's, the plus's or the head's.
  /// But it only moves each pixel lighter or darker by a little, and the
  /// glass's colour is laid over it at its alpha a: so what shows is the
  /// colour at a, over what is under at 1 − a, moved by (1 − a) of the
  /// noise — the same as the colour, moved by (1 − a) / a of the noise,
  /// laid over what is under. That is a tile, drawn once.
  static ({List<Effect> rest, EffectTile? tile}) foldNoise(
    List<Effect> effects,
    Color colour,
  ) {
    final run = EffectComposition.blurFirst(effects);
    if (foldedSlot(effects, colour)?.tile case final tile?) {
      return (rest: run.sublist(0, run.length - 1), tile: tile);
    }
    return (rest: run, tile: null);
  }

  /// A glass of [effects] and [colour] as it is drawn: the stages to run
  /// over what is under it ([stages]), the colours then laid [over] what
  /// they draw, first to last, and a [tile] over those: its own colour
  /// with its noise folded in ([foldNoise]).
  ///
  /// Colours laid over in the normal blend at the end of the run are laid
  /// over as they are, as the glass's own is: run as a filter, each was a
  /// pass of the GPU off the screen.
  static ({List<ui.ImageFilter> stages, List<Color> over, EffectTile? tile})
  glassOf(
    List<Effect> effects,
    Color colour, {
    required double ratio,
    double blurShare = 1,
    Placing? at,
    bool opaqueBackdrop = false,
  }) {
    final (:rest, :tile) = foldNoise(effects, colour);
    final (:run, :over) = EffectComposition.glassLayers(
      rest,
      tile == null ? colour : const Color(0x00000000),
      opaqueBackdrop: opaqueBackdrop,
      lensReady:
          at != null && _programs.containsKey(EffectKind.refraction.shader),
    );
    return (
      stages: stages(run, ratio: ratio, blurShare: blurShare, at: at),
      over: over,
      tile: tile,
    );
  }

  /// Paints [paint] through [stages] on [canvas] within [bounds]: each
  /// filter a layer over what came before it. For the surfaces without a
  /// blur and the cards, whose effects are drawn over their own painting.
  static void paintThrough(
    Canvas canvas,
    Rect bounds,
    List<ui.ImageFilter> stages,
    VoidCallback paint,
  ) {
    for (final filter in stages.reversed) {
      canvas.saveLayer(bounds, Paint()..imageFilter = filter);
    }
    paint();
    for (var i = 0; i < stages.length; i++) {
      canvas.restore();
    }
  }

  static ui.ImageFilter? _filter(
    Effect e,
    double ratio,
    double blurShare,
    Placing? at,
  ) {
    switch (e.kind) {
      case EffectKind.blur:
        final sigma = e.number('radius') * blurShare;
        final light = e.number('brightness');
        final blur = sigma > 0 ? _gaussian(sigma) : null;
        if (light == 1) return blur;
        final dim = ColorFilter.matrix(EffectComposition.brightness(light));
        return blur == null
            ? dim
            : ui.ImageFilter.compose(outer: dim, inner: blur);
      case EffectKind.color:
        return colourFilter(Color(e['colour'] as int), e['blend'] as int);
      case EffectKind.luminosity:
        return ColorFilter.matrix(
          EffectComposition.luminosity(
            shift: e.number('shift'),
            multiplier: e.number('multiplier'),
            contrast: e.number('contrast'),
            centre: e.number('centre'),
            saturation: e.number('saturation'),
          ),
        );
      default:
        return _shaded(e, ratio, at);
    }
  }

  // Only the standalone scroll benchmark records Gaussian stages.
  static Expando<double>? probeSigma;
  static ui.ImageFilter _gaussian(double sigma) {
    final filter = ui.ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: TileMode.mirror,
    );
    probeSigma?[filter] = sigma;
    return filter;
  }

  /// The colour effect: [colour] laid over in Blur my Shell's [blend]
  /// mode. All but "plus darker" are the renderer's own; that one is the
  /// colour less one added on, which a matrix does.
  static ColorFilter colourFilter(Color colour, int blend) {
    if (EffectComposition.blendOf(blend) case final mode?) {
      return ColorFilter.mode(colour, mode);
    }
    return ColorFilter.matrix(EffectComposition.plusDarker(colour));
  }

  static bool get lensReady =>
      shaders && _programs.containsKey(EffectKind.refraction.shader);

  /// A single refraction pass for up to four disjoint rounded controls.
  static ui.ImageFilter sharedLens(
    Effect lens,
    double ratio,
    List<Rect> bounds,
  ) {
    assert(bounds.isNotEmpty && bounds.length <= 4);
    final filter = _shaded(lens, ratio, (
      rect: bounds.first,
      radius: 99 * ratio,
    ), bounds)!;
    _withShaders[filter] = true;
    _withLenses[filter] = true;
    return filter;
  }

  static ui.FragmentShader probeShader(
    Effect e,
    double ratio,
    List<Rect> bounds,
    ui.Image img,
    double w,
    double h,
  ) {
    final shader = _shaderFor(e, ratio, (
      rect: bounds.first,
      radius: 99 * ratio,
    ), bounds)!;
    shader.setFloat(0, w);
    shader.setFloat(1, h);
    shader.setImageSampler(0, img);
    return shader;
  }

  static ui.ImageFilter? _shaded(
    Effect e,
    double ratio,
    Placing? at, [
    List<Rect> bounds = const [],
  ]) {
    final shader = _shaderFor(e, ratio, at, bounds);
    return shader == null ? null : ui.ImageFilter.shader(shader);
  }

  static ui.FragmentShader? _shaderFor(
    Effect e,
    double ratio,
    Placing? at, [
    List<Rect> bounds = const [],
  ]) {
    if (!shaders || !EffectComposition.hasShaderWork(e)) return null;
    final program = _programs[e.kind.shader];
    if (program == null) return null;
    final shader = program.fragmentShader();
    // 0 and 1 are the size, which the renderer sets.
    var i = 2;
    void put(double v) => shader.setFloat(i++, v);
    void colour(int argb) {
      final c = Color(argb);
      put(c.r);
      put(c.g);
      put(c.b);
      put(c.a);
    }

    switch (e.kind) {
      case EffectKind.noise:
        put(e.number('noise'));
        put(e.number('lightness'));
      case EffectKind.image:
        final picture = _picture(e['path'] as String);
        if (picture == null) return null;
        put(picture.width.toDouble());
        put(picture.height.toDouble());
        put(e.number('mix'));
        put(e.number('blend'));
        put(e.number('fit'));
        put(e.number('opacity'));
        shader.setImageSampler(1, picture);
      case EffectKind.refraction:
        // Nowhere to bend it round until the glass has been placed.
        if (at == null) return null;
        put(at.rect.left);
        put(at.rect.top);
        put(at.rect.width);
        put(at.rect.height);
        put(at.radius);
        put(e.number('strength'));
        put(e.number('bezel') * ratio);
        put(e.number('thickness'));
        put(e.number('zoom'));
        put(e.number('dispersion'));
        put(e.number('glare'));
        final angle = e.number('glareAngle') * math.pi / 180;
        put(math.cos(angle));
        put(math.sin(angle));
        put(e.number('glow'));
        put(e.number('border'));
        put(e.number('shadow'));
        put(e.number('tint'));
        colour(e['tintColour'] as int);
        for (var index = 1; index < 4; index++) {
          final rect = index < bounds.length ? bounds[index] : Rect.zero;
          put(rect.left);
          put(rect.top);
          put(rect.width);
          put(rect.height);
        }
      default:
        return null;
    }
    return shader;
  }
}

/// What [Effects.stages] were built from.
@immutable
class _StagesKey {
  final List<Effect> effects;
  final double ratio, blurShare;
  final Color? colour;
  final Placing? at;

  _StagesKey(this.effects, this.ratio, this.blurShare, this.colour, this.at);

  @override
  bool operator ==(Object other) =>
      other is _StagesKey &&
      other.ratio == ratio &&
      other.blurShare == blurShare &&
      other.colour == colour &&
      other.at == at &&
      listEquals(other.effects, effects);

  @override
  late final int hashCode = Object.hash(
    Object.hashAll(effects),
    ratio,
    blurShare,
    colour,
    at,
  );
}
