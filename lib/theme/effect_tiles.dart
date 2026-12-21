import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'effect_pixels.dart';
import 'effect_settings.dart';

/// Lazy uploads and retention of tiles held by active painters.
abstract final class EffectTiles {
  static void invalidate() {
    _slots.clear();
    _idle.clear();
  }

  /// The slot kept for this effect run and colour; else a new one, and [colour] run through
  /// [steps] into a tile [_noiseTile] pixels square begun for it. Its
  /// pixels are worked out here ([effectPixels]) and uploaded as a
  /// picture's are, with rows to spare above and below ([paddedTile]).
  static TileSlot slot(
    List<Effect> effects,
    Color colour,
    List<PixelStep> Function() steps, {
    required bool folded,
  }) {
    final key = _TileKey(effects, colour, folded: folded);
    if (_slots[key] case final kept?) {
      if (_idle.remove(key)) _idle.add(key);
      return kept;
    }
    final slot = TileSlot._(key);
    _slots[key] = slot;
    _letGo(slot);
    _making++;
    _begun++;
    const size = _noiseTile, pad = EffectTile.pad;
    ui.decodeImageFromPixels(
      paddedTile(
        effectPixels([colour.r, colour.g, colour.b, colour.a], steps(), size),
        size,
        pad,
      ),
      size,
      size + 2 * pad,
      ui.PixelFormat.rgba8888,
      (image) {
        _making--;
        // Let go of while it was made: nothing will draw it.
        if (!identical(_slots[key], slot)) {
          image.dispose();
          return;
        }
        slot._in(EffectTile._(image));
      },
    );
    return slot;
  }

  /// Every slot held, and those kept unheld, by what they draw.
  static final _slots = <_TileKey, TileSlot>{};

  /// The slots nothing holds, the latest last: kept for a while, to be
  /// taken up again.
  static final _idle = <_TileKey>{};

  /// [slot] is held: kept however many others are.
  static void _held(TileSlot slot) {
    if (identical(_slots[slot._key], slot)) _idle.remove(slot._key);
  }

  /// [slot] is held no longer, or never was: kept among the latest
  /// [_keptTiles] unheld. Those over are let go of once the frame is
  /// done, not at once: a painter made in a build holds its slot only as
  /// it is set in place, after the build has made every other.
  static void _letGo(TileSlot slot) {
    if (!identical(_slots[slot._key], slot)) return;
    _idle
      ..remove(slot._key)
      ..add(slot._key);
    if (_idle.length > _keptTiles && !_trimming) {
      _trimming = true;
      scheduleMicrotask(() {
        _trimming = false;
        while (_idle.length > _keptTiles) {
          // Let go of, not disposed: a painter may hold its tile yet. Its
          // image goes when nothing does.
          _slots.remove(_idle.first);
          _idle.remove(_idle.first);
        }
      });
    }
  }

  static var _trimming = false;

  /// Tiles begun and not yet in.
  static var _making = 0;

  /// Tiles begun so far.
  static var _begun = 0;

  /// Whether a tile begun is not in yet.
  @visibleForTesting
  static bool get makingTiles => _making > 0;

  /// How many tiles have been begun so far.
  @visibleForTesting
  static int get tilesBegun => _begun;

  /// How many tiles nothing holds are kept: a third of a megabyte each. Those held are kept however many: a screen of cards of
  /// fifty colours drawn again on each tile's coming in, letting go of
  /// another to draw it, made them again and again (asked 2026-12-08).
  static const _keptTiles = 48;

  /// A noisy tile's side, in pixels.
  static const _noiseTile = 256;
}

/// What an [EffectTile] was drawn from: [effects] over [colour], or, as a
/// glass's, its noise [folded] into it by the renderer.
@immutable
class _TileKey {
  final List<Effect> effects;
  final Color colour;
  final bool folded;

  const _TileKey(this.effects, this.colour, {required this.folded});

  @override
  bool operator ==(Object other) =>
      other is _TileKey &&
      other.colour == colour &&
      other.folded == folded &&
      listEquals(other.effects, effects);

  @override
  int get hashCode => Object.hash(Object.hashAll(effects), colour, folded);
}

