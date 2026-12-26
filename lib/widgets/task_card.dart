import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../data/holidays.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import '../providers/task_provider.dart';
import '../services/device_calendars.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../theme/tweaks.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import 'attachments_field.dart' show AttachmentMark;
import 'selection.dart';
import 'special_days.dart';
import 'surface_box.dart';
import 'task_menu.dart';

/// A task's checkbox, title and details. On Schedule the rows share a
/// day panel. Elsewhere each card's glass is tinted over the surface
/// it sits on.
class TaskCard extends StatelessWidget {
  /// The room a card leaves around itself, and the corners it is cut to.
  /// Out here because a card being carried is backed in its own shape, and
  /// two places guessing at the same rectangle would drift.
  static const margin = EdgeInsets.fromLTRB(12, 0, 12, 8);

  /// As Settings › Appearance › Surfaces cuts them; 14 as built.
  static double get radius => Look.current.corners;

  /// How much of a card's colour is laid over the ground: 30%. Picked from pictures
  /// ("richer") over 22% under an 8% veil, which read as greyish.
  static const ink = 0.30;

  /// What is left of the ink once a task is done: 9.45%, a sinking most
  /// of the way back into the ground. Raised from 7% from the Debug
  /// sliders (1.35×).
  static const doneInk = 0.0945;

  /// What the look and the Debug sliders make of a card's [ink].
  static double inkOf(double ink) =>
      (ink * Look.current.cardInk * Tweaks.cardInk).clamp(0, 1);

  /// Likewise of a done card's.
  static double doneInkOf(double ink) =>
      (ink * Look.current.doneInk * Tweaks.doneInk).clamp(0, 1);

  /// The rim round a card of [colour]: the colour itself, faint once done.
  /// 56% (18% done), taken down from 70% from the Debug sliders (0.8×).
  static Color rimOf(Color colour, {bool faded = false}) => colour.withValues(
    alpha: ((faded ? 0.176 : 0.56) * Look.current.cardRim * Tweaks.cardRim)
        .clamp(0, 1),
  );

  /// Fill and rim for a card that is not a task's (a holiday, a phone
  /// event), so it stands among them as one of them.
  static CardPane paneOf(Color colour) =>
      CardPane(ink: colour.withValues(alpha: inkOf(ink)));
  static BoxDecoration rimDecoration(Color colour) => BoxDecoration(
    border: Border.all(color: rimOf(colour), width: 1.5),
    borderRadius: BorderRadius.circular(radius),
  );

  final Task task;
  final TaskList? list;
  final VoidCallback onTap;

  /// Null where a long press belongs to something else — a list that can be
  /// dragged into a new order takes it to start the drag.
  final VoidCallback? onLongPress;
  final VoidCallback onToggle;

  /// Set while the card's tick has been drawn but the card is not yet
  /// crossed out: the tick answers the tap at once, and being crossed out
  /// follows a beat later (`TaskProvider.linger`).
  final bool ticking;

  /// Set when the card's task is leaving the run it is in — a done task out
  /// of the overdue backlog, a repeating one on to its next date: it fades,
  /// and the gap it leaves closes, before the run is read back
  /// (`TaskProvider.toggleDone`).
  final bool leaving;

  /// One line instead of two: the title, and when it is due at the far end
  /// of it. For the day card over the opened month, which has half a screen
  /// to say a day in, and at two lines a card a day of six tasks filled all
  /// of it.
  final bool dense;

  /// A row on the Schedule panel, which paints the shared background.
  final bool schedule;

  const TaskCard({
    super.key,
    required this.task,
    this.list,
    required this.onTap,
    this.onLongPress,
    required this.onToggle,
    this.ticking = false,
    this.leaving = false,
    this.dense = false,
    this.schedule = false,
  });

  /// The padding inside a card, and a dense one's.
  static const _inside = EdgeInsets.fromLTRB(14, 12, 14, 12);
  static const _insideDense = EdgeInsets.fromLTRB(14, 9, 14, 9);

  String _when(S s, bool h24) {
    final due = task.due;
    if (due == null) return s.noDate;
    if (!task.hasTime) return s.allDay;
    final end = task.end;
    final from = Dates.time(due, h24: h24);
    return end == null ? from : '$from – ${Dates.time(end, h24: h24)}';
  }

  @override
  Widget build(BuildContext context) {
    final selection = Selection.maybeOf(context);
    if (selection == null) return _build(context, null);
    return Selector<Selection, (bool, bool)>(
      selector: (_, selection) => (selection.active, selection.has(task)),
      builder: (context, _, _) => _build(context, selection),
    );
  }

