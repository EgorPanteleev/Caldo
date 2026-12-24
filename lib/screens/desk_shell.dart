import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/navigation_icon.dart';
import '../widgets/navigation_items.dart';
import '../widgets/task_views.dart';
import 'task_edit_screen.dart';

/// Identifies the wide layout's sidebar, and the panel a form opens in.
const deskSidebarKey = Key('desk-sidebar');
const deskFormKey = Key('desk-form');

/// The app tabs share the same rail on every wide screen.
class DeskSidebar extends StatelessWidget {
  final int index;
  final int? tasksTab;
  final ValueChanged<int> onSelected;

  const DeskSidebar({
    super.key,
    required this.index,
    required this.tasksTab,
    required this.onSelected,
  });

  static final _settings = AppScreen.values.length;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final hidden = context.select<SettingsProvider, Set<AppScreen>>(
      (s) => s.hiddenScreens,
    );

    Widget tab(int page, ScreenItem item, {required bool selected}) {
      final colour = selected ? p.text : p.muted;
      final radius = BorderRadius.circular(18);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
        child: Stack(
          children: [
            // Keep the focusable tab mounted when its selection changes.
            Positioned.fill(
              child: selected
                  ? SurfaceBox(
                      surface: Surface.selection,
                      radius: radius,
                      child: const SizedBox.expand(),
                    )
                  : const SizedBox.shrink(),
            ),
            Semantics(
              button: true,
              selected: selected,
              child: Material(
                type: MaterialType.transparency,
                borderRadius: radius,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onSelected(page),
                  overlayColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.pressed) ||
                        states.contains(WidgetState.focused)) {
                      return p.text.withValues(alpha: 0.16);
                    }
                    if (states.contains(WidgetState.hovered)) {
                      return p.text.withValues(alpha: 0.08);
                    }
                    return null;
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    child: Row(
                      children: [
                        SizedBox.square(
                          dimension: 22,
                          child: NavigationIcon(item: item, selected: selected),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            item.label(s),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colour,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SizedBox(
      key: deskSidebarKey,
      width: Desk.sidebar - Desk.sidebarGap,
      height: double.infinity,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(10, 10, 0, 10),
        child: SurfaceBox(
          surface: Surface.sidebar,
          radius: BorderRadius.circular(20),
          rim: BorderSide(color: p.border),
          child: FocusTraversalGroup(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (tasksTab case final page?)
                    tab(
                      page,
                      tasksItem,
                      selected: taskViews.any((view) => view.index == index),
                    ),
                  for (final screen in standaloneTabs)
                    if (!hidden.contains(screen))
                      tab(
                        screen.index,
                        screenItems[screen.index],
                        selected: screen.index == index,
                      ),
                  tab(
                    _settings,
                    screenItems[_settings],
                    selected: _settings == index,
                  ),
                ],
              ),
            ),
          ),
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
