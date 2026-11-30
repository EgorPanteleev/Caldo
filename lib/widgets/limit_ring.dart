import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A chat held by the usage limit, [size] across: an amber ring that
/// closes, clockwise from the top, as the time from [from] (when it was
/// stopped) to [until] (when the limit resets) goes by. Open while
/// nothing says when; whole once the time has come. Redrawn once a
/// minute, which is finer than the eye can tell at this size.
class LimitRing extends StatefulWidget {
  final DateTime from;
  final DateTime? until;
  final double size;

  const LimitRing({
    super.key,
    required this.from,
    required this.until,
    required this.size,
  });

  /// How much of the wait has gone by at [now], 0–1.
  static double shareOf(DateTime from, DateTime? until, DateTime now) {
    if (until == null) return 0;
    final wait = until.difference(from).inSeconds;
    if (wait <= 0) return 1;
    return (now.difference(from).inSeconds / wait).clamp(0.0, 1.0);
  }

  @override
  State<LimitRing> createState() => _LimitRingState();
}

class _LimitRingState extends State<LimitRing> {
  Timer? _minute;

  @override
  void initState() {
    super.initState();
    _minute = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _minute?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final share = LimitRing.shareOf(widget.from, widget.until, DateTime.now());
    return Semantics(
      value: '${(share * 100).round()}%',
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _RingPainter(share: share, colour: AppColors.limit),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double share;
  final Color colour;

  const _RingPainter({required this.share, required this.colour});

  @override
  void paint(Canvas canvas, Size size) {
    // Thick enough to read the arc at a dot's size: a fifth of the width.
    final stroke = size.width * 0.2;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawOval(rect, paint..color = colour.withValues(alpha: 0.3));
    if (share > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        2 * math.pi * share,
        false,
        paint..color = colour,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.share != share || old.colour != colour;
}
