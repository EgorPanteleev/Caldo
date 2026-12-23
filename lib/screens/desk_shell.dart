import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/task_list.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/groups.dart';
import '../widgets/navigation_icon.dart';
import '../widgets/navigation_items.dart';
import '../widgets/bar_room.dart' show BarRoom;
import '../widgets/task_views.dart';
import 'task_edit_screen.dart';

/// Identifies the wide layout's sidebar, and the panel a form opens in.
const deskSidebarKey = Key('desk-sidebar');
const deskFormKey = Key('desk-form');

/// What stands down the left of the wide layout: the way to a new task and
/// to search, the screens, and the groups.
///
/// The phone's tabs stand on end, with the three task views under Tasks
/// and room to give overdue tasks a count. Groups share a single list.
class DeskSidebar extends StatelessWidget {
  final int index;
  final int? tasksTab;
  final ValueChanged<int> onSelected;
  final VoidCallback onNew;
  final VoidCallback onSearch;

  const DeskSidebar({
    super.key,
    required this.index,
    required this.tasksTab,
    required this.onSelected,
    required this.onNew,
    required this.onSearch,
  });

  /// Settings, after the screens [AppScreen] names.
  static final _settings = AppScreen.values.length;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final hidden = context.select<SettingsProvider, Set<AppScreen>>(
      (s) => s.hiddenScreens,
    );
    final tabsOnly = index == AppScreen.agents.index;

    Widget section(int page, ScreenItem item, {bool? selected, int? count}) {
      final active = selected ?? index == page;
      return _SideItem(
        navigationIcon: NavigationIcon(item: item, selected: active),
        label: item.label(s),
        wrapLabel: tabsOnly,
        selected: active,
        badge: count,
        onTap: () => onSelected(page),
      );
    }

    final selectedView = taskViews.any((view) => view.index == index);
    if (tabsOnly) {
      return _panel(
        p,
        width: 164,
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (tasksTab case final page?) section(page, tasksItem),
              for (final screen in standaloneTabs)
                if (!hidden.contains(screen))
                  section(screen.index, screenItems[screen.index]),
              section(_settings, screenItems[_settings]),
            ],
          ),
        ),
      );
    }

    final overdue = context.select<TaskProvider, int>(
      (p) => p.allOverdue.length,
    );
    final showOverdueOnTasks = !hidden.contains(AppScreen.schedule);
    final badge = overdue > 0 ? overdue : null;
    final navigation = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Caldo',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                Dates.longDay(DateTime.now()),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
          child: _NewTask(onTap: onNew),
        ),
        _SideItem(
          icon: Icons.search_rounded,
          label: s.search,
          hint: 'Ctrl F',
          onTap: onSearch,
        ),
        const SizedBox(height: 5),
        if (tasksTab case final page?) ...[
          section(
            page,
            tasksItem,
            selected: selectedView,
            count: showOverdueOnTasks ? badge : null,
          ),
          for (final view in taskViews)
            if (!hidden.contains(view))
              _SideItem(
                label: TaskViews.label(s, view),
                selected: index == view.index,
                nested: true,
                selectionSurface: Surface.chips,
                onTap: () => onSelected(view.index),
              ),
        ],
        for (final screen in standaloneTabs)
          if (!hidden.contains(screen))
            section(
              screen.index,
              screenItems[screen.index],
              count: screen == AppScreen.calendar && !showOverdueOnTasks
                  ? badge
                  : null,
            ),
      ],
    );
    return _panel(
      p,
      width: Desk.sidebar,
      child: LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              // Leave room to scroll groups and reach Settings when a
              // short window or larger text fills the navigation.
              constraints: BoxConstraints(
                maxHeight: math.max(0, box.maxHeight - 150),
              ),
              child: SingleChildScrollView(primary: false, child: navigation),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: _Groups(
                // A group picked from a screen that does not go by groups
                // goes to one that does: the click was to see its tasks.
                onPicked: () {
                  if (index > AppScreen.board.index) {
                    onSelected(
                      AppScreen.values
                          .firstWhere((s) => !hidden.contains(s))
                          .index,
                    );
                  }
                },
              ),
            ),
            Divider(height: 1, indent: 18, endIndent: 18, color: p.border),
            const SizedBox(height: 6),
            section(_settings, screenItems[_settings]),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _panel(
    AppPalette palette, {
    required double width,
    required Widget child,
  }) => SizedBox(
    key: deskSidebarKey,
    width: width,
    height: double.infinity,
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 10, 4, 10),
      child: SurfaceBox(
        surface: Surface.sidebar,
        radius: BorderRadius.circular(20),
        rim: BorderSide(color: palette.border),
        child: FocusTraversalGroup(child: child),
      ),
    ),
  );
}

/// Identifies the sidebar's New task button.
const deskNewTaskKey = Key('desk-new-task');

