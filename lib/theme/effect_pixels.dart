import 'dart:math' as math;
import 'dart:typed_data';

/// The effects over a fill as the renderer draws them, worked out pixel by
/// pixel here instead: for a tile ([Effects.paintSolid]), or the one colour
/// a fill without noise comes to. Pixels made here are uploaded as a
/// decoded picture's are, off no pass of the GPU.
sealed class PixelStep {
  const PixelStep();

  /// Applies itself to [px], unpremultiplied red, green, blue, alpha in
  /// 0–1, of the pixel at [x], [y].
  void apply(Float64List px, int x, int y);
}

/// A colour matrix, as `ColorFilter.matrix` has it: five columns, four
/// rows, run over the unpremultiplied colour, its offsets on 0–255.
class MatrixStep extends PixelStep {
  final List<double> matrix;

  const MatrixStep(this.matrix);

  @override
  void apply(Float64List px, int x, int y) {
    final m = matrix;
    final r = px[0], g = px[1], b = px[2], a = px[3];
    for (var i = 0; i < 4; i++) {
      final row = i * 5;
      px[i] =
          (m[row] * r +
                  m[row + 1] * g +
                  m[row + 2] * b +
                  m[row + 3] * a +
                  m[row + 4] / 255)
              .clamp(0.0, 1.0);
    }
  }
}

/// The blends a [BlendStep] lays its colour over in, as the renderer's
/// `BlendMode`s of the same names.
enum PixelBlend {
  srcOver,
  multiply,
  screen,
  overlay,
  darken,
  lighten,
  plus,
  colorDodge,
  colorBurn,
  hardLight,
  softLight,
  difference,
  exclusion,
  hue,
  saturation,
  color,
  luminosity,
}

/// [colour] (unpremultiplied red, green, blue, alpha in 0–1) laid over the
/// pixel in [blend], as `ColorFilter.mode` lays it: the colour the source,
/// the pixel what is under.
class BlendStep extends PixelStep {
  final List<double> colour;
  final PixelBlend blend;

  const BlendStep(this.colour, this.blend);

  @override
  void apply(Float64List px, int x, int y) {
    final sa = colour[3], da = px[3];
    final a = switch (blend) {
      PixelBlend.plus => math.min(1.0, sa + da),
      _ => sa + da - sa * da,
    };
    // Each channel premultiplied, then back.
    final mixed = Float64List(3);
    final b = _blended(blend, colour, px);
    for (var i = 0; i < 3; i++) {
      final s = colour[i] * sa, d = px[i] * da;
      mixed[i] = switch (blend) {
        PixelBlend.srcOver => s + d * (1 - sa),
        PixelBlend.plus => math.min(1.0, s + d),
        // The W3C's general form: what of each shows where the other
        // doesn't, and the blend of the two where both do.
        _ => s * (1 - da) + d * (1 - sa) + sa * da * b[i],
      };
    }
    px[3] = a.clamp(0.0, 1.0);
    for (var i = 0; i < 3; i++) {
      px[i] = a > 0 ? (mixed[i] / a).clamp(0.0, 1.0) : 0.0;
    }
  }

