import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../theme/effects.dart';
import 'surface_box.dart';

/// Single scrolling surface used only by integration_test/scroll_probe.dart.
/// Never share samples between screens. The production renderer keeps its
/// live backdrop for overlapping cards, media, animations and custom effects.
abstract final class ProbeRows {
  static bool enabled = false;

  static int captures = 0, misses = 0, layouts = 0, groups = 0;
  static int blockSize = 3;
  static String get stats =>
      'captures=$captures strips=$misses layouts=$layouts groups=$groups';
  static void clearStats() {
    captures = misses = layouts = groups = 0;
  }

  static void begin({int rowsPerImage = 3}) {
    assert(rowsPerImage > 0);
    blockSize = rowsPerImage;
    reset();
    enabled = true;
    Effects.probeSigma ??= Expando<double>();
  }

  static void end() {
    reset();
    enabled = false;
  }

  // At most twelve strips, shared only at the same blur radius. The keyed
  // offset is in content coordinates, so a scroll can move an existing strip.

  static final rows = <_RowGroup>{};

  static final drawings = Expando<ui.Picture>();
  static final tiles = <(int, int), ui.Image>{};
  static ScrollPosition? pos;
  static double get scroll => pos?.hasPixels == true ? pos!.pixels : 0;

  static void reset() {
    pos = null;
    for (final i in tiles.values) {
      drawings[i]?.dispose();
      i.dispose();
    }
    tiles.clear();
    rows.clear();
  }

  // At the test phone's density one input sample spans about 5.6 pixels.
  // Read three standard deviations past the boundary for the Gaussian.
  static const step = 288.0, scale = 0.5;
  static ui.Image tile(int sig, int start, Color ground, double width) {
    final key = (sig, start);
    final old = tiles[key];
    if (old != null) return old;
    misses++;
    final y = start * step;
    final pad = sig * 3;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.scale(scale);
    c.translate(0, -y);
    c.saveLayer(
      Rect.fromLTWH(-pad.toDouble(), y - pad, width + pad * 2, step + pad * 2),
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sig.toDouble(),
          sigmaY: sig.toDouble(),
          tileMode: TileMode.clamp,
        ),
    );
    c.drawColor(ground, BlendMode.src);
    final paint = Paint()..filterQuality = FilterQuality.low;
    for (final row in rows) {
      if (row.image == null) continue;
      if (!row.attached) continue;
      final top = row.top!;
      final rect = Rect.fromLTWH(0, top, row.size.width, row.size.height);
      if (rect.top < y + step + pad && rect.bottom > y - pad) {
        c.drawImageRect(row.image!, Offset.zero & row.source, rect, paint);
      }
    }
    c.restore();
    final pic = rec.endRecording();
    final image = pic.toImageSync(
      (width * scale).ceil(),
      (step * scale).ceil(),
    );
    pic.dispose();
    if (tiles.length >= 12) {
      final evicted = tiles.remove(tiles.keys.first)!;
      drawings[evicted]?.dispose();
      evicted.dispose();
    }
    final r = ui.PictureRecorder();
    Canvas(r).drawImageRect(
      image,
      Rect.fromLTWH(0, 0, width * scale, step * scale),
      Rect.fromLTWH(0, 0, width, step),
      Paint()..filterQuality = FilterQuality.low,
    );
    drawings[image] = r.endRecording();
    return tiles[key] = image;
  }

  static void draw(
    Canvas canvas,
    Offset at,
    Offset screen,
    Rect clip,
    Color ground,
    double width,
    int sigma, {
    Effect? lens,
    List<Rect>? bounds,
    double ratio = 1,
  }) {
    final top = screen.dy + clip.top + scroll;
    final bottom = screen.dy + clip.bottom + scroll;
    canvas.save();
    canvas.translate(at.dx - screen.dx, at.dy - screen.dy - scroll);
    for (var k = (top / step).floor(); k * step < bottom; k++) {
      final image = tile(sigma, k, ground, width);
      final dest = Rect.fromLTWH(0, k * step, width, step);
      if (lens != null) {
        final off = Offset(0, (k * step - scroll) * ratio);
        final rects = bounds!.map((r) => r.shift(-off)).toList();
        final shader = Effects.probeShader(
          lens,
          ratio,
          rects,
          image,
          width * ratio,
          step * ratio,
        );
        canvas.save();
        canvas.translate(0, k * step);
        canvas.scale(1 / ratio);
        canvas.drawRect(
          Offset.zero & Size(width * ratio, step * ratio),
          Paint()..shader = shader,
        );
        canvas.restore();
        shader.dispose();
      } else {
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, width * scale, step * scale),
          dest,
          Paint()..filterQuality = FilterQuality.low,
        );
      }
    }
    canvas.restore();
  }
}

// Each group contributes one full-resolution picture to the list and the
// same pixels to every blur intersecting it. Flutter revisits this layer on
// child paint changes, even when the scroll offset stays still.
class _RowGroup extends ContainerLayer {
  final List<RenderBox> children;
  final bool up;
  final Size size;
  final Offset offset;
  final double ratio;
  final ScrollPosition pos;
  ui.Image? image;
  late Size source;
  double? top;
  _RowGroup(
    this.children,
    this.up,
    this.size,
    this.offset,
    this.ratio,
    this.pos,
  );

