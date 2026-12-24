import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/app_screen.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../widgets/background_surface.dart';
import '../widgets/control_motion.dart';
import '../widgets/desk.dart';
import '../widgets/navigation_pill.dart';
import '../widgets/popups.dart';
import 'task_edit_screen.dart';

/// Identifies the wide layout's sidebar, and the panel a form opens in.
const deskSidebarKey = Key('desk-sidebar');
const deskFormKey = Key('desk-form');

/// Open above the project column, so the list, split and draft stay put.
class DeskSidebar extends DimmedPopupRoute<int> {
  final Set<AppScreen> hidden;
  final int index;
  final int? tasksTab;

  DeskSidebar({
    required BuildContext context,
    required this.hidden,
    required this.index,
    required this.tasksTab,
  }) : barrierLabel = MaterialLocalizations.of(
         context,
       ).modalBarrierDismissLabel,
       transitionDuration = controlMotionOf(context),
       super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  @override
  final String barrierLabel;

  @override
  final Duration transitionDuration;

  @override
  bool get barrierDismissible => true;

  @override
  Color get builtDim => Colors.black38;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final navigator = Navigator.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: SlideTransition(
        textDirection: Directionality.of(context),
        position: Tween(
          begin: const Offset(-1, 0),
          end: Offset.zero,
        ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
        child: SizedBox(
          key: deskSidebarKey,
          width: Desk.sidebar,
          height: double.infinity,
          child: SurfaceBox(
            surface: Surface.sidebar,
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 8),
                      child: CloseButton(
                        color: AppTheme.of(context).muted,
                        onPressed: () => navigator.pop(),
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: NavigationPill(
                          vertical: true,
                          index: index,
                          tasksTab: tasksTab,
                          hidden: hidden,
                          onSelected: (page) => navigator.pop(page),
                        ),
                      ),
                    ),
                  ],
                ),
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
