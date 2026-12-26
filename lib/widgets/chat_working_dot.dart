import 'dart:async';

import 'package:flutter/material.dart';

/// All working marks in a conversation breathe together. Leave a quiet
/// interval between pulses so a long wait doesn't draw continuously.
class ChatPulse extends AnimationController {
  ChatPulse({required super.vsync})
    : super(duration: const Duration(milliseconds: 1100));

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

class ChatWorkingDot extends StatelessWidget {
  final Animation<double> pulse;

  const ChatWorkingDot({super.key, required this.pulse});

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: const Size.square(14),
      painter: _Dot(
        pulse,
        Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF8FC2FF)
            : const Color(0xFF2372CE),
      ),
    ),
  );
}

class _Dot extends CustomPainter {
  final Animation<double> pulse;
  final Color blue;

  _Dot(this.pulse, this.blue) : super(repaint: pulse);

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final t = Curves.easeInOut.transform(1 - (2 * pulse.value - 1).abs());
    final paint = Paint()..color = blue.withValues(alpha: .16 + .14 * t);
    canvas.drawCircle(centre, 7 - 2 * t, paint);
    canvas.drawCircle(centre, 3.3, paint..color = blue);
  }

  @override
  bool shouldRepaint(_Dot old) => old.blue != blue || old.pulse != pulse;
}
