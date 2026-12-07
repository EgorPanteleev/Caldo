import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/grain.dart';
import '../theme/look.dart';
import 'glass.dart';

/// One of Settings › Appearance › Surfaces' surfaces drawn in place under
/// [child]: its colour and its effects, as a glass — the effects run over
/// what passes under it, its colour laid over them — or solid — filled with
/// its colour, the effects drawn over that alone, never over what stands on
/// it — as the look has it ([Look.glassOf]).
///
/// [colour], [glass] and [effects] are what this place was built with,
/// where it was built apart from the rest of its surface — the chat's
/// frosted field among the plain ones, a dialog in the panel's grey among
/// sheets on the ground. Each is kept until the surface's own is set; the
/// effects only while it is still a glass or solid as built here. Left
/// out, the surface's own as built.
///
/// One with nothing to draw — solid, no effects, a clear colour — costs
/// nothing; solid with no effects is a plain fill; only a glass with
/// effects reads a copy of the screen.
class SurfaceBox extends StatelessWidget {
  final Surface surface;

  /// The shape it is cut to: [radius]'s corners, or an oval.
  final BorderRadius radius;
  final bool oval;

  /// What this place was built with, until the surface's own is set.
  final Color? colour;
  final bool? glass;
  final List<Effect>? effects;

  /// A rim drawn over it, in its shape.
  final BorderSide? rim;

  final Widget child;

  const SurfaceBox({
    super.key,
    this.surface = Surface.ground,
    this.radius = BorderRadius.zero,
    this.oval = false,
    this.colour,
    this.glass,
    this.effects,
    this.rim,
    required this.child,
  });

  /// [surface] as it is drawn in [context] by the look in force: its
  /// colour, whether a glass, and its effects, with what a place was built
  /// with ([colour], [glass], [effects]) where its own are not set.
  static SurfaceDrawn drawnOf(
    BuildContext context,
    Surface surface, {
    Color? colour,
    bool? glass,
    List<Effect>? effects,
  }) {
    final look = Look.current;
    final brightness = Theme.of(context).brightness;
    final built = glass ?? surface.stockGlass;
    final isGlass = look.glassSet(surface) ? look.glassOf(surface) : built;
    final set = look.colourOf(surface, brightness);
    final Color drawnColour;
    if (colour != null && surface.owns) {
      // Read from the palette, which has the colour set laid over it
      // (`Look.applyTo`), opaque, and maybe made something of here — the
      // ground under the add field goes to the month's as it opens: kept,
      // at the alpha set.
      drawnColour = colour.withValues(
        alpha:
            set?.a ??
            (isGlass == built ? colour.a : (isGlass ? Surface.glassFill : 1)),
      );
    } else if (set != null) {
      drawnColour = set;
    } else if (colour != null) {
      // Made the other way than built here: at the alpha the other way
      // is laid at.
      drawnColour = isGlass == built
          ? colour
          : colour.withValues(alpha: isGlass ? Surface.glassFill : 1);
    } else {
      // As built, at the alpha it is laid at as a glass or solid as it is
      // here.
      final stock = look.stockIn(surface, AppTheme.of(context), brightness);
      final fill = surface.fillAs(glass: look.glassOf(surface));
      drawnColour = stock.withValues(
        alpha: stock.a / fill * surface.fillAs(glass: isGlass),
      );
    }
    final List<Effect> drawnEffects;
    if (look.effectsSet(surface)) {
      drawnEffects = look.effectsOf(surface);
    } else if (effects != null && isGlass == built) {
      drawnEffects = effects;
    } else {
      drawnEffects = surface.stockAs(glass: isGlass);
    }
    return (colour: drawnColour, glass: isGlass, effects: drawnEffects);
  }

  @override
  Widget build(BuildContext context) {
    final drawn = drawnOf(
      context,
      surface,
      colour: colour,
      glass: glass,
      effects: effects,
    );
    var built = drawn.glass
        ? _glass(context, drawn.colour, drawn.effects)
        : _solid(context, drawn.colour, drawn.effects);
    if (rim case final side?) {
      built = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: oval
            ? ShapeDecoration(shape: CircleBorder(side: side))
            : ShapeDecoration(
                shape: RoundedRectangleBorder(borderRadius: radius, side: side),
              ),
        child: built,
      );
    }
    return built;
  }

  Widget _glass(BuildContext context, Color colour, List<Effect> effects) =>
      EffectPlace(
        effects: effects,
        radius: radius.topLeft.x,
        builder: (context, at) {
          final glass = Staged(
            stages: Effects.stages(
              effects,
              ratio: MediaQuery.devicePixelRatioOf(context),
              colour: colour,
              at: at,
            ),
            radius: radius,
            // Effects drawn by a shader read a copy of the screen of their
            // own ([Effects.shaded]).
            shared: !Effects.shaded(effects),
            child: child,
          );
          return oval
              ? ClipOval(child: glass)
              : ClipRRect(borderRadius: radius, child: glass);
        },
      );

  Widget _solid(BuildContext context, Color colour, List<Effect> effects) {
    if (effects.isEmpty) {
      if (colour.a == 0) return child;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colour,
          borderRadius: oval ? null : radius,
          shape: oval ? BoxShape.circle : BoxShape.rectangle,
        ),
        child: child,
      );
    }
    if (effects.any((e) => e.kind == EffectKind.grain)) Grain.load();
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final darken = Theme.of(context).brightness == Brightness.light;
    Widget painted(Placing? at) => CustomPaint(
      painter: _SolidPainter(
        colour: colour,
        radius: radius,
        oval: oval,
        effects: effects,
        darken: darken,
        pixelRatio: ratio,
      ),
      child: child,
    );
    // Only effects other than the grain need to know that a shader or a
    // picture has come in.
    if (effects.every((e) => e.kind == EffectKind.grain)) return painted(null);
    return EffectPlace(effects: effects, builder: (context, at) => painted(at));
  }
}

/// A surface as drawn ([SurfaceBox.drawnOf]).
typedef SurfaceDrawn = ({Color colour, bool glass, List<Effect> effects});

class _SolidPainter extends CustomPainter {
  final Color colour;
  final BorderRadius radius;
  final bool oval;
  final List<Effect> effects;
  final bool darken;
  final double pixelRatio;

  _SolidPainter({
    required this.colour,
    required this.radius,
    required this.oval,
    required this.effects,
    required this.darken,
    required this.pixelRatio,
  }) : super(
         repaint: effects.any((e) => e.kind == EffectKind.grain)
             ? Grain.repaint
             : null,
       );

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = oval
        ? RRect.fromRectXY(rect, size.width / 2, size.height / 2)
        : radius.toRRect(rect);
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
        ),
      ),
      () {
        if (colour.a > 0) canvas.drawRRect(shape, Paint()..color = colour);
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
  bool shouldRepaint(_SolidPainter old) =>
      colour != old.colour ||
      radius != old.radius ||
      oval != old.oval ||
      !listEquals(effects, old.effects) ||
      darken != old.darken ||
      pixelRatio != old.pixelRatio;
}
