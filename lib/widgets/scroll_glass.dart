import 'dart:developer' show Timeline;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import 'surface_box.dart';

/// Enabled only by the standalone scroll benchmark. Submission time covers
/// synchronous UI work, not the later raster or GPU work.
class GlassProfile {
  static GlassProfile? current;
  int activations = 0,
      captures = 0,
      pictures = 0,
      pixels = 0,
      submitUs = 0,
      strips = 0,
      samples = 0;
  @override
  String toString() =>
      'activations=$activations captures=$captures pictures=$pictures pixels=$pixels submitUs=$submitUs strips=$strips samples=$samples';
}

/// The body of one phone page supplies its own controls. Backdrops on
/// adjacent pages and nested routes must never sample this page's image.
class ScrollGlass extends StatefulWidget {
  final bool enabled;
  final Widget child;
  const ScrollGlass({super.key, required this.enabled, required this.child});

  // Opaque control fills discard the backdrop in SurfaceBox.
  static bool needsPixels(BuildContext context, Surface surface) {
    final drawn = SurfaceBox.drawnOf(context, surface);
    return drawn.glass && drawn.colour.a < 1;
  }

  // Inactive tabs stay mounted. Do not retain their rows for another tab.
  static Widget page({required bool visible, required Widget child}) => Builder(
    builder: (context) =>
        _Scope(source: visible ? of(context) : null, child: child),
  );

  static bool canSampleDays(BuildContext context, {required bool calendar}) {
    // A translucent panel with its own filters needs the real backdrop.
    final panel = SurfaceBox.drawnOf(context, Surface.panel);
    if (panel.effects.any(
      (e) => e.kind != EffectKind.noise && e.kind != EffectKind.color,
    )) {
      return false;
    }
    bool usable(Surface surface) {
      final drawn = SurfaceBox.drawnOf(context, surface);
      if (!drawn.glass || drawn.colour.a == 1) return false;
      final plan = EffectComposition.glassLayers(
        drawn.effects,
        drawn.colour,
        opaqueBackdrop: true,
      );
      return EffectComposition.plainBlur(plan.run) &&
          plan.run.single.number('radius') >= 6;
    }

    return usable(Surface.bar) ||
        !calendar && (usable(Surface.head) || usable(Surface.islands));
  }

  static GlassSource? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Scope>()?.source;

  @override
  State<ScrollGlass> createState() => _ScrollGlassState();
}

class _ScrollGlassState extends State<ScrollGlass> {
  final source = GlassSource();
  bool _active = false;

  @override
  Widget build(BuildContext context) {
    final active =
        widget.enabled &&
        defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.devicePixelRatioOf(context) >= 2 &&
        MediaQuery.sizeOf(context).shortestSide < 600 &&
        MediaQuery.sizeOf(context).height > 500 &&
        MediaQuery.paddingOf(context).horizontal == 0 &&
        SurfaceBox.drawnOf(context, Surface.ground).effects.every(
          (e) => e.kind == EffectKind.noise || e.kind == EffectKind.color,
        );
    if (active && !_active) GlassProfile.current?.activations++;
    _active = active;
    return _Scope(source: active ? source : null, child: widget.child);
  }
}

class _Scope extends InheritedWidget {
  final GlassSource? source;
  const _Scope({required this.source, required super.child});
  @override
  bool updateShouldNotify(_Scope old) => source != old.source;
}

class GlassSource {
  _BodyLayer? _body;
  final _rows = <_RowLayer>{};
}

class GlassBody extends SingleChildRenderObjectWidget {
  // A contained placeholder leaves only the ground behind the controls.
  final bool onGround;
  // Calendar's pager includes the day heading above the scrolling list.
  final bool dayPager;
  const GlassBody({
    super.key,
    this.onGround = false,
    this.dayPager = false,
    required super.child,
  });
  @override
  RenderObject createRenderObject(BuildContext context) => _Body(
    ScrollGlass.of(context),
    SurfaceBox.groundColourOf(context),
    onGround,
    dayPager,
  );
  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final box = renderObject as _Body;
    final source = ScrollGlass.of(context);
    final ground = SurfaceBox.groundColourOf(context);
    if (box.source == source &&
        box.ground == ground &&
        box.dayPager == dayPager &&
        box.onGround == onGround) {
      return;
    }
    box.onGround = onGround;
    box.dayPager = dayPager;
    box.source = source;
    box.ground = ground;
    box.markNeedsCompositingBitsUpdate();
    box.markNeedsPaint();
  }
}

