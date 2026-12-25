import 'package:flutter/material.dart';

import '../models/task_list.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../utils/platform.dart';
import 'control_motion.dart';
import 'surface_box.dart';

/// The button shared by Send, Stop and Start and their Appearance sample.
class ChatSendSurface extends StatelessWidget {
  /// Space between the visible circle and the edge of its tap target.
  final double inset;
  final bool ready;
  final bool quiet;
  final bool flush;
  final bool accentIcon;
  final Widget child;

  const ChatSendSurface({
    super.key,
    this.inset = 0,
    this.ready = false,
    this.quiet = false,
    this.flush = false,
    this.accentIcon = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    const surface = Surface.sendButton;
    final theme = Theme.of(context);
    final p = AppTheme.of(context);
    if (flush) {
      return Material(
        type: MaterialType.transparency,
        child: IconTheme.merge(
          data: IconThemeData(
            color: ready
                ? theme.colorScheme.primary
                : quiet
                ? p.muted
                : p.text,
          ),
          child: child,
        ),
      );
    }
    final look = Look.current;
    final custom = look.colourOf(surface, theme.brightness);
    final accent = ready && !accentIcon && custom == null
        ? theme.colorScheme.primary
        : null;
    // Animate the stock accent. With effects, paint it as the surface's
    // fallback tint so it passes through the same pipeline as a custom colour.
    final tint = look.effectsSet(surface) ? accent : null;
    final stockMark = ready
        ? theme.colorScheme.onPrimary
        : quiet
        ? p.muted
        : p.text;
    final mark = ready && accentIcon
        ? theme.colorScheme.primary
        : custom == null
        ? stockMark
        : ListStyle.markOn(Color.alphaBlend(custom, p.bg));
    final icon = IconTheme.merge(
      data: IconThemeData(
        color: mark,
        opacity: custom != null && quiet ? 0.65 : 1,
      ),
      child: child,
    );
    final circle = SurfaceBox(
      surface: surface,
      oval: true,
      colour: tint,
      child: Material(
        animationDuration: controlMotionOf(context),
        animateColor: true,
        color: tint == null ? accent ?? Colors.transparent : Colors.transparent,
        shape: const CircleBorder(),
        child: inset == 0 ? icon : const SizedBox.expand(),
      ),
    );
    if (inset == 0) return circle;
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(padding: EdgeInsets.all(inset), child: circle),
        ),
        Material(type: MaterialType.transparency, child: icon),
      ],
    );
  }
}

/// The solid paper plane used for Send on Linux and Android tablets.
class ChatSendGlyph extends StatelessWidget {
  final double size;

  const ChatSendGlyph({super.key, this.size = 24});

  static bool usesPlaneOf(BuildContext context) =>
      onDesktop || MediaQuery.sizeOf(context).shortestSide >= 600;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final color = theme.color!;
    return Center(
      child: CustomPaint(
        size: Size.square(size),
        painter: _PaperPlane(color.withValues(alpha: color.a * theme.opacity!)),
      ),
    );
  }
}

class _PaperPlane extends CustomPainter {
  final Color color;

  const _PaperPlane(this.color);

  // The cutout follows the fold of the plane and shows the button underneath.
  static final _shape = Path()
    ..moveTo(3.9, 4.2)
    ..lineTo(21.3, 11.4)
    ..quadraticBezierTo(22.7, 12, 21.3, 12.6)
    ..lineTo(3.9, 19.8)
    ..quadraticBezierTo(2.4, 20.4, 3.1, 18.9)
    ..lineTo(5.5, 13.4)
    ..lineTo(15, 12)
    ..lineTo(5.5, 10.6)
    ..lineTo(3.1, 5.1)
    ..quadraticBezierTo(2.4, 3.6, 3.9, 4.2)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    canvas.save();
    canvas.scale(scale);
    canvas.drawPath(_shape, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PaperPlane oldDelegate) => oldDelegate.color != color;
}
