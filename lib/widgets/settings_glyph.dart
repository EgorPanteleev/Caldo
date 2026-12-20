import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The rounded, six-tooth Settings gear shared by navigation and chat settings.
class SettingsGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const SettingsGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _SettingsPainter(selected, color),
  );
}

class _SettingsPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _SettingsPainter(this.selected, this.color);

  static const _strokeWidth = 1.45;
  static const _tip = 8.48;
  // Match the outline's outer edge while keeping the center open.
  static const _filledScale = 1 + _strokeWidth / (2 * _tip);

  static final _centerRing = Rect.fromCircle(center: Offset.zero, radius: 3.15);
  static final _contour = _gearPath();
  static final _outline = Path.from(_contour)..addOval(_centerRing);
  static final _filled =
      _contour.transform(
          Matrix4.diagonal3Values(_filledScale, _filledScale, 1).storage,
        )
        ..fillType = PathFillType.evenOdd
        ..addOval(_centerRing);

  static Path _gearPath() {
    // Each tooth runs between two valleys, so rotating it joins the
    // curves into one outline with no seams at the valleys.
    final valley = -3.25 * math.sqrt(3);
    final tooth = Path()
      ..moveTo(-3.25, valley)
      ..cubicTo(-2.85, valley - 0.23, -2.60, -6.18, -2.44, -6.67)
      ..lineTo(-2.20, -7.40)
      ..cubicTo(-1.97, -8.12, -1.54, -_tip, -0.8, -_tip)
      ..lineTo(0.8, -_tip)
      ..cubicTo(1.54, -_tip, 1.97, -8.12, 2.20, -7.40)
      ..lineTo(2.44, -6.67)
      ..cubicTo(2.60, -6.18, 2.85, valley - 0.23, 3.25, valley);
    final gear = Path()..addPath(tooth, Offset.zero);
    for (var i = 1; i < 6; i++) {
      gear.extendWithPath(
        tooth,
        Offset.zero,
        matrix4: Matrix4.rotationZ(i * math.pi / 3).storage,
      );
    }
    return gear..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.drawPath(
      selected ? _filled : _outline,
      Paint()
        ..color = color
        ..style = selected ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = _strokeWidth
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SettingsPainter old) =>
      old.selected != selected || old.color != color;
}
