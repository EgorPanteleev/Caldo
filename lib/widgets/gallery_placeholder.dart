import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'surface_box.dart';

/// The flat backdrop shared by the Gallery and its Appearance sample.
Color gallerySheetColourOf(BuildContext context) {
  final popup = SurfaceBox.drawnOf(
    context,
    Surface.popups,
    colour: AppTheme.of(context).panel,
    effects: const [],
  );
  // Keep the popup's colour effects without copying the backdrop on scroll.
  final base = Color.alphaBlend(
    popup.colour,
    SurfaceBox.groundColourOf(context),
  );
  return Effects.fillOf([
        for (final effect in popup.effects)
          if (effect.kind == EffectKind.color ||
              effect.kind == EffectKind.luminosity)
            effect,
      ], base) ??
      base;
}

class GalleryPlaceholder extends StatelessWidget {
  final Color colour;
  final bool failed;

  const GalleryPlaceholder(this.colour, {super.key, this.failed = false});

  static Color colourOver(BuildContext context, Color backdrop, {Look? look}) =>
      Color.alphaBlend(
        (look ?? Look.current).colourIn(
          Surface.galleryPlaceholders,
          AppTheme.of(context),
          Theme.of(context).brightness,
        ),
        backdrop,
      );

  @override
  Widget build(BuildContext context) {
    final ink = colour.computeLuminance() > 0.18 ? Colors.black : Colors.white;
    return ColoredBox(
      color: colour,
      child: Center(
        child: Icon(
          failed ? Icons.broken_image_outlined : Icons.image_outlined,
          color: ink.withValues(alpha: failed ? 0.72 : 0.36),
          size: failed ? 20 : 18,
          semanticLabel: failed ? S.of(context).attachmentReadFailed : null,
        ),
      ),
    );
  }
}