class _Body extends RenderProxyBox {
  GlassSource? source;
  Color ground;
  bool onGround;
  bool dayPager;
  _Body(this.source, this.ground, this.onGround, this.dayPager);
  @override
  bool get alwaysNeedsCompositing => source != null;
  @override
  void paint(PaintingContext context, Offset offset) {
    final source = this.source;
    if (source == null || size.isEmpty) {
      layer = null;
      return super.paint(context, offset);
    }
    // A pull at a scroll limit repaints the edge indicator every frame.
    // Keep the strips while the rows underneath it are unchanged.
    final previous = layer as _BodyLayer?;
    if (previous == null ||
        previous.source != source ||
        previous.offset != offset ||
        previous.width != size.width ||
        previous.ground != ground) {
      layer = _BodyLayer(this, source, offset, ground);
    }
    context.pushLayer(
      layer!,
      super.paint,
      Offset.zero,
      childPaintBounds: Offset.zero & size,
    );
  }
}

// Reconcile after painting the viewport, before any overlay reads it.
// Row boundaries can stay retained while their position or neighbours change.
class _BodyLayer extends ContainerLayer {
  final _Body box;
  final GlassSource source;
  final Offset offset;
  final Color ground;
  final double width;
  _BodyLayer(this.box, this.source, this.offset, this.ground)
    : width = box.size.width;
  final strips = GlassStrips();
  bool ready = false;
  @override
  void addToScene(ui.SceneBuilder builder) {
    source._body = this;
    engineLayer = builder.pushOffset(offset.dx, offset.dy);
    addChildrenToScene(builder);
    builder.pop();
    ready = true;
    var visible = 0;
    Set<GlassPanelLayer>? panels;
    for (final row in source._rows) {
      if (!row.available) {
        if (row.attached && row.box.attached) ready = false;
        continue;
      }
      final pos = row.box.position;
      if (visible == 0) {
        strips._updateLimits(pos);
        strips.pos = pos;
        strips.inset = box.dayPager
            ? box.size.height - pos.viewportDimension
            : 0;
      } else if (strips.pos != pos) {
        // Adjacent Calendar pages can both be visible during a swipe.
        ready = false;
      }
      visible++;
      final at = row.originIn(this);
      final top = at.dy + strips.scroll;
      final panel = row.panel;
      if (panel != null) {
        (panels ??= {}).add(panel);
      }
      final left = panel?.shape.left ?? 0;
      final expectedWidth = panel?.shape.width ?? width;
      if ((at.dx - left).abs() > 0.01 ||
          (row.size.width - expectedWidth).abs() > 0.01) {
        ready = false;
      }
      if (strips.rows.add(row) || (row.top! - top).abs() > 0.01) {
        strips.invalidate(row);
        row.top = top;
        strips.invalidate(row);
      }
    }
    if (panels != null || strips._panels.isNotEmpty) {
      strips._updatePanels(panels ?? const {});
    }
    if (visible == 0 && !box.onGround) ready = false;
    // Most frames move exactly the same rows. Only scan for departures
    // when the retained set contains more than we just visited.
    if (visible != strips.rows.length) {
      strips.rows.removeWhere((row) {
        if (row is _RowLayer && row.available) return false;
        strips.invalidate(row);
        return true;
      });
    }
  }

  @override
  void dispose() {
    if (source._body == this) source._body = null;
    strips.reset();
    super.dispose();
  }
}

/// Move the day as one layer while Flutter still handles its reorderable
/// slivers. The blur needs only the rounded fill beneath their ink. Like
/// the ground, its fine grain averages away under the Gaussian.
class GlassPanelLayer extends OffsetLayer {
  final Color colour;
  final RRect shape;
  GlassPanelLayer(this.colour, this.shape);
}

/// Keep the same sliver and scroll position when a tab slides into view.
class GlassList extends ListView {
  GlassList.builder({
    super.key,
    required super.itemBuilder,
    super.controller,
    super.padding,
    super.itemCount,
    super.findChildIndexCallback,
    super.cacheExtent,
  }) : super.builder();

  @override
  Widget buildChildLayout(BuildContext context) =>
      GlassSliver(delegate: childrenDelegate);
}