  /// The blend of source [s] over backdrop [d], unpremultiplied, as the
  /// W3C's compositing spec has it. Unused for source over and plus.
  static List<double> _blended(
    PixelBlend blend,
    List<double> s,
    List<double> d,
  ) {
    double each(double cs, double cb) => switch (blend) {
      PixelBlend.multiply => cb * cs,
      PixelBlend.screen => cb + cs - cb * cs,
      PixelBlend.overlay => _hardLight(cb, cs),
      PixelBlend.darken => math.min(cb, cs),
      PixelBlend.lighten => math.max(cb, cs),
      PixelBlend.colorDodge =>
        cb == 0 ? 0 : (cs >= 1 ? 1 : math.min(1, cb / (1 - cs))),
      PixelBlend.colorBurn =>
        cb >= 1 ? 1 : (cs <= 0 ? 0 : 1 - math.min(1, (1 - cb) / cs)),
      PixelBlend.hardLight => _hardLight(cs, cb),
      PixelBlend.softLight => _softLight(cs, cb),
      PixelBlend.difference => (cb - cs).abs(),
      PixelBlend.exclusion => cb + cs - 2 * cb * cs,
      _ => 0,
    };
    final cs = [s[0], s[1], s[2]], cb = [d[0], d[1], d[2]];
    return switch (blend) {
      PixelBlend.hue => _setLum(_setSat(cs, _sat(cb)), _lum(cb)),
      PixelBlend.saturation => _setLum(_setSat(cb, _sat(cs)), _lum(cb)),
      PixelBlend.color => _setLum(cs, _lum(cb)),
      PixelBlend.luminosity => _setLum(cb, _lum(cs)),
      _ => [for (var i = 0; i < 3; i++) each(cs[i], cb[i])],
    };
  }

  /// Hard light of [cs] over [cb]; overlay is it with the two swapped.
  static double _hardLight(double cs, double cb) =>
      cs <= 0.5 ? cb * 2 * cs : cb + (2 * cs - 1) - cb * (2 * cs - 1);

  static double _softLight(double cs, double cb) {
    if (cs <= 0.5) return cb - (1 - 2 * cs) * cb * (1 - cb);
    final dark = cb <= 0.25 ? ((16 * cb - 12) * cb + 4) * cb : math.sqrt(cb);
    return cb + (2 * cs - 1) * (dark - cb);
  }

  static double _lum(List<double> c) => 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2];

  static List<double> _clip(List<double> c) {
    final l = _lum(c);
    final n = c.reduce(math.min), x = c.reduce(math.max);
    return [
      for (var v in c)
        if (n < 0)
          l + (v - l) * l / (l - n)
        else if (x > 1)
          l + (v - l) * (1 - l) / (x - l)
        else
          v,
    ];
  }

  static List<double> _setLum(List<double> c, double l) {
    final d = l - _lum(c);
    return _clip([for (final v in c) v + d]);
  }

  static double _sat(List<double> c) => c.reduce(math.max) - c.reduce(math.min);

  static List<double> _setSat(List<double> c, double s) {
    final n = c.reduce(math.min), x = c.reduce(math.max);
    if (x <= n) return [0, 0, 0];
    return [for (final v in c) (v - n) * s / (x - n)];
  }
}

/// The noise (`shaders/fx_noise.frag`): each pixel made lighter or darker
/// by a random amount, [noise] at most, [lightness] where the speckles
/// sit. Its random is the shader's, though a phone's GPU works it out to
/// fewer places: a pixel's own speckle may differ, never how they spread.
class NoiseStep extends PixelStep {
  final double noise, lightness;

  const NoiseStep(this.noise, this.lightness);

  static double _fract(double v) => v - v.floorToDouble();

  /// The shader's hash of a pixel's corner.
  static double hash(int x, int y) {
    var q0 = _fract(x * 0.1031),
        q1 = _fract(y * 0.1031),
        q2 = _fract(x * 0.1031);
    final d = q0 * (q1 + 33.33) + q1 * (q2 + 33.33) + q2 * (q0 + 33.33);
    q0 += d;
    q1 += d;
    q2 += d;
    return _fract((q0 + q1) * q2);
  }

  @override
  void apply(Float64List px, int x, int y) {
    final low = (lightness - 2).clamp(-1.0, 0.0);
    final high = lightness.clamp(0.0, 1.0);
    final s = low + (high - low) * hash(x, y);
    final by = s * noise * 0.2;
    for (var i = 0; i < 3; i++) {
      px[i] = (px[i] + by).clamp(0.0, 1.0);
    }
  }
}

