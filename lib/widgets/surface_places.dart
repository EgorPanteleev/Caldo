import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'surface_box.dart';

/// [built], for a place of [surface] that was built in another colour than
/// the surface's own — a form's field in the panel's grey among fields in
/// the field's — until the surface's colour is set; then null, so the
/// colour set is drawn. A surface that owns its palette colour reads it
/// from the palette, which a colour built here would stand in front of.
Color? builtUnlessSet(BuildContext context, Surface surface, Color built) =>
    Look.current.colourSet(surface, Theme.of(context).brightness)
    ? null
    : built;

/// A text field as the theme draws them (outlined, its fill the panel's
/// grey) with [Surface.field] under it: the field's colour and effects,
/// glass or solid, as set. The theme's own fill is put off inside, so the
/// surface is what shows; the outline is the theme's still.
///
/// Wraps the field alone: what a field writes under itself — help, an
/// error, a count — would be filled with it too.
class FieldSurface extends StatelessWidget {
  final Widget child;

  const FieldSurface({super.key, required this.child});

  /// The radius the theme's fields are cut to (`AppTheme`).
  static const radius = BorderRadius.all(Radius.circular(10));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = AppTheme.of(context);
    // The surface is laid under the field, not round it: a glass clips
    // what it holds, and an outlined field's floating label sits on its
    // top edge, half of it above the box, so it was cut in two.
    return Stack(
      // Sized by the field, as it was when wrapped.
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: SurfaceBox(
            surface: Surface.field,
            colour: builtUnlessSet(context, Surface.field, p.panel),
            radius: radius,
            child: const SizedBox.expand(),
          ),
        ),
        Theme(
          data: theme.copyWith(
            inputDecorationTheme: theme.inputDecorationTheme.copyWith(
              filled: false,
            ),
          ),
          child: child,
        ),
      ],
    );
  }
}

/// [surface] drawn as a pill — round at both ends at whatever height it is
/// given — for the bars that stand in the add field's place, whose height
/// is their slot's.
class PillSurface extends StatelessWidget {
  final Surface surface;
  final Color? colour;
  final BorderSide? rim;
  final Widget child;

  const PillSurface({
    super.key,
    required this.surface,
    this.colour,
    this.rim,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SurfaceBox(
      surface: surface,
      colour: colour,
      rim: rim,
      // A liquid glass bends round the corner it is told of: the real
      // one where the height is known.
      radius: BorderRadius.circular(
        box.hasBoundedHeight ? box.maxHeight / 2 : 999,
      ),
      child: child,
    ),
  );
}
