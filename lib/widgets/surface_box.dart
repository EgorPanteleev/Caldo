import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'chat_glass_motion.dart';
import 'glass.dart';

/// One of Settings › Appearance › Surfaces' surfaces drawn in place under
/// [child]: its colour and its effects, as a glass where they blur
/// ([EffectComposition.glassy]) — the effects run over what passes under it, its
/// colour laid over them — or else filled with its colour, the effects
/// drawn over that alone, never over what stands on it.
///
/// [colour] and [effects] are what this place was built with, where it
/// was built apart from the rest of its surface — the chat's frosted field
/// among the plain ones, a dialog in the panel's grey among sheets on the
/// ground. Each is kept until the surface's own is set. Left out, the
/// surface's own as built.
///
/// One with nothing to draw — no effects, a clear colour — costs nothing;
/// one with no effects is a plain fill; only a glass reads a copy of the
/// screen.
///
/// What stands on it keeps its place as the look turns it from one of
/// these to another: built in another place, a day's pager or a whole
/// screen under the ground was built anew, back on its first page.
class SurfaceBox extends StatefulWidget {
  final Surface surface;

  /// The shape it is cut to: [radius]'s corners, or an oval.
  final BorderRadius radius;
  final bool oval;

  /// What this place was built with, until the surface's own is set.
  final Color? colour;
  final List<Effect>? effects;

  /// A look to show on a sample surface in Appearance.
  final Look? previewLook;

  /// A rim drawn over it, in its shape.
  final BorderSide? rim;

  /// A reserved blur variation for surfaces sharing a particular copy.
  final double? blurShare;

  /// Whether this surface always blurs an already opaque scene.
  final bool opaqueBackdrop;

  /// Use the screen colour for frost when no content passes underneath.
  final bool frostOnGround;

  /// Where to draw grain sprites, in the surface's coordinates. Read at
  /// paint time because a sliver can scroll without rebuilding the surface.
  final Rect Function()? grainBounds;

  final Widget child;

  const SurfaceBox({
    super.key,
    this.surface = Surface.ground,
    this.radius = BorderRadius.zero,
    this.oval = false,
    this.colour,
    this.effects,
    this.previewLook,
    this.rim,
    this.blurShare,
    this.opaqueBackdrop = false,
    this.frostOnGround = false,
    this.grainBounds,
    required this.child,
  });

  static Color _groundBaseOf(BuildContext context) => Look.defaults
      .stockIn(
        Surface.ground,
        AppTheme.of(context),
        Theme.of(context).brightness,
      )
      .withValues(alpha: 1);

  /// The colour a fade can blend into on Screens. Grain and other effects
  /// that vary across the screen have no single colour to match.
  static Color groundColourOf(BuildContext context) {
    final ground = drawnOf(context, Surface.ground);
    final fill = ground.glass
        ? ground.colour
        : Effects.fillOf([
                for (final effect in ground.effects)
                  if (effect.kind != EffectKind.noise) effect,
              ], ground.colour) ??
              ground.colour;
    return Color.alphaBlend(fill, _groundBaseOf(context));
  }

  /// Sample a floating surface on flat Screens for the edge fades and
  /// while a list moves. Spatial shaders have no single colour.
  static Color sample(BuildContext context, SurfaceDrawn drawn) {
    final ground = groundColourOf(context);
    final fill = Effects.fillOf([
      for (final effect in drawn.effects)
        if (effect.kind.shader == null) effect,
    ], drawn.glass ? ground : drawn.colour)!;
    return drawn.glass
        ? Color.alphaBlend(drawn.colour, fill)
        : Color.alphaBlend(fill, ground);
  }

