import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/effects.dart';
import '../theme/grain.dart';
import '../theme/look.dart';
import 'glass.dart';

/// Paints a surface behind content: a solid colour if supplied, through
/// [surface]'s effects — the ground's as built, its grain over it. The
/// effects are drawn over the surface alone, never over what stands on it.
class BackgroundSurface extends StatelessWidget {
  final Color? color;

  /// Whose effects it is drawn with: the ground's, a panel's, the
  /// calendar's, the sidebar's.
  final Surface surface;
  final BorderRadius radius;
  final Widget child;

  /// The effects to draw in place of the ground's, for Surfaces' preview.
  final List<Effect>? effects;

  const BackgroundSurface({
    super.key,
    this.color,
    this.surface = Surface.ground,
    this.radius = BorderRadius.zero,
    this.effects,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final list = effects ?? Look.current.effectsOf(surface);
    if (list.isEmpty && color == null) return child;
    if (list.any((e) => e.kind == EffectKind.grain)) Grain.load();
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final darken = Theme.of(context).brightness == Brightness.light;
    Widget painted(Placing? at) => CustomPaint(
      painter: _SurfacePainter(
        color: color,
        radius: radius,
        effects: list,
        darken: darken,
        pixelRatio: ratio,
        time: at?.time ?? 0,
      ),
      child: child,
    );
    // Only effects other than the grain need to know the time, or that a
    // shader has come in.
    if (list.every((e) => e.kind == EffectKind.grain)) return painted(null);
    return EffectPlace(effects: list, builder: (context, at) => painted(at));
  }
}

class _SurfacePainter extends CustomPainter {
  final Color? color;
  final BorderRadius radius;
  final List<Effect> effects;
  final bool darken;
  final double pixelRatio;
  final double time;

  _SurfacePainter({
    required this.color,
    required this.radius,
    required this.effects,
    required this.darken,
    required this.pixelRatio,
    required this.time,
  }) : super(
         repaint: effects.any((e) => e.kind == EffectKind.grain)
             ? Grain.repaint
             : null,
       );

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = radius.toRRect(rect);
    final fill = color;
    canvas.save();
    canvas.clipRRect(shape);
    Effects.paintThrough(
      canvas,
      rect,
      Effects.stages(
        effects,
        ratio: pixelRatio,
        // A layer's shader is handed the layer, not the screen.
        at: (
          rect: Offset.zero & size * pixelRatio,
          radius: radius.topLeft.x * pixelRatio,
          time: time,
        ),
      ),
      () {
        if (fill != null) canvas.drawRRect(shape, Paint()..color = fill);
      },
      (grain) => Grain.draw(
        canvas,
        shape,
        pixelRatio,
        grain.alpha,
        size: grain.size,
        darken: darken,
      ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SurfacePainter oldDelegate) =>
      color != oldDelegate.color ||
      radius != oldDelegate.radius ||
      !listEquals(effects, oldDelegate.effects) ||
      darken != oldDelegate.darken ||
      pixelRatio != oldDelegate.pixelRatio ||
      time != oldDelegate.time;
}

/// Gives each Material route its own opaque, textured background as it moves
/// over another one. The Scaffold still owns insets, ink and snackbars.
class AppScaffold extends StatelessWidget {
  final Color? backgroundColor;
  final bool? resizeToAvoidBottomInset;
  final PreferredSizeWidget? appBar;
  final Widget body;

  const AppScaffold({
    super.key,
    this.backgroundColor,
    this.resizeToAvoidBottomInset,
    this.appBar,
    required this.body,
  });

  @override
  Widget build(BuildContext context) => BackgroundSurface(
    color: backgroundColor ?? Theme.of(context).scaffoldBackgroundColor,
    child: Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: resizeToAvoidBottomInset,
      appBar: appBar,
      body: body,
    ),
  );
}
