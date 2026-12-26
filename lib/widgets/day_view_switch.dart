import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effect_settings.dart';
import 'control_motion.dart';
import 'surface_box.dart';
import 'surface_places.dart';

/// The List/Hours switch in Calendar's day bar and its Appearance preview.
class DayViewSwitch extends StatelessWidget {
  final bool hours;
  final ValueChanged<bool> onChanged;

  const DayViewSwitch({
    super.key,
    required this.hours,
    required this.onChanged,
  });

  // Keep the theme's ink when it contrasts with the highlight over the pill.
  Color _selectedInk(BuildContext context, AppPalette p) {
    final track = SurfaceBox.drawnOf(context, Surface.pills, colour: p.field);
    final highlight = SurfaceBox.drawnOf(context, Surface.dayViewSelection);
    final fill = Color.alphaBlend(
      highlight.colour,
      Color.alphaBlend(track.colour, p.bg),
    );
    final background = fill.computeLuminance();
    final ratio = (p.text.computeLuminance() + 0.05) / (background + 0.05);
    if (ratio >= 3 || ratio <= 1 / 3) return p.text;
    return background > 0.179 ? Colors.black : Colors.white;
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final ink = _selectedInk(context, p);
    Widget half(IconData icon, String label, bool on, bool value) => Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: on,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(value),
          // As tall as the date beside it, so the bar keeps its height.
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(
              width: 38,
              height: 24,
              child: Icon(icon, size: 16, color: on ? ink : p.faint),
            ),
          ),
        ),
      ),
    );
    return SurfaceBox(
      surface: Surface.pills,
      colour: p.field,
      radius: BorderRadius.circular(13),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: controlMotionOf(context),
                curve: Curves.easeOutCubic,
                alignment: hours
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                // A glass selection samples the finished track beneath it.
                child: BackdropGroup(
                  child: const SizedBox(
                    width: 38,
                    height: 24,
                    child: PillSurface(
                      surface: Surface.dayViewSelection,
                      child: SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                half(Icons.view_agenda_outlined, s.dayAsList, !hours, false),
                half(Icons.schedule, s.dayAsHours, hours, true),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