  /// While anything is picked out ([selection] active), a tap anywhere on
  /// the card — its tick included — picks it out or puts it back, and what
  /// is picked out is lit in its colour: ticking a card off or opening it by mistake,
  /// halfway through gathering several, would be the wrong thing to have
  /// happen.
  Widget _build(BuildContext context, Selection? selection) {
    final p = AppTheme.of(context);
    final selecting = selection?.active ?? false;
    final picked = selection?.has(task) ?? false;
    // At a keyboard, Ctrl and a click picks a card out, as it does a file:
    // the long press that does it on a phone is the mouse's drag.
    void open() =>
        selection != null &&
            onDesktop &&
            HardwareKeyboard.instance.isControlPressed
        ? selection.toggle(task)
        : this.onTap();
    final onTap = selecting ? () => selection!.toggle(task) : open;
    final onToggle = selecting ? onTap : this.onToggle;
    final color = colorOfTask(
      task,
      list,
      fallback: AppTheme.accentOf(context).color,
    );
    // Crossed out once the tick has been seen, not with it.
    final faded = task.done && !ticking;
    final title = AnimatedDefaultTextStyle(
      duration: _settle,
      curve: Curves.easeOut,
      style: TextStyle(
        color: faded ? p.faint : p.text,
        fontSize: schedule ? _ScheduleRow.titleSize : (dense ? 15 : 15.5),
        fontWeight: FontWeight.w500,
        decoration: faded ? TextDecoration.lineThrough : null,
        decorationColor: p.faint,
      ),
      child: Text(
        task.title,
        maxLines: dense ? 1 : 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
    final flag = task.priority == Priority.none
        ? null
        : Icon(Icons.flag, size: 16, color: priorityColor(task.priority));
    // An agent's word on where it stands says more than In progress.
    final agentStands = task.done ? null : task.agentState;
    final started = task.stage == Stage.inProgress && agentStands == null
        ? const InProgressBadge()
        : null;

    Widget fullHead(Widget tick, Widget? count) {
      final s = S.of(context);
      final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
      // A single time lines up on the right. Keep ranges and larger
      // type under the title so they have the full line.
      final trailingTime =
          schedule &&
          task.hasTime &&
          task.due != null &&
          task.duration == null &&
          MediaQuery.textScalerOf(context).scale(15) <= 20;
      final timeColor = task.isOverdue ? AppColors.overdue : p.muted;
      final parent = Provider.of<TaskProvider?>(
        context,
        listen: false,
      )?.parentTitleOf(task);
      final subtitle = [
        if (!schedule || (task.hasTime && !trailingTime)) _when(s, h24),
        if (task.repeat != Repeat.none) s.repeatName(task.repeat),
        if (parent != null) '↳ ${parent.trim()}',
      ].join(' · ');
      final time = subtitle.isEmpty
          ? null
          : Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: trailingTime ? p.muted : timeColor,
                fontSize: 12.5,
              ),
            );
      final attachment = task.attachments.isEmpty
          ? null
          : AttachmentMark(count: task.attachments.length, color: p.muted);
      final agentLabel = ClaudeMark.of(task);
      final agent = agentLabel == null
          ? null
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: ClaudeMark(
                label: agentLabel,
                color: p.muted,
                state: agentStands,
              ),
            );
      final details = [?started, ?time, ?attachment, ?agent, ?count];
      if (schedule) {
        return _ScheduleRow(
          leading: tick,
          title: title,
          details: details,
          flag: flag,
          time: trailingTime
              ? Text(
                  _when(s, h24),
                  style: TextStyle(color: timeColor, fontSize: 15),
                )
              : null,
          tint: task.done ? null : color,
        );
      }
      return Row(
        children: [
          tick,
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      if (started != null) ...[
                        started,
                        const SizedBox(width: 8),
                      ],
                      if (time != null) Flexible(child: time),
                      if (attachment != null) ...[
                        const SizedBox(width: 8),
                        attachment,
                      ],
                      if (agent != null) ...[const SizedBox(width: 8), agent],
                      if (count != null) ...[const SizedBox(width: 10), count],
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (flag != null) ...[const SizedBox(width: 10), flag],
        ],
      );
    }

