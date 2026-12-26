import 'package:caldo_worker/models/task.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/task_list.dart';
import '../providers/task_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'desk.dart';
import 'put_off.dart';
import 'sliver_surface.dart';
import 'scroll_glass.dart';
import 'surface_box.dart';
import 'task_card.dart';
import 'tick_off.dart';

/// The reorderable lists keep their own repaint boundaries. Headings and
/// dividers need one of their own to replay the same picture on scroll.
class DayGlassRow extends StatelessWidget {
  final Widget child;
  final bool standalone;
  const DayGlassRow({super.key, required this.child, this.standalone = false});

  @override
  Widget build(BuildContext context) {
    // A card being carried in the overlay has left the list.
    if (Scrollable.maybeOf(context) == null) return child;
    final row = GlassRow(replay: true, child: child);
    return standalone ? RepaintBoundary(child: row) : row;
  }
}

/// One rounded panel behind the day's rows. The heading and the space
/// below the rows stay on the screen background.
class DayTaskPanel extends StatelessWidget {
  final List<Widget> rows;
  final bool _slivers;
  final BackdropKey? backgroundCopy;
  final double bottom;

  const DayTaskPanel.slivers({
    super.key,
    required this.rows,
    this.backgroundCopy,
    this.bottom = 0,
  }) : _slivers = true;

  const DayTaskPanel({super.key, required this.rows})
    : _slivers = false,
      backgroundCopy = null,
      bottom = 0;

  @override
  Widget build(BuildContext context) {
    final margin = TaskCard.dayMarginOf(context);
    final radius = BorderRadius.circular(TaskCard.radius);
    final colour = AppTheme.of(context).panel;
    const inset = EdgeInsets.symmetric(vertical: 4);
    if (_slivers) {
      return SliverPadding(
        padding: margin.copyWith(bottom: margin.bottom + bottom),
        sliver: SliverSurface(
          surface: Surface.panel,
          colour: colour,
          radius: radius,
          backgroundCopy: backgroundCopy,
          sliver: SliverPadding(
            padding: inset,
            sliver: SliverMainAxisGroup(slivers: rows),
          ),
        ),
      );
    }
    return Padding(
      padding: margin,
      child: SurfaceBox(
        surface: Surface.panel,
        colour: colour,
        radius: radius,
        child: Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );
  }
}

/// The same task on Schedule, in a Calendar day or above its hours.
class DayTaskRow extends StatelessWidget {
  final Task task;
  final TaskList? list;
  final ValueChanged<Task> onOpen;
  final bool fromOverdue;

  /// A swipe to the right turns the page under a Calendar row.
  final bool inPager;

  const DayTaskRow({
    super.key,
    required this.task,
    required this.list,
    required this.onOpen,
    this.fromOverdue = false,
    this.inPager = false,
  });

  @override
  Widget build(BuildContext context) {
    final row = AsShown(
      task: task,
      builder: (context, shown) {
        final provider = context.read<TaskProvider>();
        return TaskCard(
          task: shown,
          list: list,
          schedule: true,
          onTap: () => onOpen(task),
          // Use the row's context inside the day's UndoScope.
          onToggle: () => tickOff(context, shown),
          ticking: provider.isTicking(task),
          leaving: provider.isLeaving(task, fromOverdue: fromOverdue),
        );
      },
    );
    // On a wide desktop these actions live in the right-click menu.
    return Desk.wideOf(context)
        ? row
        : PutOff(task: task, leftOnly: inPager, child: row);
  }
}