  /// [surface] as it is drawn in [context] by the look in force: its
  /// colour, its effects, and so whether a glass, with what a place was
  /// built with ([colour], [effects]) where its own are not set.
  static SurfaceDrawn drawnOf(
    BuildContext context,
    Surface surface, {
    Color? colour,
    List<Effect>? effects,
    Look? previewLook,
    bool frostOnGround = false,
  }) {
    final look = previewLook ?? Look.current;
    final brightness = Theme.of(context).brightness;
    if (surface == Surface.calendar && look.calendarUsesGround(brightness)) {
      return (colour: Colors.transparent, glass: false, effects: const []);
    }
    final set = look.colourOf(surface, brightness);
    final drawnEffects = look.effectsSet(surface)
        ? look.effectsOf(surface)
        : effects ?? surface.stock;
    Color drawnColour;
    if (colour != null && surface.owns) {
      // Read from the palette, which has the colour set laid over it
      // (`Look.applyTo`), opaque, and maybe made something of here — the
      // ground under the add field goes to the month's as it opens: kept,
      // at the alpha set.
      drawnColour = colour.withValues(alpha: set?.a ?? colour.a);
    } else {
      drawnColour =
          set ??
          colour ??
          look.stockIn(surface, AppTheme.of(context), brightness);
    }
    if (set == null &&
        surface.frosts &&
        EffectComposition.liquidGlass(drawnEffects)) {
      drawnColour = drawnColour.withValues(
        alpha: drawnColour.a.clamp(
          0,
          look.stockFillOf(surface, effects: drawnEffects),
        ),
      );
    }
    if ((!surface.frosts || frostOnGround) &&
        EffectComposition.glassy(drawnEffects)) {
      // A frost too thick to see through: what it would blur, near enough,
      // is the screen's colour, so its colour is laid over that, made
      // whole, and its effects over that as a solid surface's are. A
      // liquid glass over a fill would only be a layer run each frame.
      final p = AppTheme.of(context);
      final ground = drawnOf(context, Surface.ground).colour;
      return (
        colour: Color.alphaBlend(
          drawnColour,
          Color.alphaBlend(ground, p.bg.withValues(alpha: 1)),
        ),
        glass: false,
        effects: [
          for (final e in drawnEffects)
            if (e.kind != EffectKind.refraction) e,
        ],
      );
    }
    return (
      colour: drawnColour,
      glass: EffectComposition.glassy(drawnEffects),
      effects: drawnEffects,
    );
  }

  @override
  State<SurfaceBox> createState() => _SurfaceBoxState();
}

class _SurfaceBoxState extends State<SurfaceBox> {
  /// How many have been made, each told apart from those made just before
  /// and after it ([Effects.apart]).
  static var _made = 0;

  final _apart = Effects.apart(_made++);

  /// Where [SurfaceBox.child] stands, whatever is drawn around it.
  final _child = GlobalKey();

  BorderRadius get radius => widget.radius;
  bool get oval => widget.oval;
  Widget get child => KeyedSubtree(key: _child, child: widget.child);

