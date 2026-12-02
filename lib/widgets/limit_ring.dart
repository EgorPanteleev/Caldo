import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A chat held by the usage limit, [size] across: an amber ring that
/// closes, clockwise from the top, as the limit's window goes by, whole
/// at [until] when it resets. The window is [span] long, as the limit
/// says; else guessed from [from], when the chat was stopped: five hours
/// if the reset was that near, else a week. Measured against the window,
/// not from the stop: a stop is stamped again by anything the chat does
/// meanwhile (a message sent while limited), which started the ring over.
/// Open while nothing says when. Redrawn once a minute, which is finer
/// than the eye can tell at this size.
class LimitRing extends StatefulWidget {
  final DateTime from;
  final DateTime? until;
  final Duration? span;
  final double size;

  const LimitRing({
    super.key,
    required this.from,
    required this.until,
    this.span,
    required this.size,
  });

  /// How much of the limit's window has gone by at [now], 0–1.
  static double shareOf(
    DateTime from,
    DateTime? until,
    DateTime now, {
    Duration? span,
  }) {
    if (until == null) return 0;
    const hours5 = Duration(hours: 5);
    final window =
        span ??
        (until.difference(from) <= hours5 ? hours5 : const Duration(days: 7));
    if (window <= Duration.zero) return now.isBefore(until) ? 0 : 1;
    final start = until.subtract(window);
    return (now.difference(start).inSeconds / window.inSeconds).clamp(0.0, 1.0);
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
    final share = LimitRing.shareOf(
      widget.from,
      widget.until,
      DateTime.now(),
      span: widget.span,
    );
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
