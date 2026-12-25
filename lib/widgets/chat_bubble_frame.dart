import 'dart:math' show min;

import 'package:flutter/material.dart';

import '../presentation/transcript_layout.dart';

/// Cut the surface, including glass or a photo, and the menu's dim to the
/// same outline. Reserve the tail's width on every row so the words stay
/// still when another message arrives.
class ChatBubbleFrame extends StatelessWidget {
  static const tail = 6.0;
  static const gap = 2.0;

  final BubbleGroup group;
  final bool right;
  // Straight edges let one expanded bubble span independently built rows.
  final bool continuesAbove;
  final bool continuesBelow;
  final Color? rim;
  final Widget child;

  const ChatBubbleFrame({
    super.key,
    this.group = const BubbleGroup(),
    required this.right,
    this.continuesAbove = false,
    this.continuesBelow = false,
    this.rim,
    required this.child,
  });

  static EdgeInsets inset(bool right) =>
      EdgeInsets.only(left: right ? 0 : tail, right: right ? tail : 0);

  bool _sameShape(ChatBubbleFrame old) =>
      right == old.right &&
      continuesAbove == old.continuesAbove &&
      continuesBelow == old.continuesBelow &&
      group.first == old.group.first &&
      group.last == old.group.last;

  Path outline(Size size) {
    final w = size.width;
    final h = size.height;
    final tip = min(tail, w / 4);
    final edge = w - tip;
    final radius = min(18.0, min(h, edge) / 2);
    final join = min(5.0, radius);
    final top = group.first ? radius : join;
    final path = Path();
    if (continuesAbove) {
      path
        ..moveTo(0, 0)
        ..lineTo(edge, 0);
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
      final rise = min(12.0, h / 2);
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
    clipper: _Outline(this),
    child: rim == null
        ? child
        : CustomPaint(foregroundPainter: _Rim(this), child: child),
  );
}

class _Outline extends CustomClipper<Path> {
  final ChatBubbleFrame frame;
  const _Outline(this.frame);

  @override
  Path getClip(Size size) => frame.outline(size);

  @override
  bool shouldReclip(_Outline old) => !frame._sameShape(old.frame);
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
