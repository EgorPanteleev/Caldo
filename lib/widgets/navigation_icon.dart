import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'navigation_items.dart';

const navigationMotionCurve = Curves.easeOutCubic;

/// Draws a tab icon for the phone, sidebar or Appearance preview.
class NavigationIcon extends StatelessWidget {
  const NavigationIcon({
    super.key,
    required this.item,
    required this.selected,
    this.size = 22,
    this.animate = false,
    this.previewLook,
  });

  final ScreenItem item;
  final bool selected;
  final double size;
  final bool animate;
  final Look? previewLook;

  static const _fillDuration = Duration(milliseconds: 150);

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    (bool, Color?) appearance(Look look) => (
      look.fillSelectedTabIcons,
      look.colourOf(Surface.selectedTabIcons, brightness),
    );
    final (fills, customInk) = switch (previewLook) {
      final look? => appearance(look),
      null => context.select<SettingsProvider, (bool, Color?)>(
        (settings) => appearance(settings.look),
      ),
    };
    final activeInk = customInk ?? palette.text;
    Widget glyph(bool filled, Color color) =>
        item.glyph?.call(filled, color) ??
        Icon(filled ? item.activeIcon : item.icon, color: color, size: size);

    return SizedBox.square(
      dimension: size,
      child: animate && !MediaQuery.disableAnimationsOf(context)
          ? TweenAnimationBuilder<double>(
              tween: Tween(end: selected ? 1 : 0),
              duration: _fillDuration,
              curve: navigationMotionCurve,
              builder: (context, fill, _) {
                if (fill == 0) return glyph(false, palette.muted);
                if (fill == 1) return glyph(fills, activeInk);
                final ink = Color.lerp(palette.muted, activeInk, fill)!;
                if (!fills) return glyph(false, ink);

                // Paint each silhouette on its own side of the fill edge
                // so the cutouts continue to show the tab's surface.
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipPath(
                      clipper: _TabFillClipper(fill, filled: false),
                      clipBehavior: Clip.hardEdge,
                      child: glyph(false, ink),
                    ),
                    ClipPath(
                      clipper: _TabFillClipper(fill, filled: true),
                      clipBehavior: Clip.hardEdge,
                      child: glyph(true, ink),
                    ),
                  ],
                );
              },
            )
          : glyph(selected && fills, selected ? activeInk : palette.muted),
    );
  }
}

class _TabFillClipper extends CustomClipper<Path> {
  const _TabFillClipper(this.fill, {required this.filled});

  final double fill;
  final bool filled;

  @override
  Path getClip(Size size) {
    final bounds = Offset.zero & size;
    final opening = Rect.fromCenter(
      center: bounds.center,
      width: size.width * (1 - fill),
      height: size.height * (1 - fill),
    );
    final path = Path()..addRect(opening);
    if (filled) {
      // The outside advances inward as the center opening closes.
      path
        ..fillType = PathFillType.evenOdd
        ..addRect(bounds);
    }
    return path;
  }

  @override
  bool shouldReclip(_TabFillClipper old) =>
      old.fill != fill || old.filled != filled;
}