class GlassSliver extends SliverList {
  const GlassSliver({super.key, required super.delegate});
  GlassSliver.builder({
    super.key,
    required super.itemBuilder,
    super.itemCount,
    super.findChildIndexCallback,
  }) : super.builder();

  // Cover one strip plus its Gaussian margin before it enters the viewport.
  static double? extentOf(BuildContext context) =>
      ScrollGlass.of(context) == null ? null : GlassStrips.step + 120;

  @override
  RenderSliverList createRenderObject(BuildContext context) => _ListRows(
    ScrollGlass.of(context) != null,
    childManager: context as SliverMultiBoxAdaptorElement,
  );

  @override
  void updateRenderObject(BuildContext context, RenderSliverList renderObject) {
    super.updateRenderObject(context, renderObject);
    final list = renderObject as _ListRows;
    final active = ScrollGlass.of(context) != null;
    if (list.active == active) return;
    list.active = active;
    list.markNeedsCompositingBitsUpdate();
    list.markNeedsPaint();
  }
}

class _ListRows extends RenderSliverList {
  bool active;
  _ListRows(this.active, {required super.childManager});

  // Keep the row boundaries in content coordinates. Only the enclosing
  // layer moves on scroll, so unchanged rows can retain their engine layers.
  @override
  bool get alwaysNeedsCompositing => active;

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = constraints;
    if (!active || c.axisDirection != AxisDirection.down) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final shift = layer as OffsetLayer? ?? OffsetLayer();
    layer = shift;
    shift.offset = offset.translate(
      0,
      c.growthDirection == GrowthDirection.reverse
          ? geometry!.paintExtent + c.scrollOffset
          : -c.scrollOffset,
    );
    context.pushLayer(shift, _paintRows, Offset.zero);
  }

  void _paintRows(PaintingContext context, Offset offset) {
    final c = constraints;
    final up = c.growthDirection == GrowthDirection.reverse;
    // Glass also reads the neighbours in the viewport's layout cache.
    final start = c.scrollOffset + c.cacheOrigin;
    final end = start + c.remainingCacheExtent;
    for (var row = firstChild; row != null; row = childAfter(row)) {
      final y = childScrollOffset(row)!;
      final bottom = y + paintExtentOf(row);
      if (y < end && bottom > start) {
        context.paintChild(
          row,
          Offset(childCrossAxisPosition(row), up ? -bottom : y),
        );
      }
    }
  }
}

class GlassRow extends SingleChildRenderObjectWidget {
  // Simple list rows are cheap to replay. Dense transcript text benefits
  // from sharing the finished pixels with the viewport.
  final bool replay;
  const GlassRow({super.key, this.replay = false, required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => _RowBox(
    ScrollGlass.of(context),
    Scrollable.of(context).position,
    MediaQuery.devicePixelRatioOf(context),
    replay,
  );
  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final box = renderObject as _RowBox;
    final source = ScrollGlass.of(context);
    final position = Scrollable.of(context).position;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (replay == box.replay &&
        source == box.source &&
        ratio == box.ratio &&
        position == box.position) {
      return;
    }
    box.source = source;
    box.position = position;
    box.replay = replay;
    box.ratio = ratio;
    box.markNeedsCompositingBitsUpdate();
    box.markNeedsPaint();
  }
}

class _RowBox extends RenderProxyBox {
  GlassSource? source;
  ScrollPosition position;
  double ratio;
  bool replay;
  _RowBox(this.source, this.position, this.ratio, this.replay);
  @override
  bool get alwaysNeedsCompositing => source != null;
  @override
  void paint(PaintingContext context, Offset offset) {
    final source = this.source;
    if (source == null || size.isEmpty) return super.paint(context, offset);
    context.pushLayer(
      _RowLayer(source, this, offset),
      super.paint,
      Offset.zero,
      childPaintBounds: Offset.zero & size,
    );
  }
}

abstract interface class GlassPixels {
  ui.Image? get image;
  ui.Picture? get picture;
  double? get top;
  Size get size;
  Size get source;
  bool get attached;
}

// Keep the sliver's own repaint boundary. Only a new or repainted row
// reaches addToScene. Most Agents rows already have a single display
// list. Replay it directly into a strip without an intermediate texture.
// Composite rows need their child layers flattened together first.
class _RowLayer extends ContainerLayer implements GlassPixels {
  // Borrow the layer's picture only while attached. Flutter owns it and
  // schedules addToScene on any change to the layer or its contents.
  @override
  ui.Picture? picture;
  final GlassSource page;
  final _RowBox box;
  final Offset offset;
  @override
  final Size size;
  @override
  final Size source;
  @override
  ui.Image? image;
  @override
  double? top;
  _RowLayer(this.page, this.box, this.offset)
    : size = box.size,
      source = box.size * box.ratio;

