import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../theme/effects.dart';
import 'surface_box.dart';

/// Single scrolling surface used only by integration_test/scroll_probe.dart.
/// Never share samples between screens. The production renderer keeps its
/// live backdrop for overlapping cards, media, animations and custom effects.
abstract final class ProbeRows {
  static bool enabled = false;

  static void begin() {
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

  static final rows = <_PaintRow>{};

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
      final box = row.box;
      if (!box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy + scroll;
      final rect = Rect.fromLTWH(0, top, box.size.width, box.size.height);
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

Widget probeRow(Widget child) => ProbeRows.enabled ? _ProbeRow(child) : child;

class _ProbeRow extends SingleChildRenderObjectWidget {
  const _ProbeRow(Widget child) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => _RowBox(
    MediaQuery.devicePixelRatioOf(context),
    Scrollable.of(context).position,
  );
  @override
  void updateRenderObject(BuildContext context, _RowBox box) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final position = Scrollable.of(context).position;
    if (box.ratio == ratio && box.pos == position) return;
    box.ratio = ratio;
    box.pos = position;
    box.markNeedsPaint();
  }
}

class _RowBox extends RenderProxyBox {
  double ratio;
  ScrollPosition pos;
  _RowBox(this.ratio, this.pos);
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void paint(PaintingContext context, Offset offset) {
    final row = _PaintRow(this, offset);
    context.pushLayer(
      row,
      super.paint,
      Offset.zero,
      childPaintBounds: Offset.zero & size,
    );
  }
}

// Retained until a descendant repaints. Render the updated row once, then
// use its pixels at full resolution for the content and reduced for blur.
class _PaintRow extends ContainerLayer {
  final _RowBox box;
  final Offset offset;
  ui.Image? image;
  late Size source;
  double? top;
  _PaintRow(this.box, this.offset);
  void invalidate() {
    final y = top;
    if (y == null) return;
    ProbeRows.tiles.removeWhere((key, image) {
      final base = key.$2 * ProbeRows.step;
      final pad = key.$1 * 3;
      if (y < base + ProbeRows.step + pad &&
          y + source.height / box.ratio > base - pad) {
        ProbeRows.drawings[image]?.dispose();
        image.dispose();
        return true;
      }
      return false;
    });
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    final size = box.size;
    final ratio = box.ratio;
    ProbeRows.pos = box.pos;
    image?.dispose();
    invalidate();
    top = box.localToGlobal(Offset.zero).dy + ProbeRows.scroll;
    source = size * ratio;
    invalidate();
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
      ? _ProbeListRender(childManager: context as SliverMultiBoxAdaptorElement)
      : super.createRenderObject(context);
}

// Move a group of rows together until an edge approaches, or Flutter
// requests fresh layout. This test exercises both sliver growth directions.
class _ProbeListRender extends RenderSliverList {
  _ProbeListRender({required super.childManager});
  final kept = LayerHandle<OffsetLayer>();
  double? width;
  double? origin;
  double? span;
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void markNeedsLayout() {
    width = null;
    origin = null;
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
      if ((low == 0 || start > low + 710) &&
          end < high - 710 &&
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
    super.performLayout();
    width = c.crossAxisExtent;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = constraints;
    if (firstChild == null || c.axisDirection != AxisDirection.down) {
      super.paint(context, offset);
      return;
    }
    final up = c.growthDirection == GrowthDirection.reverse;
    final top = c.scrollOffset;
    final bottom = top + c.remainingPaintExtent;
    final dy = up ? geometry!.paintExtent + top : -top;
    final layer = kept.layer ??= OffsetLayer();
    layer.offset = offset + Offset(0, dy);
    if (origin != null &&
        span == c.remainingPaintExtent &&
        (origin! - top).abs() < 150) {
      context.addLayer(layer);
      return;
    }
    origin = top;
    span = c.remainingPaintExtent;
    context.pushLayer(layer, (context, _) {
      var child = firstChild;
      while (child != null) {
        final start = childScrollOffset(child)!;
        final stop = start + paintExtentOf(child);
        if (stop >= top - 170 && start <= bottom + 170) {
          context.paintChild(child, Offset(0, up ? -stop : start));
        }
        child = childAfter(child);
      }
    }, Offset.zero);
  }

  @override
  void dispose() {
    kept.layer = null;
    super.dispose();
  }
}