/// [fill] (unpremultiplied red, green, blue, alpha in 0–1) run through
/// [steps] up to the first noise, which is the same for every pixel; all
/// of them where there is no noise.
Float64List effectFill(List<double> fill, List<PixelStep> steps) {
  final first = steps.indexWhere((s) => s is NoiseStep);
  final same = Float64List.fromList(fill);
  for (final step in first < 0 ? steps : steps.sublist(0, first)) {
    step.apply(same, 0, 0);
  }
  return same;
}

/// Every colour and noise setting samples the same positions. Keep one
/// field of doubles for the standard tile so rounding stays pixel-exact.
const noiseTileSize = 256;
final _hashes = _noiseHashes();

Float64List _noiseHashes() {
  final values = Float64List(noiseTileSize * noiseTileSize);
  for (var y = 0; y < noiseTileSize; y++) {
    for (var x = 0; x < noiseTileSize; x++) {
      values[y * noiseTileSize + x] = NoiseStep.hash(x, y);
    }
  }
  return values;
}

/// With just noise left, alpha is constant and each channel goes straight
/// into the upload buffer. This also covers noise folded into glass.
void _grain(Uint8List out, Float64List fill, NoiseStep step) {
  final low = (step.lightness - 2).clamp(-1.0, 0.0);
  final range = step.lightness.clamp(0.0, 1.0) - low;
  final a = fill[3], alpha = (a * 255).round();
  final hashes = _hashes;
  for (var i = 0; i < hashes.length; i++) {
    final by = (low + range * hashes[i]) * step.noise * 0.2;
    final at = i * 4;
    for (var c = 0; c < 3; c++) {
      out[at + c] = ((fill[c] + by).clamp(0.0, 1.0) * a * 255).round();
    }
    out[at + 3] = alpha;
  }
}

/// [fill] (unpremultiplied red, green, blue, alpha in 0–1) run through
/// [steps] in a tile [size] pixels square: its pixels, premultiplied
/// RGBA, a byte each, as `decodeImageFromPixels` takes them.
Uint8List effectPixels(List<double> fill, List<PixelStep> steps, int size) {
  final out = Uint8List(size * size * 4);
  final px = Float64List(4);
  // Only the noise differs from pixel to pixel: what comes before it is
  // the same for every pixel, worked out once; without it, every pixel is
  // the first one's.
  final first = steps.indexWhere((s) => s is NoiseStep);
  final same = effectFill(fill, steps);
  if (size == noiseTileSize && first >= 0 && first == steps.length - 1) {
    _grain(out, same, steps.last as NoiseStep);
    return out;
  }
  final rest = first < 0 ? const <PixelStep>[] : steps.sublist(first);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final at = (y * size + x) * 4;
      if (rest.isEmpty && at > 0) {
        out.setRange(at, at + 4, out, 0);
        continue;
      }
      px.setAll(0, same);
      for (final step in rest) {
        step.apply(px, x, y);
      }
      final a = px[3];
      out[at] = (px[0] * a * 255).round();
      out[at + 1] = (px[1] * a * 255).round();
      out[at + 2] = (px[2] * a * 255).round();
      out[at + 3] = (a * 255).round();
    }
  }
  return out;
}

/// [tile]'s pixels ([effectPixels], [size] square) with [pad] rows more
/// above and below it, those of its foot above and of its head below: as
/// it is laid edge to edge, rows it would lie beside. Drawn from the rows
/// between ([EffectTile]), never from the first of the picture: on a phone
/// the first block of a picture's memory came back stale on the screen,
/// as a corner of blocks at every tile's, whether drawn or uploaded
/// (asked 2026-12-08).
Uint8List paddedTile(Uint8List tile, int size, int pad) {
  final row = size * 4;
  final out = Uint8List(row * (size + 2 * pad));
  out.setRange(0, row * pad, tile, row * (size - pad));
  out.setRange(row * pad, row * (pad + size), tile);
  out.setRange(row * (pad + size), out.length, tile);
  return out;
}
