import 'package:flutter/material.dart';

import '../models/task_list.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'control_motion.dart';
import 'surface_box.dart';

/// The button shared by Send, Stop and Start and their Appearance sample.
class ChatSendSurface extends StatelessWidget {
  final bool ready;
  final bool quiet;
  final bool flush;
  final Widget child;

  const ChatSendSurface({
    super.key,
    this.ready = false,
    this.quiet = false,
    this.flush = false,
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
    final accent = ready && custom == null ? theme.colorScheme.primary : null;
    // Animate the stock accent. With effects, paint it as the surface's
    // fallback tint so it passes through the same pipeline as a custom colour.
    final tint = look.effectsSet(surface) ? accent : null;
    final mark = custom == null
        ? ready
              ? theme.colorScheme.onPrimary
              : quiet
              ? p.muted
              : p.text
        : ListStyle.markOn(Color.alphaBlend(custom, p.bg));
    return SurfaceBox(
      surface: surface,
      oval: true,
      colour: tint,
      child: Material(
        animationDuration: controlMotionOf(context),
        animateColor: true,
        color: tint == null ? accent ?? Colors.transparent : Colors.transparent,
        shape: const CircleBorder(),
        child: IconTheme.merge(
          data: IconThemeData(
            color: mark,
            opacity: custom != null && quiet ? 0.65 : 1,
          ),
          child: child,
        ),
      ),
    );
  }
}