/// A tile ([EffectTile]) as it is made and once it is in ([tile]): tells
/// those listening when it comes in, and is kept while any listen — the
/// painters drawn from it, as their `repaint`, and the glasses built with
/// it by the renderer.
class TileSlot extends ChangeNotifier {
  final _TileKey _key;
  EffectTile? _tile;

  TileSlot._(this._key);

  /// The tile, once it is in.
  EffectTile? get tile => _tile;

  void _in(EffectTile tile) {
    _tile = tile;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    final held = hasListeners;
    super.addListener(listener);
    if (!held) EffectTiles._held(this);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) EffectTiles._letGo(this);
  }
}

/// A fill with its effects drawn over it, a pixel of the screen to a pixel
/// of [image], to be laid edge to edge: [EffectTiles._noiseTile] square,
/// between [pad] rows above and below ([paddedTile]).
class EffectTile {
  final ui.Image image;

  EffectTile._(this.image);

  /// The rows spared above and below the tile. On a phone the first block
  /// of a picture's memory, 64 × 16 pixels, came back stale on the screen:
  /// laid edge to edge by an [ImageShader], which draws every pixel of
  /// its picture, the tile had a corner of blocks every 256 pixels across
  /// the head and the bar, whether it was drawn off the screen or its
  /// pixels uploaded (asked 2026-12-08). Twice as many as that block, each
  /// way, should the memory start at the picture's foot.
  static const pad = 32;

  /// Paints [shape] laid with it from [origin] on, for a screen of [ratio]
  /// pixels to a point, at [opacity]: as sprites, each the part of a tile
  /// that lies in the shape and the optional visible [bounds], all in one
  /// draw. The full rounded shape clips the result, [smooth] at its edge.
  void paint(
    Canvas canvas,
    RRect shape, {
    required Offset origin,
    required double ratio,
    double opacity = 1,
    bool smooth = true,
    Rect? bounds,
  }) {
    final visible = bounds == null
        ? shape.outerRect
        : shape.outerRect.intersect(bounds);
    if (visible.isEmpty) return;
    final sprites = spritesOf(visible, origin, ratio, image.width, pad);
    if (sprites.isEmpty) return;
    final rounded = !shape.isRect;
    if (rounded) {
      canvas.save();
      canvas.clipRRect(shape, doAntiAlias: smooth);
    }
    canvas.drawAtlas(
      image,
      [for (final s in sprites) s.at],
      [for (final s in sprites) s.from],
      null,
      null,
      null,
      // Taken pixel for pixel, never smoothed: the noise is a pixel's.
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, opacity)
        ..filterQuality = FilterQuality.none,
    );
    if (rounded) canvas.restore();
  }

  /// The sprites [bounds] is laid with from a tile [size] pixels square,
  /// [pad] rows down its picture, laid edge to edge from [origin] on a
  /// screen of [ratio] pixels to a point: where each goes, and the part of
  /// the picture it is.
  @visibleForTesting
  static List<({RSTransform at, Rect from})> spritesOf(
    Rect bounds,
    Offset origin,
    double ratio,
    int size,
    int pad,
  ) {
    final side = size / ratio;
    // Fractions of a pixel off a tile's edge count as on it.
    const near = 1e-6;
    int first(double from, double o) => ((from - o) / side + near).floor();
    int end(double to, double o) => ((to - o) / side - near).ceil();
    final sprites = <({RSTransform at, Rect from})>[];
    for (
      var j = first(bounds.top, origin.dy);
      j < end(bounds.bottom, origin.dy);
      j++
    ) {
      final tileTop = origin.dy + j * side;
      final top = math.max(bounds.top, tileTop);
      final bottom = math.min(bounds.bottom, tileTop + side);
      if (bottom - top <= near) continue;
      for (
        var i = first(bounds.left, origin.dx);
        i < end(bounds.right, origin.dx);
        i++
      ) {
        final tileLeft = origin.dx + i * side;
        final left = math.max(bounds.left, tileLeft);
        final right = math.min(bounds.right, tileLeft + side);
        if (right - left <= near) continue;
        sprites.add((
          at: RSTransform(1 / ratio, 0, left, top),
          from: Rect.fromLTRB(
            (left - tileLeft) * ratio,
            pad + (top - tileTop) * ratio,
            (right - tileLeft) * ratio,
            pad + (bottom - tileTop) * ratio,
          ),
        ));
      }
    }
    return sprites;
  }
}