    final content = _WithChecklist(
      // Keyed by task: a reorderable list hands a card's state to
      // another task when it reorders, and a checklist left open
      // belongs to the task it was opened on.
      key: ValueKey(('checklist', task.id)),
      task: task,
      color: color,
      onTick: onToggle,
      // While tasks are being picked out the tick picks this one
      // out, which leaves nothing for its steps to hold back.
      holdsBack: !selecting,
      schedule: schedule,
      head: (tick, count) => dense
          ? Row(
              children: [
                tick,
                const SizedBox(width: 14),
                Expanded(child: title),
                if (started != null) ...[const SizedBox(width: 8), started],
                if (count != null) ...[const SizedBox(width: 8), count],
                const SizedBox(width: 10),
                // The time alone: the repeat rule is a mark, not
                // words, so a long rule cannot eat into the title.
                if (task.repeat != Repeat.none) ...[
                  Icon(Icons.repeat, size: 14, color: p.faint),
                  const SizedBox(width: 4),
                ],
                if (task.attachments.isNotEmpty) ...[
                  AttachmentMark(
                    count: task.attachments.length,
                    color: p.faint,
                  ),
                  const SizedBox(width: 4),
                ],
                if (task.claude != null || task.agent != null) ...[
                  Icon(
                    Icons.auto_awesome,
                    size: 14,
                    color: agentStands == null
                        ? p.faint
                        : ClaudeMark.colourOf(p, agentStands),
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  _when(
                    S.of(context),
                    MediaQuery.alwaysUse24HourFormatOf(context),
                  ),
                  maxLines: 1,
                  style: TextStyle(
                    color: task.isOverdue ? AppColors.overdue : p.muted,
                    fontSize: 12.5,
                  ),
                ),
                if (flag != null) ...[const SizedBox(width: 8), flag],
              ],
            )
          : fullHead(tick, count),
    );

    final surface = schedule
        ? AnimatedContainer(
            duration: _settle,
            curve: Curves.easeOut,
            padding: _ScheduleRow.padding,
            decoration: BoxDecoration(
              color: picked ? p.panelHi : Colors.transparent,
              borderRadius: BorderRadius.circular(radius),
            ),
            child: content,
          )
        : AnimatedContainer(
            // Ticked off, a card sinks over a moment rather than between two
            // frames: the point of the gesture is seeing it happen.
            duration: _settle,
            curve: Curves.easeOut,
            padding: dense ? _insideDense : _inside,
            decoration: CardPane(
              // A done task sinks most of the way back into the ground rather
              // than keeping its place in the run.
              ink: color.withValues(
                alpha: faded
                    ? TaskCard.doneInkOf(TaskCard.doneInk)
                    : TaskCard.inkOf(TaskCard.ink + (picked ? 0.1 : 0)),
              ),
              // A picked-out card is lit in its own colour: a soft glow
              // round it, outside only — under the translucent ink a
              // shadow would cloud the card itself.
              glow: color.withValues(alpha: picked ? 0.5 : 0),
            ),
            // The rim is the task's colour, the edge of the pane; picked
            // out, it is lifted towards white rather than turned white: a
            // white box round a violet card read as a frame put on it,
            // where this reads as the card itself lit up. In front rather
            // than a border of the card's own, which would take its width
            // out of what is inside and shift the title.
            foregroundDecoration: BoxDecoration(
              border: Border.all(
                color: picked
                    ? Color.lerp(color, Colors.white, 0.4)!
                    : TaskCard.rimOf(color, faded: faded),
                width: 1.5,
              ),
              borderRadius: BorderRadius.circular(TaskCard.radius),
            ),
            child: content,
          );
    final hitArea = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        // A right click opens what can be done with it. Not while cards
        // are being picked out: those are dealt with together.
        onSecondaryTapUp: onDesktop && !selecting
            ? (details) => showTaskMenu(context, details.globalPosition, task)
            : null,
        borderRadius: BorderRadius.circular(radius),
        child: surface,
      ),
    );
    final card = schedule
        ? hitArea
        : Padding(
            padding: margin,
            child: CardGlass(child: hitArea),
          );

    return TweenAnimationBuilder<double>(
      tween: Tween(end: leaving ? 0.0 : 1.0),
      duration: _leave,
      curve: Curves.easeInOutCubic,
      child: card,
      // The card goes first and the gap after it: faded out over the first
      // half, while its height only closes over the whole. Both at once
      // read as the card being squashed rather than taken away.
      builder: (context, t, card) => ClipRect(
        // Only while it is going: at rest the clip would cut a picked-out
        // card's glow off flat along its top, where it has no margin.
        clipBehavior: t < 1 ? Clip.hardEdge : Clip.none,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: t,
          child: Opacity(opacity: (t * 2 - 1).clamp(0.0, 1.0), child: card),
        ),
      ),
    );
  }

  static Color priorityColor(Priority priority) => switch (priority) {
    Priority.high => AppColors.priorityHigh,
    Priority.medium => AppColors.priorityMedium,
    Priority.low => AppColors.priorityLow,
    Priority.none => const Color(0xFF9394A1),
  };
}

/// The content shared by tasks and holidays on a Schedule day panel.
class _ScheduleRow extends StatelessWidget {
  static const padding = EdgeInsets.fromLTRB(6, 6, 8, 6);
  static const titleSize = 16.0;

  final Widget leading;
  final Widget title;
  final List<Widget> details;
  final Widget? flag;
  final Widget? time;
  final Color? tint;

  const _ScheduleRow({
    required this.leading,
    required this.title,
    required this.details,
    this.flag,
    this.time,
    required this.tint,
  });

  // Stretch just the paint under the title. The focal point stays near
  // the checkbox and the gradient ends before the flag and time.
  Widget _fade() => SizedBox(
    width: 240,
    height: 44,
    child: FittedBox(
      fit: BoxFit.fill,
      child: AnimatedContainer(
        key: taskCardTintKey,
        duration: _settle,
        curve: Curves.easeOut,
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          gradient: tint == null
              ? null
              : RadialGradient(
                  focal: const AlignmentDirectional(-0.65, 0),
                  colors: [
                    tint!.withValues(alpha: 0.10),
                    tint!.withValues(alpha: 0),
                  ],
                  stops: const [0.20, 1],
                ),
        ),
      ),
    ),
  );

  Widget _content() => Row(
    children: [
      SizedBox.square(dimension: 44, child: leading),
      const SizedBox(width: 4),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            if (details.isNotEmpty) ...[
              const SizedBox(height: 3),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: details,
              ),
            ],
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Stack(
          alignment: AlignmentDirectional.centerStart,
          children: [_fade(), _content()],
        ),
      ),
      if (flag != null) ...[const SizedBox(width: 10), flag!],
      if (time != null) ...[
        const SizedBox(width: 10),
        time!,
        const SizedBox(width: 6),
      ],
    ],
  );
}

