import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter/rendering.dart' show BoxConstraints;

/// Geometry shared by the popup routes. Each caller supplies the current
/// viewport and the opening progress it gets from its own animation.
abstract final class PopupPlacement {
  static const _edge = 8.0;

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