/// The phone plus's pill and rim, with a label and shortcut where they fit.
class _NewTask extends StatelessWidget {
  final VoidCallback onTap;

  const _NewTask({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final radius = BorderRadius.circular(24);
    return SurfaceBox(
      key: deskNewTaskKey,
      surface: Surface.actionBars,
      radius: radius,
      rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          overlayColor: _pointerInk(p),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Icon(Icons.add_rounded, size: 21, color: p.text),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    S.of(context).newTask,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const _KeyHint('Ctrl N'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

WidgetStateProperty<Color?> _pointerInk(AppPalette palette) =>
    WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.focused)) {
        return palette.text.withValues(alpha: 0.16);
      }
      if (states.contains(WidgetState.hovered)) {
        return palette.text.withValues(alpha: 0.08);
      }
      return null;
    });

class _KeyHint extends StatelessWidget {
  final String label;

  const _KeyHint(this.label);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: p.muted.withValues(alpha: 0.34)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: Text(label, style: TextStyle(color: p.muted, fontSize: 11)),
      ),
    );
  }
}

/// A tab, task view or group in the sidebar. The picked tab and group use
/// the same surfaces as the phone bar and group island.
class _SideItem extends StatelessWidget {
  final IconData? icon;
  final Widget? navigationIcon;

  /// A group's colour, drawn as a dot where the icon would be.
  final Color? dot;
  final String label;
  final bool wrapLabel;
  final bool selected;
  final bool nested;
  final Surface selectionSurface;
  final int? badge;
  final String? hint;
  final Widget? trailing;
  final VoidCallback onTap;
  final VoidCallback? onSecondaryTap;