/// A holiday or phone calendar entry with the task row's spacing and tint.
class _ScheduleCalendarRow extends StatelessWidget {
  final Widget icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback? onTap;

  const _ScheduleCalendarRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final row = Padding(
      padding: _ScheduleRow.padding,
      child: _ScheduleRow(
        leading: icon,
        title: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: p.text,
            fontSize: _ScheduleRow.titleSize,
            fontWeight: FontWeight.w500,
          ),
        ),
        details: [
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.muted, fontSize: 12.5),
          ),
        ],
        tint: color,
      ),
    );
    if (onTap == null) return row;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(TaskCard.radius),
        onTap: onTap,
        child: row,
      ),
    );
  }
}

/// A card's checklist, when its task has one: how far through it is
/// ("2/5"), handed to [head] to put beside the line under the title, and the
/// list itself, opened under the title when the count is tapped — so a step
/// can be ticked without opening the task. Under the row rather than in it,
/// so the card's own tick stays beside the title instead of sinking to the
/// middle of a taller card.
///
/// The card's tick is made here too, because a checklist holds it back: a
/// task with steps still open is not ticked off by the first tap on it. The
/// tick shakes and the list opens, so what is left is in front of the reader,
/// and a tap while it is open ticks the task off anyway. A task was ticked
/// off with half its steps forgotten, and refusing outright would leave a
/// step that turned out not to matter standing in the way.
class _WithChecklist extends StatefulWidget {
  final Task task;
  final Color color;
  final VoidCallback onTick;

  /// Whether open steps hold the tick back at all.
  final bool holdsBack;
  final bool schedule;
  final Widget Function(Widget tick, Widget? count) head;

  const _WithChecklist({
    super.key,
    required this.task,
    required this.color,
    required this.onTick,
    required this.holdsBack,
    required this.schedule,
    required this.head,
  });

  @override
  State<_WithChecklist> createState() => _WithChecklistState();
}

class _WithChecklistState extends State<_WithChecklist> {
  bool _open = false;

  /// Counts the taps held back, so the tick shakes once for each.
  int _heldBack = 0;

  void _tick() {
    final task = widget.task;
    final left = task.subtasks.length - task.subtasksDone;
    if (widget.holdsBack && !task.done && left > 0 && !_open) {
      setState(() {
        _open = true;
        _heldBack++;
      });
      return;
    }
    widget.onTick();
  }

