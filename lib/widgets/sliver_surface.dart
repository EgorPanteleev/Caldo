import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/effects.dart';
import 'surface_box.dart';
import 'scroll_glass.dart';

/// Paints a surface behind a lazy sliver. Its box follows the sliver's
/// scroll extent so its corners move with the content.
class SliverSurface extends StatelessWidget {
  final Surface surface;
  final Color? colour;
  final BorderRadius radius;

  /// Only disjoint backgrounds on the same opaque ground may share a copy.
  /// Descendant cards and controls must sample the finished panel instead.
  final BackdropKey? backgroundCopy;
  final Widget sliver;

  const SliverSurface({
    super.key,
    required this.surface,
    this.colour,
    this.backgroundCopy,
    required this.radius,
    required this.sliver,
  });

  @override
  Widget build(BuildContext context) => _SliverBackground(
    panel: ScrollGlass.of(context) == null
        ? null
        : (
            SurfaceBox.fillWithoutNoise(
              SurfaceBox.drawnOf(context, surface, colour: colour),
            ),
            radius,
          ),
    background: Builder(
      builder: (context) {
        final background = SurfaceBox(
          surface: surface,
          colour: colour,
          radius: radius,
          opaqueBackdrop: backgroundCopy != null,
          grainBounds: () => context
              .findAncestorRenderObjectOfType<_RenderSliverSurface>()!
              .visibleBackground,
          child: const SizedBox.expand(),
        );
        return backgroundCopy == null
            ? background
            : BackdropGroup(backdropKey: backgroundCopy, child: background);
      },
    ),
    sliver: sliver,
  );
}

class _SliverBackground
    extends SlottedMultiChildRenderObjectWidget<_Slot, RenderObject> {
  final Widget background;
  final Widget sliver;

  final (Color, BorderRadius)? panel;
  const _SliverBackground({
    required this.background,
    required this.sliver,
    required this.panel,
  });

  @override
  Iterable<_Slot> get slots => _Slot.values;

  @override
  Widget childForSlot(_Slot slot) => switch (slot) {
    _Slot.background => background,
    _Slot.content => sliver,
  };

  @override
  _RenderSliverSurface createRenderObject(BuildContext context) =>
      _RenderSliverSurface()..panel = panel;

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSliverSurface renderObject,
  ) {
    renderObject.panel = panel;
  }
}

enum _Slot { background, content }

class _RenderSliverSurface extends RenderSliver
    with SlottedContainerRenderObjectMixin<_Slot, RenderObject> {
  (Color, BorderRadius)? _panel;
  set panel((Color, BorderRadius)? value) {
    if (value == _panel) return;
    _panel = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _panel != null;

  RenderBox get _background => childForSlot(_Slot.background)! as RenderBox;
  RenderSliver get _content => childForSlot(_Slot.content)! as RenderSliver;

  @override
  void setupParentData(RenderObject child) {
    child.parentData = SliverPhysicalParentData();
  }

  @override
  void performLayout() {
    _content.layout(constraints, parentUsesSize: true);
    final layout = _content.geometry!;
    geometry = layout;
    final extent = layout.scrollExtent.isFinite
        ? layout.scrollExtent
        : constraints.scrollOffset + layout.paintExtent;
    _background.layout(
      constraints.asBoxConstraints(minExtent: extent, maxExtent: extent),
    );
    final before = -constraints.scrollOffset;
    final after = layout.paintExtent + constraints.scrollOffset - extent;
    final direction = applyGrowthDirectionToAxisDirection(
      constraints.axisDirection,
      constraints.growthDirection,
    );
    final data = _background.parentData! as SliverPhysicalParentData;
    data.paintOffset = switch (direction) {
      AxisDirection.down => Offset(0, before),
      AxisDirection.up => Offset(0, after),
      AxisDirection.right => Offset(before, 0),
      AxisDirection.left => Offset(after, 0),
    };
  }

  /// The visible window in the background's own coordinates. Its box
  /// stays full size so the panel's corners and grain origin move together.
  Rect get visibleBackground {
    final data = _background.parentData! as SliverPhysicalParentData;
    return paintBounds.shift(-data.paintOffset);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!geometry!.visible) return;
    final data = _background.parentData! as SliverPhysicalParentData;
    context.paintChild(_background, offset + data.paintOffset);
    final panel = _panel;
    if (panel == null) {
      layer = null;
      context.paintChild(_content, offset);
      return;
    }
    // Cancel the sliver's scroll translation inside the layer. The rows
    // retain their offsets and engine layers, including during reorder.
    final bounds =
        Offset(offset.dx, constraints.precedingScrollExtent) & _background.size;
    final shape = panel.$2.toRRect(bounds);
    var shift = layer as GlassPanelLayer?;
    if (shift == null || shift.colour != panel.$1 || shift.shape != shape) {
      layer = shift = GlassPanelLayer(panel.$1, shape);
    }
    shift.offset = offset + data.paintOffset;
    context.pushLayer(shift, _paintContent, -data.paintOffset);
  }

  void _paintContent(PaintingContext context, Offset offset) {
    context.paintChild(_content, offset);
  }

  @override
  double childMainAxisPosition(RenderObject child) =>
      child == _background ? -constraints.scrollOffset : 0;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    (child.parentData! as SliverPhysicalParentData).applyPaintTransform(
      transform,
    );
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) =>
      _content.geometry!.hitTestExtent > 0 &&
      _content.hitTest(
        result,
        mainAxisPosition: mainAxisPosition,
        crossAxisPosition: crossAxisPosition,
      );

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    visitor(_content);
  }
}
