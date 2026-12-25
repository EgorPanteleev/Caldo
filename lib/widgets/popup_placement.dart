import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter/rendering.dart' show BoxConstraints;

/// Geometry shared by the popup routes. Each caller supplies the current
/// viewport and the opening progress it gets from its own animation.
abstract final class PopupPlacement {
  static const _edge = 8.0;

  static const messageWidth = 216.0;
  static const reactionHeight = 64.0;
  static const reactionGap = 8.0;

  static BoxConstraints messageMenuConstraints(
    BoxConstraints constraints,
    EdgeInsets insets, {
    required bool reactions,
  }) {
    final room = constraints.deflate(insets + const EdgeInsets.all(_edge));
    return BoxConstraints.tightFor(
      width: math.min(reactions ? 256 : messageWidth, room.maxWidth),
    ).copyWith(maxHeight: room.maxHeight, minHeight: 0);
  }

  /// Centre the actions beside the tapped line. The wider reaction strip
  /// reaches towards the message and moves with the actions at either edge.
  static Offset messageMenu({
    required Size size,
    required Size child,
    required Rect anchor,
    required Offset tap,
    required EdgeInsets insets,
    required bool reactions,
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
    final width = math.min(messageWidth, child.width);
    final beside = alignRight
        ? anchor.left - 8 - width
        : anchor.right + 8 + width - child.width;
    // Minimise overlap on short messages. For longer ones, keep the menu
    // near the touched words when it cannot fit beside the bubble.
    final nearTap = alignRight
        ? tap.dx - 32 - width
        : tap.dx + 32 + width - child.width;
    final fits = beside >= margins.left && beside <= right;
    final x = fits || anchor.width <= width ? beside : nearTap;
    final strip = reactions ? reactionHeight + reactionGap : 0.0;
    final y = tap.dy - (child.height + strip) / 2;
    return Offset(x.clamp(margins.left, right), y.clamp(margins.top, bottom));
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
