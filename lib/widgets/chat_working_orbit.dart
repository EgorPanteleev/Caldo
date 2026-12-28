import 'dart:async';
import 'dart:math' show pi;

import 'package:flutter/material.dart';

/// All working marks in a conversation turn together. Leave a quiet
/// interval between turns so a long wait doesn't draw continuously.
class ChatPulse extends AnimationController {
  ChatPulse({required super.vsync})
    : super(duration: const Duration(milliseconds: 1280));

  Timer? _timer;

  set active(bool active) {
    if (active == (_timer != null)) return;
    if (active) {
      forward(from: 0);
      _timer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => forward(from: 0),
      );
    } else {
      _timer?.cancel();
      _timer = null;
      reset();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class ChatWorkingOrbit extends StatelessWidget {
  final Animation<double> pulse;

  const ChatWorkingOrbit({super.key, required this.pulse});

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: const Size.square(14),
      painter: _Orbit(
        pulse,
        Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF8FC2FF)
            : const Color(0xFF2372CE),
      ),
    ),
  );
}

class _Orbit extends CustomPainter {
  final Animation<double> pulse;
  final Color blue;

  _Orbit(this.pulse, this.blue) : super(repaint: pulse);

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    const radius = 6.0;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = blue.withValues(alpha: .21);
    canvas.drawCircle(centre, radius, track);
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      -5 * pi / 6 + 2 * pi * pulse.value,
      3 * pi / 4,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = track.strokeWidth
        ..strokeCap = StrokeCap.round
        ..color = blue,
    );
  }

  @override
  bool shouldRepaint(_Orbit old) => old.blue != blue || old.pulse != pulse;
}