  void _toggle(int index) {
    HapticFeedback.selectionClick();
    final task = widget.task;
    final steps = [
      for (var i = 0; i < task.subtasks.length; i++)
        i == index
            ? task.subtasks[i].copyWith(done: !task.subtasks[i].done)
            : task.subtasks[i],
    ];
    context.read<TaskProvider>().update(task.copyWith(subtasks: steps));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final steps = widget.task.subtasks;
    final tick = _Tick(
      done: widget.task.done,
      color: widget.color,
      schedule: widget.schedule,
      shakes: _heldBack,
      onTap: _tick,
    );
    if (steps.isEmpty) return widget.head(tick, null);
    // A done card has sunk back into the ground, and its pill goes with it.
    final ink = widget.task.done ? p.muted : p.text;

    // A pill rather than a few muted characters: written the way the time
    // beside it is, the count read as one more fact about the task, and
    // nothing said it would open. Lifted out of the card in the text's own
    // colour so it reads as a control in light and dark alike, and lifted a
    // little further while the list is open.
    final count = GestureDetector(
      key: subtaskCountKey,
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _open = !_open);
      },
      behavior: HitTestBehavior.opaque,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          padding: const EdgeInsets.fromLTRB(7, 2, 4, 2),
          decoration: BoxDecoration(
            color: ink.withValues(alpha: _open ? 0.16 : 0.09),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.checklist_rounded, size: 14, color: ink),
              const SizedBox(width: 4),
              Text(
                '${widget.task.subtasksDone}/${steps.length}',
                style: TextStyle(
                  color: ink,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 1),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: Icon(Icons.expand_more, size: 16, color: ink),
              ),
            ],
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.head(tick, count),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  // Lined up with the title: past the tick and its gap.
                  padding: EdgeInsets.only(
                    left: widget.schedule ? 44 + 4 : 24 + 14,
                    top: 6,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < steps.length; i++)
                        _Step(
                          step: steps[i],
                          color: widget.color,
                          onTap: () => _toggle(i),
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

/// One line of a checklist opened in its card: a small tick in the task's
/// colour, the way the card's own tick is, and the step.
class _Step extends StatelessWidget {
  final Subtask step;
  final Color color;
  final VoidCallback onTap;

  const _Step({required this.step, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 17,
              height: 17,
              margin: const EdgeInsets.only(top: 1),
              decoration: BoxDecoration(
                color: step.done ? color : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: TaskCard.rimOf(color), width: 1.5),
              ),
              child: CustomPaint(
                painter: CheckMark(
                  progress: step.done ? 1 : 0,
                  color: ListStyle.markOn(color),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                step.title,
                style: TextStyle(
                  color: step.done ? p.faint : p.text,
                  fontSize: 14,
                  decoration: step.done ? TextDecoration.lineThrough : null,
                  decorationColor: p.faint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The checklist count on a card, which opens and closes its list.
const subtaskCountKey = Key('subtask-count');

/// How long a card takes to settle into its new state once it is ticked —
/// long enough to be seen as something happening, short enough that the run
/// it sits in is not left waiting on it. The list holds its reordering for
/// the same stretch, so the card is still under the finger that ticked it
/// while the tick is being drawn (`TaskProvider.toggleDone`).
const _settle = Duration(milliseconds: 240);

/// How long a ticked card takes to fade and close up the gap it leaves.
/// Matched to `TaskProvider.leave`, which waits that long before the run is
/// read back.
const _leave = Duration(milliseconds: 280);

/// The tappable tick on a card.
///
/// Ticking something off is the one gesture in this app worth watching
/// happen, so the mark is drawn rather than switched on: the square fills
/// and the stroke runs through it, over [_settle]. It used to appear whole
/// between two frames, which — with the card leaving for the done end of
/// the run in the same instant — meant the gesture had no moment at all.
///
/// Coming off, it goes in half the time and without the drawing: undoing is
/// a correction, and a correction should not be a flourish.
/// Says a task has been put in progress on the board, where every other
/// screen would otherwise show it as one more open task. Jira's status
/// lozenge, in Jira's blue for it: small capitals on a tint of their own
/// colour, so it reads as a status rather than as the task's colour.
/// A card's word that the task is handed to Claude, or sent to an agent,
/// and to which — and, once sent, where the agent stands with it, in the
/// colour the Agents tab gives its chat in that state.
class ClaudeMark extends StatelessWidget {
  final String label;
  final Color color;

  /// [Task.agentState], or null to say only what it went to.
  final String? state;

  const ClaudeMark({
    super.key,
    required this.label,
    required this.color,
    this.state,
  });

  /// What [task]'s mark says, if it has one: the watcher's model first.
  static String? of(Task task) => switch (task.claude) {
    final model? => ClaudeModels.name(model),
    null => task.agent,
  };

  /// The colour [state] is said in: at work green, held up on the user
  /// orange, answered as plain as text, failed red, waiting quiet.
  static Color colourOf(AppPalette p, String state) => switch (state) {
    AgentState.working => AppColors.holiday,
    AgentState.asking => AppColors.overdue,
    AgentState.review => p.text,
    AgentState.failed => AppColors.danger,
    _ => p.muted,
  };

  static String? nameOf(S s, String? state) => switch (state) {
    AgentState.waiting => s.agentWaiting,
    AgentState.working => s.agentWorking,
    AgentState.asking => s.agentAsking,
    AgentState.review => s.agentReview,
    AgentState.failed => s.agentFailed,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final stands = nameOf(S.of(context), state);
    final ink = state == null ? color : colourOf(AppTheme.of(context), state!);
    return Row(
      key: claudeMarkKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.auto_awesome, size: 13, color: ink),
        const SizedBox(width: 3),
        Flexible(
          child: Text.rich(
            TextSpan(
              text: label,
              style: TextStyle(color: color),
              children: [
                if (stands != null)
                  TextSpan(
                    text: ' · $stands',
                    style: TextStyle(color: ink, fontWeight: FontWeight.w600),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      ],
    );
  }
}

const claudeMarkKey = Key('claude-mark');

class InProgressBadge extends StatelessWidget {
  static Color get color => AppColors.inProgress;

  const InProgressBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        S.of(context).inProgress.toUpperCase(),
        maxLines: 1,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          height: 1.3,
        ),
      ),
    );
  }
}

class _Tick extends StatefulWidget {
  final bool done;
  final Color color;
  final bool schedule;

  /// Goes up by one each time a tap on the tick was held back, and the tick
  /// shakes its head once for each.
  final int shakes;
  final VoidCallback onTap;

  const _Tick({
    required this.done,
    required this.color,
    this.shakes = 0,
    required this.schedule,
    required this.onTap,
  });

  @override
  State<_Tick> createState() => _TickState();
}

class _TickState extends State<_Tick> with TickerProviderStateMixin {
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: _settle,
    reverseDuration: const Duration(milliseconds: 110),
    value: widget.done ? 1 : 0,
  );

  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  @override
  void didUpdateWidget(_Tick old) {
    super.didUpdateWidget(old);
    if (widget.done != old.done) {
      widget.done ? _draw.forward() : _draw.reverse();
    }
    if (widget.shakes != old.shakes) {
      HapticFeedback.mediumImpact();
      _shake.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _draw.dispose();
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final outline = widget.schedule
        ? _scheduleOutline(widget.color, p.panel)
        : TaskCard.rimOf(widget.color);
    final size = widget.schedule ? 21.0 : 24.0;
    final tick = AnimatedBuilder(
      animation: Listenable.merge([_draw, _shake]),
      builder: (context, _) {
        // Three swings either way, dying out: a no, not a wobble.
        final t = _shake.value;
        final dx = 3.5 * math.sin(t * 6 * math.pi) * (1 - t);
        // The square fills first and the stroke follows it in, so the two
        // read as one movement rather than a fill with a mark dropped on
        // top of it.
        final fill = Curves.easeOut.transform(_draw.value);
        final color = widget.schedule
            ? Color.lerp(outline, p.faint, fill)!
            : widget.color;
        final mark = Curves.easeOutCubic.transform(
          ((_draw.value - 0.25) / 0.75).clamp(0.0, 1.0),
        );
        return Transform.translate(
          offset: Offset(dx, 0),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: color.withValues(alpha: fill),
              borderRadius: BorderRadius.circular(widget.schedule ? 5 : 7),
              border: Border.all(
                color: widget.schedule ? color : outline,
                width: widget.schedule ? 2 : 1.5,
              ),
            ),
            child: CustomPaint(
              key: taskCardMarkKey,
              painter: CheckMark(
                progress: mark,
                color: ListStyle.markOn(color),
              ),
            ),
          ),
        );
      },
    );
    return GestureDetector(
      key: taskCardTickKey,
      onTap: () {
        HapticFeedback.selectionClick();
        widget.onTap();
      },
      behavior: HitTestBehavior.opaque,
      // Under a mouse the pointer says the square is a thing to press, as
      // it does over the card around it.
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: widget.schedule ? Center(child: tick) : tick,
      ),
    );
  }
}

// A custom colour may be the panel's own. Keep it in the tint and
// give just the outline enough contrast to find the checkbox.
Color _scheduleOutline(Color color, Color panel) {
  final background = panel.computeLuminance();
  final ratio = (color.computeLuminance() + 0.05) / (background + 0.05);
  if (ratio >= 3 || ratio <= 1 / 3) return color;
  final ink = background < 0.179 ? Colors.white : Colors.black;
  return Color.lerp(color, ink, 0.45)!;
}

/// The tick's stroke, drawn as far as [progress].
///
/// Public, and holding the progress where a test can read it, for the same
/// reason `dayChipColour` is: the thing worth pinning is that the mark is
/// drawn over a moment rather than switched on, and nothing about how it is
/// painted should have to be pinned with it.
class CheckMark extends CustomPainter {
  final double progress;
  final Color color;

  const CheckMark({required this.progress, this.color = Colors.white});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.26, h * 0.52)
      ..lineTo(w * 0.44, h * 0.70)
      ..lineTo(w * 0.76, h * 0.32);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (progress >= 1) {
      canvas.drawPath(path, paint);
      return;
    }
    // Drawn to the same fraction of the whole stroke rather than of each
    // leg, so the short leg does not take as long as the long one.
    final total = [
      for (final metric in path.computeMetrics()) metric.length,
    ].fold<double>(0, (a, b) => a + b);
    var left = total * progress;
    final drawn = Path();
    for (final metric in path.computeMetrics()) {
      if (left <= 0) break;
      drawn.addPath(
        metric.extractPath(0, left.clamp(0, metric.length)),
        Offset.zero,
      );
      left -= metric.length;
    }
    canvas.drawPath(drawn, paint);
  }

  @override
  bool shouldRepaint(CheckMark old) =>
      old.progress != progress || old.color != color;
}

