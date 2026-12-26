import 'package:caldo_worker/models/task.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/task_list.dart';
import '../providers/task_provider.dart';
import 'desk.dart';
import 'put_off.dart';
import 'task_card.dart';
import 'tick_off.dart';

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
