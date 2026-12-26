import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'surface_box.dart';
import 'scroll_glass.dart';

/// Single scrolling surface used only by integration_test/scroll_probe.dart.
/// Never share samples between screens. The production renderer keeps its
/// live backdrop for overlapping cards, media, animations and custom effects.
abstract final class ProbeRows {
  static bool enabled = false;

  static int captures = 0, layouts = 0, groups = 0;
  static int blockSize = 3;
  static String get stats =>
      'captures=$captures strips=${strips.misses} layouts=$layouts groups=$groups';
  static void clearStats() {
    captures = strips.misses = layouts = groups = 0;
  }

  static void begin({int rowsPerImage = 3}) {
    assert(rowsPerImage > 0);
    blockSize = rowsPerImage;
    reset();
    enabled = true;
  }

  static void end() {
    reset();
    enabled = false;
  }

  static final strips = GlassStrips();
  static void reset() => strips.reset();
  static Map<(int, int), ui.Image> get tiles => strips.tiles;
}

// Each group contributes one full-resolution picture to the list and the
// same pixels to every blur intersecting it. Flutter revisits this layer on
// child paint changes, even when the scroll offset stays still.
class _RowGroup extends ContainerLayer implements GlassPixels {
  final List<RenderBox> children;
  final bool up;
  @override
  final Size size;
  final Offset offset;
  final double ratio;
  final ScrollPosition pos;
  @override
  ui.Image? image;
  @override
  ui.Picture? get picture => null;
  @override
  late Size source;
  @override
  double? top;
  _RowGroup(
    this.children,
    this.up,
    this.size,
    this.offset,
    this.ratio,
    this.pos,
  );

  void invalidate() => ProbeRows.strips.invalidate(this);

  @override
  void addToScene(ui.SceneBuilder builder) {
    ProbeRows.strips.pos = pos;
    image?.dispose();
    invalidate();
    final box = up ? children.last : children.first;
    top = box.localToGlobal(Offset.zero).dy + ProbeRows.strips.scroll;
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
    ProbeRows.strips.rows.add(this);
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
    ProbeRows.strips.rows.remove(this);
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
    final active = builder.pushClipRect(clip, clipBehavior: Clip.hardEdge);
    ProbeRows.strips.place(
      builder,
      clip,
      at,
      data.sigma,
      data.ground,
      data.width,
    );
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