  @override
  Widget build(BuildContext context) {
    final drawn = SurfaceBox.drawnOf(
      context,
      widget.surface,
      colour: widget.colour,
      effects: widget.effects,
      previewLook: widget.previewLook,
      frostOnGround: widget.frostOnGround,
    );
    var built = drawn.glass
        ? _glass(context, drawn.colour, drawn.effects)
        : _solid(context, drawn.colour, drawn.effects);
    if (widget.surface == Surface.ground &&
        (drawn.colour.a < 1 || drawn.glass)) {
      // Screens always blend with the theme's base. A tab's parent and a
      // route sliding over another route can both have painted Screens too.
      built = DecoratedBox(
        decoration: BoxDecoration(
          color: SurfaceBox._groundBaseOf(context),
          borderRadius: oval ? null : radius,
          shape: oval ? BoxShape.circle : BoxShape.rectangle,
        ),
        child: built,
      );
    }
    if (widget.rim case final side?) {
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

  Widget _glass(BuildContext context, Color colour, List<Effect> effects) {
    // Nothing from the backdrop can show through an opaque surface tint.
    if (widget.opaqueBackdrop && colour.a == 1) {
      return _solid(context, colour, const []);
    }
    return EffectPlace(
      effects: effects,
      radius: radius.topLeft.x,
      // Built again with its noise folded in once that is in, and
      // holding it ([Effects.foldedSlot]).
      builder: (context, at) => ListenableBuilder(
        listenable: Effects.foldedSlot(effects, colour) ?? Effects.ready,
        builder: (context, _) => _glassAt(context, colour, effects, at),
      ),
    );
  }

  Widget _glassAt(
    BuildContext context,
    Color colour,
    List<Effect> effects,
    Placing? at,
  ) {
    final drawn = Effects.glassOf(
      effects,
      colour,
      ratio: MediaQuery.devicePixelRatioOf(context),
      // Told apart from the others reading its copy ([Effects.apart]).
      blurShare: widget.blurShare ?? _apart,
      at: at,
      opaqueBackdrop: widget.opaqueBackdrop,
    );
    final moving =
        drawn.stages.isNotEmpty &&
        widget.previewLook == null &&
        ChatGlassMotion.surfaces.contains(widget.surface) &&
        ChatGlassMotion.of(context);
    final glass = Staged(
      stages: drawn.stages,
      enabled: !moving,
      child: !moving && drawn.over.isEmpty && drawn.tile == null
          ? child
          : CustomPaint(
              painter: _LaidOver(
                moving
                    ? [
                        SurfaceBox.sample(context, (
                          colour: colour,
                          effects: effects,
                          glass: true,
                        )),
                      ]
                    : drawn.over,
                moving ? null : drawn.tile,
                MediaQuery.devicePixelRatioOf(context),
                widget.grainBounds,
              ),
              child: child,
            ),
    );
    return oval
        ? ClipOval(child: glass)
        : ClipRRect(borderRadius: radius, child: glass);
  }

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
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return EffectPlace(
      effects: effects,
      builder: (context, at) => CustomPaint(
        painter: _SolidPainter(
          colour: colour,
          radius: radius,
          oval: oval,
          effects: effects,
          pixelRatio: ratio,
          grainBounds: widget.grainBounds,
        ),
        child: child,
      ),
    );
  }
}

/// A surface as drawn ([SurfaceBox.drawnOf]).
typedef SurfaceDrawn = ({Color colour, bool glass, List<Effect> effects});

class _SolidPainter extends CustomPainter {
  final Color colour;
  final BorderRadius radius;
  final bool oval;
  final List<Effect> effects;
  final double pixelRatio;
  final Rect Function()? grainBounds;

  // Drawn again from its tile once that is in, and holding it
  // ([Effects.tileOf]).
  _SolidPainter({
    required this.colour,
    required this.radius,
    required this.oval,
    required this.effects,
    required this.pixelRatio,
    required this.grainBounds,
  }) : super(repaint: Effects.tileOf(effects, colour, pixelRatio));

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = oval
        ? RRect.fromRectXY(rect, size.width / 2, size.height / 2)
        : radius.toRRect(rect);
    Effects.paintSolid(
      canvas,
      shape,
      colour,
      effects,
      pixelRatio,
      grainBounds: grainBounds?.call(),
    );
  }

  @override
  bool shouldRepaint(_SolidPainter old) =>
      colour != old.colour ||
      radius != old.radius ||
      oval != old.oval ||
      !listEquals(effects, old.effects) ||
      pixelRatio != old.pixelRatio ||
      grainBounds != old.grainBounds;
}

/// What a glass lays over its effects rather than run among them
/// ([Effects.glassOf]): colours, then its own with its noise folded in.
class _LaidOver extends CustomPainter {
  final List<Color> colours;
  final EffectTile? tile;
  final double ratio;
  final Rect Function()? grainBounds;

  _LaidOver(this.colours, this.tile, this.ratio, this.grainBounds);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final colour in colours) {
      canvas.drawRect(rect, Paint()..color = colour);
    }
    if (tile case final tile?) {
      tile.paint(
        canvas,
        RRect.fromRectAndRadius(rect, Radius.zero),
        origin: Offset.zero,
        ratio: ratio,
        bounds: grainBounds?.call(),
      );
    }
  }

  @override
  bool shouldRepaint(_LaidOver old) =>
      tile != old.tile ||
      ratio != old.ratio ||
      grainBounds != old.grainBounds ||
      !listEquals(colours, old.colours);
}