  const _SideItem({
    this.icon,
    this.navigationIcon,
    this.dot,
    required this.label,
    this.wrapLabel = false,
    this.selected = false,
    this.nested = false,
    this.selectionSurface = Surface.selection,
    this.badge,
    this.hint,
    this.trailing,
    required this.onTap,
    this.onSecondaryTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final colour = selected ? p.text : p.muted;
    final radius = BorderRadius.circular(18);
    final item = Semantics(
      button: true,
      selected: selected,
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onSecondaryTap: onSecondaryTap,
          overlayColor: _pointerInk(p),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 11,
              vertical: nested ? 6 : 7,
            ),
            child: Row(
              children: [
                if (!nested) ...[
                  SizedBox(
                    width: 22,
                    height: 22,
                    child:
                        navigationIcon ??
                        (dot == null
                            ? Icon(icon, size: 20, color: colour)
                            : Center(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: dot,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const SizedBox.square(dimension: 9),
                                ),
                              )),
                  ),
                  const SizedBox(width: 9),
                ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: wrapLabel ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colour,
                      fontSize: nested ? 13 : 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (hint case final shortcut?) _KeyHint(shortcut),
                if (badge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.overdue.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$badge',
                      style: TextStyle(
                        color: AppColors.overdue,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(nested ? 49 : 10, 1, 10, 1),
      child: Stack(
        children: [
          // Keep the focusable row mounted as its pill comes and goes.
          Positioned.fill(
            child: selected
                ? SurfaceBox(
                    surface: selectionSurface,
                    radius: radius,
                    child: const SizedBox.expand(),
                  )
                : const SizedBox.shrink(),
          ),
          item,
        ],
      ),
    );
  }
}

/// Identifies the sidebar's list of groups.
const deskGroupsKey = Key('desk-groups');

/// The groups, down the sidebar: All, then each in the order the user has
/// put them in, and a plus beside the heading for a new one.
///
/// A click shows that group alone on Schedule, the calendar and the board;
/// a drag carries one to another place in the order; and the pencil that
/// comes up under the pointer, or a right click, opens it to be renamed,
/// recoloured or deleted — what a long press let go of does on the phone's
/// row of chips, where there is no pointer to hover and no second button.
class _Groups extends StatelessWidget {
  final VoidCallback onPicked;

  const _Groups({required this.onPicked});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final lists = context.select<TaskProvider, List<TaskList>>((t) => t.lists);
    final shown = context.select<TaskProvider, int?>((t) => t.group);
    final tasks = context.read<TaskProvider>();

    void show(int? id) {
      tasks.showGroup(id);
      onPicked();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 8, 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s.sectionGroups,
                  style: TextStyle(
                    color: p.faint,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(Icons.add, size: 18, color: p.muted),
                tooltip: s.newGroup,
                visualDensity: VisualDensity.compact,
                onPressed: () async {
                  final made = await showGroupSheet(context);
                  if (made != null) show(made.id);
                },
              ),
            ],
          ),
        ),
        _SideItem(
          icon: Icons.all_inbox_outlined,
          label: s.allGroups,
          selected: shown == null,
          selectionSurface: Surface.chips,
          onTap: () => show(null),
        ),
        Expanded(
          child: ReorderableListView.builder(
            key: deskGroupsKey,
            padding: const EdgeInsets.only(bottom: 8),
            buildDefaultDragHandles: false,
            // Lifted as a card is: a little larger, and nothing under it.
            proxyDecorator: (child, _, animation) => AnimatedBuilder(
              animation: animation,
              builder: (_, child) => Transform.scale(
                scale: 1 + 0.03 * Curves.easeOut.transform(animation.value),
                child: child,
              ),
              child: Material(type: MaterialType.transparency, child: child),
            ),
            onReorder: (from, to) {
              if (to > from) to--;
              if (to == from) return;
              final ordered = [...lists];
              ordered.insert(to, ordered.removeAt(from));
              tasks.reorderLists(ordered);
            },
            itemCount: lists.length,
            itemBuilder: (context, i) {
              final list = lists[i];
              void edit() => showGroupSheet(context, group: list);
              return pickUpListener(
                context,
                key: ValueKey(list.id),
                index: i,
                child: _Hovered(
                  builder: (context, over) => _SideItem(
                    dot: list.style.color,
                    label: groupLabel(context, list),
                    selected: shown == list.id,
                    selectionSurface: Surface.chips,
                    onTap: () => show(list.id),
                    onSecondaryTap: edit,
                    trailing: over
                        ? _Pencil(tooltip: s.editGroup, onTap: edit)
                        : null,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Builds [builder] again as the pointer comes over it and goes.
class _Hovered extends StatefulWidget {
  final Widget Function(BuildContext context, bool over) builder;

  const _Hovered({required this.builder});

  @override
  State<_Hovered> createState() => _HoveredState();
}

class _HoveredState extends State<_Hovered> {
  bool _over = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _over = true),
      onExit: (_) => setState(() => _over = false),
      child: widget.builder(context, _over),
    );
  }
}

/// The pencil at the end of a group under the pointer. Small, so the row
/// keeps its height whether or not it is there.
class _Pencil extends StatelessWidget {
  final String tooltip;
  final VoidCallback onTap;

  const _Pencil({required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Icon(Icons.edit_outlined, size: 16, color: p.muted),
        ),
      ),
    );
  }
}

/// A task's form, down the right of the wide layout ([TaskPanel]).
///
/// It comes in from the edge over whatever is there — the calendar's day,
/// which is its width, or the room the other screens make for it — rather
/// than taking the window: what it was opened from stays on show and can
/// still be read, scrolled and ticked beside it. A click on another task
/// swaps the form for that one's, unless this one has changes in it.
class DeskFormPanel extends StatefulWidget {
  const DeskFormPanel({super.key});

  @override
  State<DeskFormPanel> createState() => _DeskFormPanelState();
}

class _DeskFormPanelState extends State<DeskFormPanel>
    with SingleTickerProviderStateMixin {
  /// The form on show — kept, once closed, for as long as it takes to go.
  FormRequest? _shown = TaskPanel.instance.request;

  late final AnimationController _slide;
  late final CurvedAnimation _eased;

  @override
  void initState() {
    super.initState();
    // Made here rather than when first asked for: with no form ever opened
    // the first to ask would be `dispose`, by when it is too late to make
    // a ticker.
    _slide = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
      value: _shown == null ? 0 : 1,
    )..addStatusListener(_onSlide);
    _eased = CurvedAnimation(
      parent: _slide,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    TaskPanel.instance.addListener(_changed);
  }

  @override
  void dispose() {
    TaskPanel.instance.removeListener(_changed);
    _eased.dispose();
    _slide.dispose();
    super.dispose();
  }

  void _changed() {
    final request = TaskPanel.instance.request;
    if (request == null) {
      _slide.reverse();
    } else {
      setState(() => _shown = request);
      _slide.forward();
    }
  }

  void _onSlide(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() => _shown = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    if (shown == null) return const SizedBox.shrink();
    final p = AppTheme.of(context);
    return LayoutBuilder(
      builder: (context, box) => SlideTransition(
        position: Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(_eased),
        child: Container(
          key: deskFormKey,
          width: math.min(Desk.side, box.maxWidth),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: p.border)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 24,
                offset: const Offset(-6, 0),
              ),
            ],
          ),
          // A form of its own for each thing opened, so one task's fields
          // are never left standing under another's name.
          child: SurfaceBox(
            // One of the side panels, with the sidebar; built in the
            // ground's black, which it keeps until theirs is set.
            surface: Surface.sidebar,
            colour:
                Look.current.colourSet(
                  Surface.sidebar,
                  Theme.of(context).brightness,
                )
                ? null
                : p.bg,
            child: TaskEditScreen(
              key: ObjectKey(shown),
              task: shown.task,
              initialDate: shown.date,
              parent: shown.parent,
              inPanel: true,
            ),
          ),
        ),
      ),
    );
  }
}
