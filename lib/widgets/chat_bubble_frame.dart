import 'dart:math' show max, min;

import 'package:flutter/material.dart';

import '../presentation/transcript_layout.dart';

/// Cut the surface, including glass or a photo, and the menu's dim to the
/// same outline. Reserve the tail's width on every row so the words stay
/// still when another message arrives.
class ChatBubbleFrame extends StatelessWidget {
  static const tail = 6.0;
  static const gap = 2.0;
  static const _radius = 18.0;

  final BubbleGroup group;
  final bool right;
  // Straight edges let one expanded bubble span independently built rows.
  final bool continuesAbove;
  final bool continuesBelow;
  // While folding, the bottom curve can span several short rows.
  final GlobalKey? runEnd;
  final Color? rim;
  final Color? fill;
  final Widget child;

  const ChatBubbleFrame({
    super.key,
    this.group = const BubbleGroup(),
    required this.right,
    this.continuesAbove = false,
    this.continuesBelow = false,
    this.runEnd,
    this.rim,
    this.fill,
    required this.child,
  });

  static EdgeInsets inset(bool right) =>
      EdgeInsets.only(left: right ? 0 : tail, right: right ? tail : 0);

  bool _sameShape(ChatBubbleFrame old) =>
      runEnd == old.runEnd &&
      right == old.right &&
      continuesAbove == old.continuesAbove &&
      continuesBelow == old.continuesBelow &&
      group.first == old.group.first &&
      group.last == old.group.last;

  RRect _joined(Size size) {
    final tip = min(tail, size.width / 4);
    final rect = Rect.fromLTWH(
      right ? 0 : tip,
      0,
      size.width - tip,
      size.height,
    );
    final radius = min(_radius, rect.shortestSide / 2);
    final outer = Radius.circular(radius);
    final join = Radius.circular(min(5.0, radius));
    final top = group.first ? outer : join;
    return RRect.fromRectAndCorners(
      rect,
      topLeft: right ? outer : top,
      topRight: right ? top : outer,
      bottomLeft: right ? outer : join,
      bottomRight: right ? join : outer,
    );
  }

  Path outline(Size size, {double? bottom}) {
    if (fill != null && !group.last && bottom == null) {
      return Path()..addRRect(_joined(size));
    }
    final w = size.width;
    final h = bottom ?? size.height;
    final continuesBelow = this.continuesBelow && bottom == null;
    // Keep the full curve even when this row only paints its lowest slice.
    final height = continuesAbove ? max(h, 2 * _radius) : h;
    final tip = min(tail, w / 4);
    final edge = w - tip;
    final radius = min(_radius, min(height, edge) / 2);
    final join = min(5.0, radius);
    final top = group.first ? radius : join;
    final path = Path();
    if (continuesAbove) {
      path
        ..moveTo(0, h - height)
        ..lineTo(edge, h - height);
    } else {
      path
        ..moveTo(radius, 0)
        ..lineTo(edge - top, 0)
        ..arcToPoint(Offset(edge, top), radius: Radius.circular(top));
    }
    if (continuesBelow) {
      path
        ..lineTo(edge, h)
        ..lineTo(0, h);
    } else if (group.last) {
      final rise = min(12.0, height / 2);
      path
        ..lineTo(edge, h - rise)
        ..cubicTo(edge, h - rise * .28, w, h - rise * .18, w, h - .7)
        ..quadraticBezierTo(w, h, w - 1, h);
    } else {
      path
        ..lineTo(edge, h - join)
        ..arcToPoint(Offset(edge - join, h), radius: Radius.circular(join));
    }
    if (!continuesBelow) {
      path
        ..lineTo(radius, h)
        ..arcToPoint(Offset(0, h - radius), radius: Radius.circular(radius));
    }
    if (!continuesAbove) {
      path
        ..lineTo(0, radius)
        ..arcToPoint(Offset(radius, 0), radius: Radius.circular(radius));
    }
    path.close();
    if (right) return path;
    final mirror = Matrix4.identity()
      ..translateByDouble(w, 0, 0, 1)
      ..scaleByDouble(-1, 1, 1, 1);
    return path.transform(mirror.storage);
  }

  @override
  Widget build(BuildContext context) => ClipPath(
    clipper: _Outline(this, context),
    // Keep the outline for hit testing even when only the background
    // needs shaping. Padded text never reaches the corners.
    clipBehavior: fill == null ? Clip.antiAlias : Clip.none,
    child: rim == null && fill == null
        ? child
        : CustomPaint(
            painter: fill != null ? _Fill(this) : null,
            foregroundPainter: rim != null ? _Rim(this) : null,
            child: child,
          ),
  );
}

class _Outline extends CustomClipper<Path> {
  final ChatBubbleFrame frame;
  final BuildContext context;
  const _Outline(this.frame, this.context);

  @override
  Path getClip(Size size) {
    // A lazy list can detach the last row during layout, before its
    // element is unmounted. Only measure it while it is still attached.
    final end = (frame.runEnd?.currentContext as Element?)?.renderObject;
    if (end is RenderBox && end.attached && end.hasSize) {
      final transform = end.getTransformTo(context.findRenderObject());
      final bottom = MatrixUtils.transformPoint(
        transform,
        Offset(0, end.size.height),
      ).dy;
      if (bottom <= size.height + ChatBubbleFrame._radius) {
        return frame.outline(size, bottom: bottom);
      }
    }
    return frame.outline(size);
  }

  @override
  bool shouldReclip(_Outline old) => !frame._sameShape(old.frame);
}

class _Fill extends CustomPainter {
  final ChatBubbleFrame frame;
  const _Fill(this.frame);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = frame.fill!;
    if (frame.group.last) {
      canvas.drawPath(frame.outline(size), paint);
      return;
    }
    canvas.drawRRect(frame._joined(size), paint);
  }

  @override
  bool shouldRepaint(_Fill old) =>
      frame.fill != old.frame.fill || !frame._sameShape(old.frame);
}

class _Rim extends CustomPainter {
  final ChatBubbleFrame frame;
  const _Rim(this.frame);

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    frame.outline(size),
    Paint()
      ..color = frame.rim!
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );

  @override
  bool shouldRepaint(_Rim old) =>
      frame.rim != old.frame.rim || !frame._sameShape(old.frame);
}
