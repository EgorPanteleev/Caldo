import 'dart:math' show exp, min, sin;

import 'package:flutter/material.dart';

import '../models/task_list.dart' show ListStyle;
import '../theme/app_theme.dart';
import '../theme/effect_settings.dart';
import '../theme/look.dart';

/// Leave each reply action's normal ink in place until a colour is chosen.
Color? replyIconColourOf(BuildContext context) =>
    Look.current.colourOf(Surface.replyIcon, Theme.of(context).brightness);

/// Mounted only during a pull, once for the whole bubble or tool run.
class ChatReplyIndicator extends StatefulWidget {
  static const extent = 60.0;

  static Color defaultInk(Color? circle) =>
      circle == null ? Colors.white : ListStyle.markOn(circle);

  final double reveal;
  final bool returning;

  const ChatReplyIndicator({
    super.key,
    required this.reveal,
    required this.returning,
  });

  static Widget preview(BuildContext context) =>
      SizedBox.square(dimension: extent, child: _frame(context, 1, 1));

  static Widget _frame(BuildContext context, double reveal, double t) {
    final palette = AppTheme.of(context);
    final accent = AppTheme.accentOf(context);
    final opacity = _smooth(reveal * 1.6);

    // The finger drives the turn. At full size the disk springs once
    // and the ring leaves its edge just after the peak.
    final pop = t == 1 ? 0.0 : sin(16 * t) * exp(-7 * t);
    final ready = _smooth(t * 7);
    final scale =
        (.26 + .60 * reveal + .14 * ready + .245 * pop) *
        min(1.0, reveal * 1.75);
    final circle = Look.current.colourOf(
      Surface.replyCircle,
      Theme.of(context).brightness,
    );
    final fill = Color.lerp(palette.field, circle ?? accent.color, ready)!;
    final ink =
        replyIconColourOf(context) ??
        Color.lerp(palette.text, ChatReplyIndicator.defaultInk(circle), ready)!;
    return CustomPaint(
      painter: _ReplyDisk(
        radius: 15 * scale,
        fill: fill.withValues(alpha: opacity),
        wave: (t - .08) / .92,
        ring: (circle ?? accent.soft).withValues(alpha: opacity),
      ),
      child: Transform(
        alignment: Alignment.center,
        transform: Matrix4.rotationZ(-.48 * (1 - reveal) + .09 * pop)
          ..scaleByDouble(scale, scale, 1, 1),
        child: Icon(
          Icons.reply_rounded,
          size: 22,
          color: ink.withValues(alpha: opacity * (.74 + .26 * ready)),
        ),
      ),
    );
  }

  @override
  State<ChatReplyIndicator> createState() => _ChatReplyIndicatorState();
}

class _ChatReplyIndicatorState extends State<ChatReplyIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    if (widget.reveal == 1) _pulse.forward();
  }

  @override
  void didUpdateWidget(ChatReplyIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reveal < 1 && widget.reveal == 1) {
      _pulse.forward(from: 0);
    } else if (widget.reveal < 1 && !widget.returning && !_pulse.isDismissed) {
      // Re-arm on a retreat, but keep the accent as the message slides home.
      _pulse.reset();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: ChatReplyIndicator.extent,
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) =>
                ChatReplyIndicator._frame(context, widget.reveal, _pulse.value),
          ),
        ),
      ),
    ),
  );
}

double _smooth(double progress) {
  final t = progress.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

class _ReplyDisk extends CustomPainter {
  final double radius;
  final Color fill;
  final double wave;
  final Color ring;

  const _ReplyDisk({
    required this.radius,
    required this.fill,
    required this.wave,
    required this.ring,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    canvas.drawCircle(centre, radius, Paint()..color = fill);
    final t = wave;
    if (t <= 0 || t >= 1) return;
    final alpha = .84 * _smooth(t * 10) * (1 - _smooth(t));
    canvas.drawCircle(
      centre,
      15 + 14 * t * (2 - t),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.1 - 1.6 * t
        ..color = ring.withValues(alpha: ring.a * alpha),
    );
  }

  @override
  bool shouldRepaint(_ReplyDisk old) =>
      radius != old.radius ||
      fill != old.fill ||
      wave != old.wave ||
      ring != old.ring;
}