  bool get available =>
      attached && box.attached && (image != null || picture != null);

  GlassPanelLayer? panel;

  // Walk the painted translations directly. A transformed row (for example
  // during a transition) still needs Flutter's full transform calculation.
  Offset originIn(_BodyLayer body) {
    panel = null;
    var x = offset.dx;
    var y = offset.dy;
    for (var layer = parent; layer != null; layer = layer.parent) {
      if (layer is GlassPanelLayer) panel = layer;
      if (layer == body) return Offset(x, y);
      if (layer is TransformLayer ||
          layer is FollowerLayer ||
          layer is LeaderLayer) {
        break;
      }
      if (layer is OffsetLayer) {
        x += layer.offset.dx;
        y += layer.offset.dy;
      }
    }
    return box.localToGlobal(Offset.zero, ancestor: body.box);
  }

  // A backdrop needs the layers below this row. Textures and platform
  // views can change without a Flutter paint invalidation.
  static bool _canCapture(ContainerLayer root) {
    for (
      Layer? layer = root.firstChild;
      layer != null;
      layer = layer.nextSibling
    ) {
      if (layer is BackdropFilterLayer ||
          layer is TextureLayer ||
          layer is PlatformViewLayer) {
        return false;
      }
      if (layer is ContainerLayer && !_canCapture(layer)) return false;
    }
    return true;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    page._rows.add(this);
    page._body?.strips.invalidate(this);
    image?.dispose();
    image = null;
    engineLayer = builder.pushOffset(offset.dx, offset.dy);
    picture = null;
    final only = firstChild;
    final flat = only is PictureLayer && only == lastChild
        ? only.picture
        : null;
    // A picture needs no texture, even for the full 24-hour timeline.
    if (box.replay && flat != null) {
      picture = flat;
      GlassProfile.current?.pictures++;
      addChildrenToScene(builder);
    } else if (source.height > 4096 ||
        source.width > 4096 ||
        !_canCapture(this)) {
      addChildrenToScene(builder);
    } else {
      final profile = GlassProfile.current;
      final start = profile == null ? 0 : Timeline.now;
      // Submit even a single picture through addChildrenToScene so
      // Flutter clears its paint flag and retains it on the next scroll.
      final src = ui.SceneBuilder();
      final transform = src.pushTransform(
        Matrix4.diagonal3Values(box.ratio, box.ratio, 1).storage,
      );
      addChildrenToScene(src);
      src.pop();
      final scene = src.build();
      final img = scene.toImageSync(source.width.ceil(), source.height.ceil());
      scene.dispose();
      transform.dispose();
      if (profile != null) {
        profile.captures++;
        profile.pixels += img.width * img.height;
        profile.submitUs += Timeline.now - start;
      }
      image = img;
      final rec = ui.PictureRecorder();
      Canvas(rec).drawImageRect(
        img,
        Offset.zero & source,
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.low,
      );
      final pic = rec.endRecording();
      builder.addPicture(Offset.zero, pic);
      pic.dispose();
    }
    builder.pop();
  }

  @override
  void dispose() {
    page._rows.remove(this);
    page._body?.strips.invalidate(this);
    image?.dispose();
    super.dispose();
  }
}

class GlassSample extends SingleChildRenderObjectWidget {
  final GlassSource source;
  final double sigma;
  final ui.ImageFilter filter;
  const GlassSample({
    super.key,
    required this.source,
    required this.sigma,
    required this.filter,
    required super.child,
  });
  @override
  RenderObject createRenderObject(BuildContext context) => _Sample(this);
  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final r = renderObject as _Sample;
    r.data = this;
    r.markNeedsPaint();
  }
}

class _Sample extends RenderProxyBox {
  GlassSample data;
  _Sample(this.data);
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void paint(PaintingContext context, Offset offset) {
    context.addLayer(
      GlassLayer(data.source, this, offset, data.sigma, [data.filter]),
    );
    super.paint(context, offset);
  }
}

