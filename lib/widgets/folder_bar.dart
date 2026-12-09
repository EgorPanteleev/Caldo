import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'surface_places.dart';

/// A row of folders as a messenger shows them (Telegram's, asked
/// 2026-12-09): one rounded track, faintly lighter than the head it lies
/// in, its tabs bare words scrolling inside it, the one on show on a
/// lighter pill. The groups over Schedule, the calendar and the board and
/// the projects over Agents are all this, so they look one.
class FolderTrack extends StatelessWidget {
  /// How far the picked pill stands in from the track's edge.
  static const inset = 4.0;

  /// The row of [FolderTab]s, scrolling sideways.
  final Widget child;

  const FolderTrack({super.key, required this.child});

  /// A tab's height: its words' at the text size in force, so a larger
  /// font is not cut off.
  static double tabHeightOf(BuildContext context) =>
      math.max(32.0, MediaQuery.textScalerOf(context).scale(14) * 1.3 + 12);

  /// The track's height, which a screen laying it over its contents has to
  /// leave room for.
  static double heightOf(BuildContext context) =>
      tabHeightOf(context) + 2 * inset;

  /// The track's own tint, laid over whatever the head is: the chips'
  /// grey let half through, a step under the picked pill's whole.
  static Color tintOf(AppPalette p) => p.field.withValues(alpha: 0.45);

  @override
  Widget build(BuildContext context) {
    final height = heightOf(context);
    final shape = BorderRadius.circular(height / 2);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tintOf(AppTheme.of(context)),
            borderRadius: shape,
          ),
          // Tabs run out under the round ends rather than past them.
          child: ClipRRect(borderRadius: shape, child: child),
        ),
      ),
    );
  }
}

/// One folder in a [FolderTrack]: its words, after a dot in its colour if
/// it has one, with nothing under them — no outline, no fill — but on the
/// chips' surface (`Surface.chips`) while it is the one on show.
class FolderTab extends StatelessWidget {
  /// The words; none for the plus that makes a new one.
  final String? label;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  /// Said for the plus, which has no words of its own.
  final String? semanticLabel;

  const FolderTab({
    super.key,
    required String this.label,
    this.color,
    required this.selected,
    required this.onTap,
  }) : semanticLabel = null;

  /// The tab that makes a new folder: a plus and nothing else.
  const FolderTab.add({
    super.key,
    required this.onTap,
    required String this.semanticLabel,
  }) : label = null,
       color = null,
       selected = false;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final tab = Material(
      type: MaterialType.transparency,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          height: FolderTrack.tabHeightOf(context),
          child: Padding(
            padding: label == null
                ? const EdgeInsets.symmetric(horizontal: 10)
                : const EdgeInsets.symmetric(horizontal: 14),
            child: label == null
                ? Icon(
                    Icons.add,
                    size: 20,
                    color: p.muted,
                    semanticLabel: semanticLabel,
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (color != null) ...[
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                      ],
                      Text(
                        label!,
                        maxLines: 1,
                        style: TextStyle(
                          color: selected ? p.text : p.muted,
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Center(
        child: selected ? PillSurface(surface: Surface.chips, child: tab) : tab,
      ),
    );
  }
}