/// The checkbox, its stroke and the Schedule tint behind the icon and title.
const taskCardTickKey = Key('task-card-tick');
const taskCardMarkKey = Key('task-card-mark');
const taskCardTintKey = Key('task-card-tint');

/// A public holiday beside a day's tasks: the same card as a [TaskCard], with
/// a green mark where the tick would be and nothing to tick off. One of the
/// user's special days is the same card again in its own colour and with
/// its own mark, and a tap opens it to be changed.
class HolidayCard extends StatelessWidget {
  final Holiday holiday;

  /// On one line, as [TaskCard.dense] is.
  final bool dense;

  /// A row on the Schedule panel, which paints the shared background.
  final bool schedule;

  const HolidayCard({
    super.key,
    required this.holiday,
    this.dense = false,
    this.schedule = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final special = holiday.special;
    final color = holiday.color;
    final line = special == null
        ? s.publicHoliday
        : s.specialLine(special.kind, special.yearsIn(holiday.date.year));
    final mark = Icon(
      special?.icon ?? Icons.celebration_outlined,
      color: color,
      size: dense ? 20 : 22,
    );
    if (schedule) {
      return _ScheduleCalendarRow(
        icon: mark,
        title: holiday.name,
        subtitle: line,
        color: color,
        onTap: special == null
            ? null
            : () => showSpecialDaySheet(context, day: special),
      );
    }

    final body = Padding(
      padding: dense ? TaskCard._insideDense : TaskCard._inside,
      child: Row(
        children: [
          mark,
          const SizedBox(width: 14),
          Expanded(
            child: dense
                // The mark says what it is; the words saying so are left to
                // the full card.
                ? Text(
                    holiday.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        holiday.name,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        line,
                        style: TextStyle(color: p.muted, fontSize: 12.5),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
    return Padding(
      padding: TaskCard.margin,
      child: CardGlass(
        child: Container(
          foregroundDecoration: TaskCard.rimDecoration(color),
          child: special == null
              ? DecoratedBox(decoration: TaskCard.paneOf(color), child: body)
              : Material(
                  type: MaterialType.transparency,
                  child: Ink(
                    decoration: TaskCard.paneOf(color),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(TaskCard.radius),
                      onTap: () => showSpecialDaySheet(context, day: special),
                      child: body,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// An event from the phone's own calendars beside a day's tasks: the same
/// card again, inked in the event's colour, with a calendar where the tick
/// would be. Nothing on it can be ticked or dragged — it belongs to the
/// calendar app, which a tap opens it in.
class EventCard extends StatelessWidget {
  final CalendarEvent event;

  /// The day it is shown on, which an event of several days needs to say
  /// which of them this is.
  final DateTime day;

  /// On one line, as [TaskCard.dense] is.
  final bool dense;

  /// A row on the Schedule panel, which paints the shared background.
  final bool schedule;

  const EventCard({
    super.key,
    required this.event,
    required this.day,
    this.dense = false,
    this.schedule = false,
  });

  String _when(S s, bool h24) {
    if (event.allDay) return s.allDay;
    final starts = dayOf(event.start) == day;
    final ends = dayOf(event.end) == day;
    final from = Dates.time(event.start, h24: h24);
    final to = Dates.time(event.end, h24: h24);
    if (starts && ends) return '$from – $to';
    if (starts) return s.eventFrom(from);
    if (ends) return s.eventUntil(to);
    return s.allDay;
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final when = _when(
      S.of(context),
      MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final subtitle = event.calendarName.isEmpty
        ? when
        : '$when · ${event.calendarName}';
    final mark = Icon(
      Icons.event_outlined,
      color: event.color,
      size: dense ? 20 : 22,
    );
    void open() => DeviceCalendars.open(event);
    if (schedule) {
      return _ScheduleCalendarRow(
        icon: mark,
        title: event.title,
        subtitle: subtitle,
        color: event.color,
        onTap: open,
      );
    }

    return Padding(
      padding: TaskCard.margin,
      child: CardGlass(
        child: Container(
          foregroundDecoration: TaskCard.rimDecoration(event.color),
          child: Material(
            type: MaterialType.transparency,
            child: Ink(
              decoration: TaskCard.paneOf(event.color),
              child: InkWell(
                borderRadius: BorderRadius.circular(TaskCard.radius),
                onTap: open,
                child: Padding(
                  padding: dense ? TaskCard._insideDense : TaskCard._inside,
                  child: Row(
                    children: [
                      mark,
                      const SizedBox(width: 14),
                      if (dense) ...[
                        Expanded(
                          child: Text(
                            event.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          when,
                          maxLines: 1,
                          style: TextStyle(color: p.muted, fontSize: 12.5),
                        ),
                      ] else
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                event.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The read-only cards a day carries above its tasks: its holidays, then
/// the events from the phone's calendars.
List<Widget> fixedCards(
  DateTime day,
  List<Holiday> holidays,
  List<CalendarEvent> events, {
  bool dense = false,
}) => [
  for (final holiday in holidays) HolidayCard(holiday: holiday, dense: dense),
  for (final event in events) EventCard(event: event, day: day, dense: dense),
];

/// The line between a day's open tasks and the ones done, with how many
/// are done. A done card sinks into the ground, but next to an open one
/// of a pale colour the two read alike; this says where the open ones end.
///
/// Fades in when it first comes: it turns up as a tick's card slides down
/// to the end of the day, and popping in under that card read as a jump.
/// Not in a lazy list, where it is built again each time it is scrolled to.
class DoneDivider extends StatefulWidget {
  final int count;
  final bool dense;
  final bool fadesIn;

  const DoneDivider({
    super.key,
    required this.count,
    this.dense = false,
    this.fadesIn = true,
  });

  @override
  State<DoneDivider> createState() => _DoneDividerState();
}

class _DoneDividerState extends State<DoneDivider>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    // As long as the card's slide (`SlideIntoPlace`).
    duration: const Duration(milliseconds: 260),
    value: widget.fadesIn ? 0 : 1,
  )..forward();

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(
      color: p.muted,
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      height: 1,
    );
    return FadeTransition(
      opacity: _fade,
      child: Padding(
        // In line with the cards' titles' side, a little more room above
        // than below so it reads as the head of what follows.
        padding: widget.dense
            ? const EdgeInsets.fromLTRB(20, 4, 20, 8)
            : const EdgeInsets.fromLTRB(20, 8, 20, 10),
        child: Row(
          children: [
            Text(S.of(context).done, style: style),
            const SizedBox(width: 6),
            Text('${widget.count}', style: style.copyWith(color: p.faint)),
            const SizedBox(width: 10),
            Expanded(child: Container(height: 1, color: p.border)),
          ],
        ),
      ),
    );
  }
}

/// The pane a card is drawn on: its ink, the cards' effects over it and,
/// picked out, a glow round it.
class CardPane extends Decoration {
  /// The fill, the task's colour at its ink.
  final Color ink;

  /// The glow round a picked-out card; transparent for none.
  final Color glow;

  /// The look's corners and the cards' effects when it was made, so a
  /// change of either is a change of the pane.
  final double radius;
  final List<Effect> effects;

  CardPane({required this.ink, this.glow = Colors.transparent})
    : radius = TaskCard.radius,
      // As a glass the cards' effects are drawn under the pane, over
      // what passes under it ([CardGlass]).
      effects = Look.current.glassOf(Surface.cards)
          ? const []
          : Look.current.effectsOf(Surface.cards);

  static CardPane lerp(CardPane a, CardPane b, double t) => CardPane(
    ink: Color.lerp(a.ink, b.ink, t)!,
    glow: Color.lerp(a.glow, b.glow, t)!,
  );

  @override
  Decoration? lerpFrom(Decoration? a, double t) =>
      a is CardPane ? lerp(a, this, t) : super.lerpFrom(a, t);

  @override
  Decoration? lerpTo(Decoration? b, double t) =>
      b is CardPane ? lerp(this, b, t) : super.lerpTo(b, t);

  RRect _shape(Rect rect) =>
      RRect.fromRectAndRadius(rect, Radius.circular(radius));

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) =>
      _shape(Offset.zero & size).contains(position);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _CardPanePainter(this, onChanged);

  @override
  bool operator ==(Object other) =>
      other is CardPane &&
      other.ink == ink &&
      other.glow == glow &&
      other.radius == radius &&
      listEquals(other.effects, effects);

  @override
  int get hashCode => Object.hash(ink, glow, radius, Object.hashAll(effects));
}

/// [child], a card, on the cards' glass when they are made one: their
/// effects over what passes under the card, its pane ([CardPane]) laid
/// over them. Without a blur, as built, the pane draws them itself and
/// this is [child] alone.
class CardGlass extends StatelessWidget {
  final Widget child;

  const CardGlass({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!Look.current.glassOf(Surface.cards)) return child;
    final glass = SurfaceBox(
      surface: Surface.cards,
      radius: BorderRadius.circular(TaskCard.radius),
      colour: Colors.transparent,
      child: child,
    );
    final copy = CardsCopy._of(context);
    return copy == null
        ? glass
        : BackdropGroup(backdropKey: copy, child: glass);
  }
}

/// One copy of the screen that the glass cards under it read between them
/// ([CardGlass]), for their blur: what is under a card is the ground, the
/// calendar or the day's panel, all drawn before the first card, never
/// another card. A copy each was a pass of the GPU off the screen for each
/// card in sight, on every frame of a scroll. What comes after the blur —
/// the noise — still reads one of its own (`Staged`).
class CardsCopy extends StatefulWidget {
  final Widget child;

  const CardsCopy({super.key, required this.child});

  static BackdropKey? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CardsCopyKey>()?.copy;

  @override
  State<CardsCopy> createState() => _CardsCopyState();
}

class _CardsCopyState extends State<CardsCopy> {
  final _key = BackdropKey();

  @override
  Widget build(BuildContext context) =>
      _CardsCopyKey(copy: _key, child: widget.child);
}

class _CardsCopyKey extends InheritedWidget {
  final BackdropKey copy;

  const _CardsCopyKey({required this.copy, required super.child});

  @override
  bool updateShouldNotify(_CardsCopyKey old) => old.copy != copy;
}

class _CardPanePainter extends BoxPainter {
  final CardPane pane;

  _CardPanePainter(this.pane, super.onChanged) {
    // Drawn again with the tiles made for a shader come in.
    if (onChanged case final changed?) Effects.ready.addListener(changed);
  }

  /// The tile it was last drawn from, held, and listened to for it to be
  /// drawn again once it is in ([Effects.tileOf]).
  TileSlot? _slot;

  void _hold(TileSlot? slot) {
    if (identical(slot, _slot)) return;
    final changed = onChanged;
    if (changed != null) {
      _slot?.removeListener(changed);
      slot?.addListener(changed);
    }
    _slot = slot;
  }

  @override
  void dispose() {
    _hold(null);
    if (onChanged case final changed?) Effects.ready.removeListener(changed);
    super.dispose();
  }

  /// As a [BoxShadow] of blur radius 14 would have it.
  static final _glowSigma = Shadow.convertRadiusToSigma(14);

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & configuration.size!;
    final shape = pane._shape(rect);
    if (pane.glow.a > 0) {
      canvas.drawRRect(
        shape,
        Paint()
          ..color = pane.glow
          ..maskFilter = MaskFilter.blur(BlurStyle.outer, _glowSigma),
      );
    }
    // A pane with no effects is its shape filled, which needs no clip:
    // a clip is drawn into the stencil and drawn out again, for each card
    // on every frame of a scroll.
    if (pane.effects.isEmpty) {
      canvas.drawRRect(shape, Paint()..color = pane.ink);
      return;
    }
    final ratio = configuration.devicePixelRatio ?? 1;
    _hold(Effects.tileOf(pane.effects, pane.ink, ratio));
    // The cards' effects, over the pane alone: its words stand on it.
    Effects.paintSolid(canvas, shape, pane.ink, pane.effects, ratio);
  }
}
