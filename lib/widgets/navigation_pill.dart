import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/app_screen.dart';
import '../providers/task_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'bar_room.dart';
import 'desk.dart';
import 'glass.dart';
import 'navigation_icon.dart';
import 'navigation_items.dart';
import 'surface_box.dart';
import 'task_views.dart';

const tabMotionTime = Duration(milliseconds: 240);

/// The phone's floating tabs and the upright, icon-only desktop bar.
class NavigationPill extends StatelessWidget {
  final int index;
  final int? tasksTab;
  final Set<AppScreen> hidden;
  final ValueChanged<int> onSelected;
  final bool vertical;

  const NavigationPill({
    super.key,
    required this.index,
    required this.tasksTab,
    required this.hidden,
    required this.onSelected,
    this.vertical = false,
  });

  /// Settings, after the screens [AppScreen] names.
  static final _settings = AppScreen.values.length;

  static bool _isView(int i) => taskViews.any((v) => v.index == i);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    // Whether there is anything, and nothing else: watching the whole
    // provider rebuilt the bar on every change to every task.
    final overdue = context.select<TaskProvider, bool>(
      (p) => p.allOverdue.isNotEmpty,
    );
    // Each tab as the page it opens and the item it draws; the Tasks tab
    // stands for all three views and is lit on any of them.
    final tabs = <(int, ScreenItem)>[
      if (tasksTab case final views?) (views, tasksItem),
      for (final screen in standaloneTabs)
        if (!hidden.contains(screen)) (screen.index, screenItems[screen.index]),
      (_settings, screenItems[_settings]),
    ];
    bool lit(int page) => page == index || (_isView(page) && _isView(index));
    // The overdue backlog is Schedule's, so the dot goes on the Tasks tab —
    // or on the calendar, where the overdue days are, when Schedule is out.
    bool late(int page) => !hidden.contains(AppScreen.schedule)
        ? _isView(page)
        : page == AppScreen.calendar.index;
    final at = tabs.indexWhere((tab) => lit(tab.$1));
    final track = LayoutBuilder(
      builder: (context, box) {
        final extent = (vertical ? box.maxHeight : box.maxWidth) / tabs.length;
        return Stack(
          children: [
            if (at >= 0)
              AnimatedPositioned(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : tabMotionTime,
                curve: navigationMotionCurve,
                left: vertical ? 0 : extent * at,
                top: vertical ? extent * at : 0,
                height: vertical ? extent : box.maxHeight,
                width: vertical ? box.maxWidth : extent,
                // Its own surface, so it can be given a colour and
                // effects apart from the bar's. A glass reads its own
                // copy of the screen, not the shell's: it lies over the
                // bar, and overlapping filters on one copy draw only one.
                child: BackdropGroup(
                  // Inset only the highlight. The full tab stays tappable.
                  child: Padding(
                    padding: vertical
                        ? EdgeInsets.zero
                        : const EdgeInsets.all(BarRoom.selectionInset),
                    child: SurfaceBox(
                      surface: vertical
                          ? Surface.islandSelection
                          : Surface.selection,
                      radius: vertical
                          ? Desk.sidebarRadius
                          : BorderRadius.circular(BarRoom.pill / 2),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            Flex(
              direction: vertical ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (page, item) in tabs)
                  Expanded(
                    key: ValueKey(item),
                    child: _Tab(
                      item: item,
                      labelSize: (extent * 0.18).clamp(10.5, 12.5),
                      vertical: vertical,
                      selected: lit(page),
                      dot: overdue && late(page),
                      onTap: () => onSelected(page),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
    if (vertical) {
      // Draw the same inset tile as the projects under the menu.
      const tile = Desk.sidebar - 2 * Desk.sidebarInset;
      return SizedBox(width: tile, height: tile * tabs.length, child: track);
    }

    // Solid as built; given a blur, it reads the shell's one copy of the
    // screen, as the plus and the screens' heads do.
    return sharingCopy(
      context,
      SurfaceBox(
        surface: Surface.bar,
        opaqueBackdrop: true,
        radius: BorderRadius.circular(BarRoom.pill / 2),
        colour: BarRoom.tint(p),
        rim: BarRoom.tabOutline(p, Look.current),
        child: track,
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  final ScreenItem item;
  final double labelSize;
  final bool selected;
  final bool vertical;

  /// Something is overdue: the one thing worth pulling the user back to a
  /// screen they are not on.
  final bool dot;
  final VoidCallback onTap;

  const _Tab({
    required this.item,
    required this.labelSize,
    required this.selected,
    required this.vertical,
    required this.dot,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = item.label(S.of(context));
    final glyph = NavigationIcon(
      item: item,
      selected: selected,
      size: vertical ? 24 : 26,
      sidebar: vertical,
      animate: true,
      builder: (icon, color) {
        final marked = Stack(
          clipBehavior: Clip.none,
          children: [
            icon,
            if (dot)
              Positioned(
                top: -2,
                right: -4,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: AppColors.overdue,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        );
        if (vertical) return Center(child: marked);
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            marked,
            const SizedBox(height: 2),
            // Keep the icons level even when a long name scales down.
            Flexible(
              child: SizedBox(
                height:
                    MediaQuery.textScalerOf(context).scale(labelSize) * 1.15,
                width: double.infinity,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      color: color,
                      fontSize: labelSize,
                      height: 1.15,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    return Semantics(
      button: true,
      selected: selected,
      child: vertical
          ? Tooltip(
              message: label,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: Desk.sidebarRadius,
                  onTap: onTap,
                  child: glyph,
                ),
              ),
            )
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
              child: Padding(
                // Leave room for the curve beside the ends of long labels.
                padding: const EdgeInsets.symmetric(
                  horizontal: BarRoom.selectionInset + 5,
                  vertical: BarRoom.selectionInset,
                ),
                child: glyph,
              ),
            ),
    );
  }
}