  void invalidate() {
    final y = top;
    if (y == null) return;
    ProbeRows.tiles.removeWhere((key, image) {
      final base = key.$2 * ProbeRows.step;
      final pad = key.$1 * 3;
      if (y < base + ProbeRows.step + pad && y + size.height > base - pad) {
        ProbeRows.drawings[image]?.dispose();
        image.dispose();
        return true;
      }
      return false;
    });
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    ProbeRows.pos = pos;
    image?.dispose();
    invalidate();
    final box = up ? children.last : children.first;
    top = box.localToGlobal(Offset.zero).dy + ProbeRows.scroll;
    source = size * ratio;
    invalidate();
    ProbeRows.captures++;
    final src = ui.SceneBuilder();
    src.pushTransform(Matrix4.diagonal3Values(ratio, ratio, 1).storage);
    addChildrenToScene(src);
    src.pop();
    final scene = src.build();
    final img = scene.toImageSync(
      source.width.ceil().clamp(1, 8192),
      source.height.ceil().clamp(1, 8192),
    );
    scene.dispose();
    image = img;
    ProbeRows.rows.add(this);
    final rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(
      img,
      Offset.zero & source,
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
    final pic = rec.endRecording();
    engineLayer = builder.pushOffset(offset.dx, offset.dy);
    builder.addPicture(Offset.zero, pic);
    builder.pop();
    pic.dispose();
  }

  @override
  void dispose() {
    ProbeRows.rows.remove(this);
    invalidate();
    image?.dispose();
    super.dispose();
  }
}

Widget probeGlass(BuildContext context, int sigma, Widget child) => _Sheet(
  sigma,
  SurfaceBox.groundColourOf(context),
  MediaQuery.sizeOf(context).width,
  child,
);

class _Sheet extends SingleChildRenderObjectWidget {
  final int sigma;
  final Color ground;
  final double width;
  const _Sheet(this.sigma, this.ground, this.width, Widget child)
    : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSheet(this);
  @override
  void updateRenderObject(BuildContext context, _RenderSheet renderObject) {
    renderObject.data = this;
    renderObject.markNeedsPaint();
  }
}

class _RenderSheet extends RenderProxyBox {
  _Sheet data;
  _RenderSheet(this.data);
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void paint(PaintingContext context, Offset offset) {
    context.addLayer(
      _StripLayer(offset & size, localToGlobal(Offset.zero), data),
    );
    super.paint(context, offset);
  }
}

// Keep the control itself in the retained tree. Only placement changes
// while the list moves under it.
class _StripLayer extends Layer {
  final Rect clip;
  final Offset at;
  final _Sheet data;
  _StripLayer(this.clip, this.at, this.data);
  @override
  bool get alwaysNeedsAddToScene => true;
  @override
  void addToScene(ui.SceneBuilder builder) {
    final top = at.dy + ProbeRows.scroll;
    const step = ProbeRows.step;
    final active = builder.pushClipRect(clip, clipBehavior: Clip.hardEdge);
    for (var k = (top / step).floor(); k * step < top + clip.height; k++) {
      final image = ProbeRows.tile(data.sigma, k, data.ground, data.width);
      builder.addPicture(
        Offset(clip.left - at.dx, clip.top + k * step - top),
        ProbeRows.drawings[image]!,
      );
    }
    builder.pop();
    active.dispose();
  }
}

class ProbeLayer extends Layer {
  final void Function(Canvas) draw;
  ProbeLayer(this.draw);
  @override
  bool get alwaysNeedsAddToScene => true;
  @override
  void addToScene(ui.SceneBuilder builder) {
    final rec = ui.PictureRecorder();
    draw(Canvas(rec));
    final pic = rec.endRecording();
    builder.addPicture(Offset.zero, pic);
    pic.dispose();
  }
}

class ProbeList extends ListView {
  ProbeList.builder({
    super.key,
    required super.itemBuilder,
    super.controller,
    super.padding,
    super.itemCount,
    super.findChildIndexCallback,
    super.cacheExtent,
  }) : super.builder();
  @override
  Widget buildChildLayout(BuildContext context) => ProbeRows.enabled
      ? ProbeSliver(delegate: childrenDelegate)
      : super.buildChildLayout(context);
}

class ProbeSliver extends SliverList {
  const ProbeSliver({super.key, required super.delegate});
  ProbeSliver.builder({
    super.key,
    required super.itemBuilder,
    super.itemCount,
    super.findChildIndexCallback,
  }) : super.builder();
  @override
  RenderSliverList createRenderObject(BuildContext context) => ProbeRows.enabled
      ? _ProbeListRender(
          Scrollable.of(context).position,
          MediaQuery.devicePixelRatioOf(context),
          childManager: context as SliverMultiBoxAdaptorElement,
        )
      : super.createRenderObject(context);

