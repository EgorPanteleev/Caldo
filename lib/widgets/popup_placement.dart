import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter/rendering.dart' show BoxConstraints;

/// Geometry shared by the popup routes. Each caller supplies the current
/// viewport and the opening progress it gets from its own animation.
abstract final class PopupPlacement {
  static const _edge = 8.0;

  static BoxConstraints messageMenuConstraints(
    BoxConstraints constraints,
    EdgeInsets insets,
  ) {
    final room = constraints.deflate(insets + const EdgeInsets.all(_edge));
    return BoxConstraints.tightFor(
      width: math.min(216, room.maxWidth),
    ).copyWith(maxHeight: room.maxHeight, minHeight: 0);
  }

  static Offset messageMenu({
    required Size size,
    required Size child,
    required Rect anchor,
    required EdgeInsets insets,
    required double progress,
    required bool alignRight,
  }) {
    final margins = insets + const EdgeInsets.all(_edge);
    final right = math.max(
      margins.left,
      size.width - margins.right - child.width,
    );
    final bottom = math.max(
      margins.top,
      size.height - margins.bottom - child.height,
    );
    final below = anchor.bottom + 6;
    final above = anchor.top - 6 - child.height;
    final opensBelow = below <= bottom || above < margins.top;
    final y =
        (opensBelow ? below : above) + (opensBelow ? -8 : 8) * (1 - progress);
    return Offset(
      (alignRight ? anchor.right - child.width : anchor.left).clamp(
        margins.left,
        right,
      ),
      y.clamp(margins.top, bottom),
    );
  }

  /// Put reactions above the bubble and actions below it. Near an edge,
  /// keep the two panels together on the side with room.
  static ({Offset actions, Offset? strip}) messagePanels({
    required Size size,
    required Size actions,
    required Size? strip,
    required Rect anchor,
    required EdgeInsets insets,
    required double progress,
    required bool alignRight,
  }) {
    Offset place(Size child) => messageMenu(
      size: size,
      child: child,
      anchor: anchor,
      insets: insets,
      progress: progress,
      alignRight: alignRight,
    );
    if (strip == null) return (actions: place(actions), strip: null);
    final extent = strip.height + 6;
    if (anchor.top - extent >= insets.top + _edge &&
        anchor.bottom + 6 + actions.height <=
            size.height - insets.bottom - _edge) {
      final below = place(actions);
      return (
        actions: below,
        strip: Offset(below.dx, anchor.top - extent + 8 * (1 - progress)),
      );
    }
    final start = place(Size(actions.width, actions.height + extent));
    return (actions: start.translate(0, extent), strip: start);
  }

  /// The fitted island popup, including its maximum scrollable height.
  static Rect islandPopup({
    required Size size,
    required Rect anchor,
    required EdgeInsets safe,
  }) {
    final bottom = safe.bottom + 8;
    final available = math.max(0.0, size.height - safe.top - bottom);
    // Keep enough room to scroll if the window was shortened.
    final top = anchor.top
        .clamp(safe.top, safe.top + math.max(0.0, available - 96))
        .toDouble();
    final availableWidth = math.max(0.0, size.width - safe.horizontal - 16);
    final width = math.min(anchor.width, availableWidth);
    final minLeft = safe.left + 8;
    // Fit the popup before positioning it in case the anchor has moved
    // off-screen while the window was resized.
    final left = anchor.left
        .clamp(minLeft, minLeft + (availableWidth - width))
        .toDouble();
    return Rect.fromLTWH(
      left,
      top,
      width,
      math.max(0.0, size.height - top - bottom),
    );
  }

  static BoxConstraints cornerMenuConstraints(
    BoxConstraints constraints,
    EdgeInsets padding,
  ) => BoxConstraints.loose(
    (padding + const EdgeInsets.all(_edge)).deflateSize(constraints.biggest),
  );

  static Offset cornerMenu({
    required Size size,
    required Size child,
    required Rect anchor,
    required EdgeInsets padding,
    required double progress,
  }) {
    final left = padding.left + _edge;
    // Only clear of the status bar: a head's islands stand closer to it
    // than the sides' margin.
    final top = padding.top;
    final x = (anchor.right - child.width).clamp(
      left,
      math.max(left, size.width - padding.right - _edge - child.width),
    );
    final y = anchor.top.clamp(
      top,
      math.max(top, size.height - padding.bottom - _edge - child.height),
    );
    return Offset.lerp(
      Offset(anchor.right - child.width, anchor.top),
      Offset(x.toDouble(), y.toDouble()),
      progress,
    )!;
  }
}