class GlassLayer extends Layer {
  final GlassSource source;
  final RenderBox target;
  final Offset offset;
  final double sigma;
  final List<ui.ImageFilter> fallback;
  final Effect? effect;
  final List<Rect>? bounds;
  final double ratio;
  GlassLayer(
    this.source,
    this.target,
    this.offset,
    this.sigma,
    this.fallback, {
    this.effect,
    this.bounds,
    this.ratio = 1,
  });

  bool sampled = false;
  bool get lens => effect != null;

  // The target may be retained while its source scrolls behind it.
  @override
  bool get alwaysNeedsAddToScene => true;
  @override
  void addToScene(ui.SceneBuilder builder) {
    final body = source._body;
    final clip = offset & target.size;
    final clipped = builder.pushClipRect(clip, clipBehavior: Clip.hardEdge);
    final at = body != null && body.attached && body.box.attached && body.ready
        ? MatrixUtils.transformPoint(
            target.getTransformTo(body.box),
            Offset.zero,
          )
        : null;
    // The grid can cover either control as the month expands. Only
    // sample when the complete blur falls inside the scrolling day.
    if (body != null &&
        at != null &&
        (!body.box.dayPager || at.dy >= body.strips.inset + 3 * sigma)) {
      GlassProfile.current?.samples++;
      sampled = true;
      final strips = body.strips;
      final width = body.box.size.width;
      if (effect == null) {
        strips.place(builder, clip, at, sigma.round(), body.ground, width);
      } else {
        final rec = ui.PictureRecorder();
        strips.draw(
          Canvas(rec),
          offset,
          at,
          Offset.zero & target.size,
          body.ground,
          width,
          sigma.round(),
          lens: effect,
          bounds: [for (final b in bounds!) b.shift(at * ratio)],
          ratio: ratio,
        );
        final picture = rec.endRecording();
        builder.addPicture(Offset.zero, picture);
        picture.dispose();
      }
    } else {
      sampled = false;
      for (final filter in fallback) {
        final layer = builder.pushBackdropFilter(filter);
        builder.pop();
        layer.dispose();
      }
    }
    builder.pop();
    clipped.dispose();
  }
}

class GlassStrips {
  // At most twelve strips, shared only at the same blur radius. The keyed
  // offset is in content coordinates, so a scroll can move an existing strip.

  final rows = <GlassPixels>{};

  Set<GlassPanelLayer> _panels = const {};
  void _updatePanels(Set<GlassPanelLayer> panels) {
    for (final panel in _panels) {
      if (!panels.contains(panel)) {
        _invalidate(panel.shape.top, panel.shape.bottom);
      }
    }
    for (final panel in panels) {
      if (!_panels.contains(panel)) {
        _invalidate(panel.shape.top, panel.shape.bottom);
      }
    }
    _panels = panels;
  }

  final drawings = Expando<ui.Picture>();
  final tiles = <(int, int), ui.Image>{};
  ScrollPosition? pos;
  double inset = 0;
  double get scroll => pos?.hasPixels == true ? pos!.pixels - inset : 0;

  // Mirror the ends of the scrollable content, keeping each strip fixed
  // as the viewport moves. A resize or edit can move either end.
  double _first = double.negativeInfinity, _last = double.infinity;
  void _updateLimits(ScrollPosition position) {
    final first = position.minScrollExtent;
    final last = position.maxScrollExtent + position.viewportDimension;
    if (_first != first) {
      _invalidate(math.min(first, _first), math.max(first, _first));
      _first = first;
    }
    if (_last != last) {
      _invalidate(math.min(last, _last), math.max(last, _last));
      _last = last;
    }
  }

  int misses = 0;
  void reset() {
    pos = null;
    for (final i in tiles.values) {
      drawings[i]?.dispose();
      i.dispose();
    }
    tiles.clear();
    rows.clear();
    _panels = const {};
  }

  // At the test phone's density one input sample spans about 5.6 pixels.
  static const step = 288.0, scale = 0.5;

  // Impeller can cull replayed strokes outside the output image even
  // inside a larger blur layer. Keep three sigma in the image itself,
  // plus the lens reach, aligned to whole texture pixels.
  static double _overlap(int sigma) => 12 + (3 * sigma * scale).ceil() / scale;