  @override
  void updateRenderObject(BuildContext context, RenderSliverList renderObject) {
    super.updateRenderObject(context, renderObject);
    if (renderObject is _ProbeListRender) {
      final ratio = MediaQuery.devicePixelRatioOf(context);
      final pos = Scrollable.of(context).position;
      if (ratio != renderObject.ratio || pos != renderObject.pos) {
        renderObject.ratio = ratio;
        renderObject.pos = pos;
        renderObject.markNeedsLayout();
      }
    }
  }
}

// Move a group of rows together until an edge approaches, or Flutter
// requests fresh layout. This test exercises both sliver growth directions.
class _ProbeListRender extends RenderSliverList {
  ScrollPosition pos;
  double ratio;
  _ProbeListRender(this.pos, this.ratio, {required super.childManager});
  final blocks = <RenderBox, LayerHandle<_RowGroup>>{};
  final kept = LayerHandle<OffsetLayer>();
  bool _refilling = false;
  double? width;
  double? origin;
  double? span;
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void markNeedsLayout() {
    if (!_refilling) {
      width = null;
      origin = null;
    }
    super.markNeedsLayout();
  }

  @override
  void performLayout() {
    final c = constraints;
    final start = c.scrollOffset;
    final end = start + c.remainingPaintExtent;
    if (width == c.crossAxisExtent &&
        firstChild != null &&
        c.axis == Axis.vertical &&
        c.axisDirection == AxisDirection.down &&
        geometry?.scrollOffsetCorrection == null &&
        geometry != null) {
      final low = childScrollOffset(firstChild!)!;
      final high = childScrollOffset(lastChild!)! + paintExtentOf(lastChild!);
      // Refill by roughly one new row. Waiting for the viewport to approach
      // the last mounted row caused batches of eight builds during a fling.
      final before = -c.cacheOrigin;
      final after = c.remainingCacheExtent - before - c.remainingPaintExtent;
      if ((low == 0 || start - low >= before - 10) &&
          high - end >= after - 10 &&
          end <= geometry!.scrollExtent) {
        geometry = SliverGeometry(
          scrollExtent: geometry!.scrollExtent,
          maxPaintExtent: geometry!.maxPaintExtent,
          paintExtent: c.remainingPaintExtent,
          cacheExtent: calculateCacheOffset(c, from: low, to: high),
          hasVisualOverflow: true,
        );
        return;
      }
    }
    if (width != c.crossAxisExtent) origin = null;
    ProbeRows.layouts++;
    _refilling = width == c.crossAxisExtent && origin != null;
    try {
      super.performLayout();
    } finally {
      _refilling = false;
    }
    width = c.crossAxisExtent;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = constraints;
    if (firstChild == null || c.axisDirection != AxisDirection.down) {
      _clear();
      origin = null;
      super.paint(context, offset);
      return;
    }
    final up = c.growthDirection == GrowthDirection.reverse;
    final top = c.scrollOffset;
    final bottom = top + c.remainingPaintExtent;
    final dy = up ? geometry!.paintExtent + top : -top;
    // A child's layout, order or metrics changed outside the scroll refill.
    // Even groups with the same total height may now have different contents.
    if (origin == null) _clear();
    final layer = kept.layer ??= OffsetLayer();
    layer.offset = offset + Offset(0, dy);
    if (origin != null &&
        span == c.remainingPaintExtent &&
        (origin! - top).abs() < 195) {
      context.addLayer(layer);
      return;
    }
    final stale = Map.of(blocks);
    blocks.clear();
    ProbeRows.groups++;
    origin = top;
    span = c.remainingPaintExtent;
    context.pushLayer(layer, (context, _) {
      var child = firstChild;
      while (child != null) {
        final first = child;
        final start = childScrollOffset(child)!;
        final parts = <RenderBox>[child];
        var stop = start + paintExtentOf(child);
        child = childAfter(child);
        while (child != null && indexOf(child) % ProbeRows.blockSize != 0) {
          stop = childScrollOffset(child)! + paintExtentOf(child);
          parts.add(child);
          child = childAfter(child);
        }
        if (stop < top - 385 || start > bottom + 385 || stop <= start) continue;
        final at = Offset(0, up ? -stop : start);
        final size = Size(c.crossAxisExtent, stop - start);
        final old = stale[first]?.layer;
        if (old != null &&
            old.size == size &&
            old.offset == at &&
            old.up == up &&
            listEquals(parts, old.children)) {
          blocks[first] = stale.remove(first)!;
          context.addLayer(old);
          continue;
        }
        final block = _RowGroup(parts, up, size, at, ratio, pos);
        blocks[first] = LayerHandle<_RowGroup>(block);
        context.pushLayer(
          block,
          (p, _) {
            for (final box in parts) {
              final y = childScrollOffset(box)!;
              p.paintChild(
                box,
                Offset(0, up ? stop - y - paintExtentOf(box) : y - start),
              );
            }
          },
          Offset.zero,
          childPaintBounds: Offset.zero & size,
        );
      }
    }, Offset.zero);
    for (final handle in stale.values) {
      handle.layer = null;
    }
  }

  void _clear() {
    for (final handle in blocks.values) {
      handle.layer = null;
    }
    blocks.clear();
    kept.layer = null;
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }
}
