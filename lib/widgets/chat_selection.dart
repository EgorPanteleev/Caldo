import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'control_motion.dart';

/// The empty ring stays in place as the message is picked or released.
class MessageCheck extends StatelessWidget {
  static const diameter = 21.0;
  final bool picked;

  const MessageCheck({super.key, required this.picked});

  @override
  Widget build(BuildContext context) {
    final ink = AppTheme.of(context).text;
    return TweenAnimationBuilder<double>(
      duration: controlMotionOf(context),
      curve: Curves.easeOutCubic,
      tween: Tween(end: picked ? 1 : 0),
      builder: (_, fill, _) => CustomPaint(
        size: const Size.square(diameter),
        painter: _CheckPainter(ink, fill),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  final Color ink;
  final double fill;

  const _CheckPainter(this.ink, this.fill);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24);
    const center = Offset(12, 12);
    final paint = Paint();
    if (fill > 0) {
      paint.color = const Color(0xFF5EC144);
      canvas.drawCircle(center, 11.5 * fill, paint);
      canvas.save();
      canvas.translate(12, 12);
      canvas.scale(fill);
      canvas.drawPath(
        Path()
          ..moveTo(-5.1, 1)
          ..lineTo(-1.9, 4.2)
          ..lineTo(5.1, -2.8),
        paint
          ..style = PaintingStyle.stroke
          ..color = Colors.white
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 2.1,
      );
      canvas.restore();
    }
    canvas.drawCircle(
      center,
      11.25,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Color.lerp(ink, Colors.white, fill)!,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CheckPainter old) => ink != old.ink || fill != old.fill;
}

/// The four outline controls share the header's ink and rounded strokes.
enum MessageGlyph { close, copy, reply, delete }

class MessageActionIcon extends StatelessWidget {
  final MessageGlyph glyph;

  const MessageActionIcon(this.glyph, {super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(24),
    painter: _ActionPainter(glyph, IconTheme.of(context).color!),
  );
}

class _ActionPainter extends CustomPainter {
  final MessageGlyph glyph;
  final Color color;

  const _ActionPainter(this.glyph, this.color);

  static final _paths = <MessageGlyph, Path>{
    MessageGlyph.close: Path()
      ..moveTo(6, 6)
      ..lineTo(18, 18)
      ..moveTo(18, 6)
      ..lineTo(6, 18),
    MessageGlyph.copy: Path()
      ..moveTo(3.5, 16.5)
      ..lineTo(3.5, 6)
      ..quadraticBezierTo(3.5, 2, 7.5, 2)
      ..lineTo(14.5, 2)
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTRB(7.5, 5.5, 20.5, 22),
          const Radius.circular(2.4),
        ),
      ),
    MessageGlyph.reply: Path()
      ..moveTo(4, 19.5)
      ..lineTo(4, 16)
      ..quadraticBezierTo(4, 11, 9, 11)
      ..lineTo(20, 11)
      ..moveTo(14.5, 5.5)
      ..lineTo(20, 11)
      ..lineTo(14.5, 16.5),
    MessageGlyph.delete: Path()
      ..moveTo(3.5, 4.5)
      ..lineTo(20.5, 4.5)
      ..moveTo(9, 4.5)
      ..quadraticBezierTo(9, 1.5, 11, 1.5)
      ..lineTo(13, 1.5)
      ..quadraticBezierTo(15, 1.5, 15, 4.5)
      ..moveTo(5, 7.5)
      ..lineTo(6.5, 20)
      ..quadraticBezierTo(6.8, 22, 9, 22)
      ..lineTo(15, 22)
      ..quadraticBezierTo(17.2, 22, 17.5, 20)
      ..lineTo(19, 7.5),
  };

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    _paths[glyph]!,
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = glyph == MessageGlyph.close ? 2 : 1.65,
  );

  @override
  bool shouldRepaint(_ActionPainter old) =>
      glyph != old.glyph || color != old.color;
}
