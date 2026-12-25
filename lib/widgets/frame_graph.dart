import 'dart:math' as math;

import 'package:flutter/material.dart';

/// One point per frame, newest at the right. Keep the same scale for UI
/// and raster so the dashed line always marks one display interval.
class FrameGraph extends CustomPainter {
  static const capacity = 90;
  static const slow = Color(0xFFFF827A);

  final List<double> samples;
  final double budget;
  final Color colour;

  const FrameGraph({
    required this.samples,
    required this.budget,
    required this.colour,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    final grid = Paint()
      ..color = const Color(0x16FFFFFF)
      ..strokeWidth = 0.6;
    for (var i = 1; i < 6; i++) {
      final x = size.width * i / 6;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    canvas.drawLine(area.bottomLeft, area.bottomRight, grid);
    grid.color = const Color(0x80FFFFFF);
    for (double x = 0; x < size.width; x += 6) {
      canvas.drawLine(
        Offset(x, area.center.dy),
        Offset(math.min(x + 3, size.width), area.center.dy),
        grid,
      );
    }
    if (samples.isEmpty) return;

    final step = size.width / capacity;
    Offset point(int i) => Offset(
      size.width - (samples.length - i - 0.5) * step,
      size.height * (1 - math.min(1, samples[i] / (2 * budget))),
    );

    final first = point(0);
    final last = point(samples.length - 1);
    final trace = Path()..moveTo(first.dx, first.dy);
    for (var i = 1; i < samples.length; i++) {
      final p = point(i);
      trace.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(trace)
      ..lineTo(last.dx, size.height)
      ..lineTo(first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [colour.withAlpha(138), colour.withAlpha(18)],
        ).createShader(area),
    );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.4
      ..color = colour;
    canvas.drawPath(trace, line);
    final dot = Paint()..color = colour;
    canvas.drawCircle(last, 2, dot);
    dot.color = slow;
    for (var i = 0; i < samples.length; i++) {
      if (samples[i] > budget) canvas.drawCircle(point(i), 2, dot);
    }
  }

  @override
  bool shouldRepaint(FrameGraph old) =>
      old.samples != samples || old.budget != budget || old.colour != colour;
}