  ui.Image tile(int sig, int start, Color ground, double width) {
    final key = (sig, start);
    final old = tiles[key];
    if (old != null) return old;
    GlassProfile.current?.strips++;
    misses++;
    final overlap = _overlap(sig);
    final height = step + 2 * overlap;
    final y = start * step - overlap;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.scale(scale);
    c.translate(0, -y);
    // Give the Gaussian neighbouring rows across joins, but mirror the
    // real edges like the live backdrop instead of blurring in the ground.
    final bounds = Rect.fromLTRB(
      0,
      math.max(y, _first),
      width,
      math.min(y + height, _last),
    );
    c.saveLayer(
      bounds,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sig.toDouble(),
          sigmaY: sig.toDouble(),
          tileMode: TileMode.mirror,
        ),
    );
    c.clipRect(bounds, doAntiAlias: false);
    c.drawColor(ground, BlendMode.src);
    // A single bilinear sample can miss entire strokes at this reduction.
    final paint = Paint()..filterQuality = FilterQuality.medium;
    for (final panel in _panels) {
      if (panel.shape.top < bounds.bottom && panel.shape.bottom > bounds.top) {
        c.drawRRect(panel.shape, Paint()..color = panel.colour);
      }
    }
    for (final row in rows) {
      if (!row.attached) continue;
      final top = row.top!;
      final left = row is _RowLayer ? row.panel?.shape.left ?? 0.0 : 0.0;
      final rect = Rect.fromLTWH(left, top, row.size.width, row.size.height);
      if (rect.top < bounds.bottom && rect.bottom > bounds.top) {
        if (row.picture case final picture?) {
          c.save();
          c.translate(left, top);
          c.drawPicture(picture);
          c.restore();
        } else if (row.image case final image?) {
          c.drawImageRect(image, Offset.zero & row.source, rect, paint);
        }
      }
    }
    c.restore();
    final pic = rec.endRecording();
    final image = pic.toImageSync(
      (width * scale).ceil(),
      (height * scale).ceil(),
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
      Rect.fromLTWH(0, overlap * scale, width * scale, step * scale),
      Rect.fromLTWH(0, 0, width, step),
      Paint()..filterQuality = FilterQuality.low,
    );
    drawings[image] = r.endRecording();
    return tiles[key] = image;
  }

  // Place the same recorded strips at the new scroll offset.
  void place(
    ui.SceneBuilder builder,
    Rect clip,
    Offset at,
    int sigma,
    Color ground,
    double width,
  ) {
    final top = at.dy + scroll;
    for (var k = (top / step).floor(); k * step < top + clip.height; k++) {
      final image = tile(sigma, k, ground, width);
      builder.addPicture(
        Offset(clip.left - at.dx, clip.top + k * step - top),
        drawings[image]!,
      );
    }
  }

  void draw(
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
    final overlap = _overlap(sigma);
    final height = step + 2 * overlap;
    canvas.save();
    canvas.translate(at.dx - screen.dx, at.dy - screen.dy - scroll);
    for (var k = (top / step).floor(); k * step < bottom; k++) {
      final image = tile(sigma, k, ground, width);
      final dest = Rect.fromLTWH(0, k * step, width, step);
      if (lens != null) {
        final off = Offset(0, (k * step - scroll - overlap) * ratio);
        final rects = bounds!.map((r) => r.shift(-off)).toList();
        final shader = Effects.sampledLens(
          lens,
          ratio,
          rects,
          image,
          width * ratio,
          height * ratio,
        );
        canvas.save();
        canvas.clipRect(dest, doAntiAlias: false);
        canvas.translate(0, k * step - overlap);
        canvas.scale(1 / ratio);
        canvas.drawRect(
          Offset.zero & Size(width * ratio, height * ratio),
          Paint()..shader = shader,
        );
        canvas.restore();
        shader.dispose();
      } else {
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, overlap * scale, width * scale, step * scale),
          dest,
          Paint()..filterQuality = FilterQuality.low,
        );
      }
    }
    canvas.restore();
  }

  void invalidate(GlassPixels row) {
    final y = row.top;
    if (y == null) return;
    _invalidate(y, y + row.size.height);
  }

  void _invalidate(double y, double bottom) {
    tiles.removeWhere((key, image) {
      final base = key.$2 * step;
      final pad = _overlap(key.$1);
      if (y < base + step + pad && bottom > base - pad) {
        drawings[image]?.dispose();
        image.dispose();
        return true;
      }
      return false;
    });
  }
}
