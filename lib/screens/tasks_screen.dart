import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../data/holidays.dart';
import '../models/task.dart';
import '../providers/settings_provider.dart';
import '../services/device_calendars.dart';
import '../providers/task_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/carry.dart';
import '../widgets/desk.dart';
import '../widgets/glass.dart';
import '../widgets/groups.dart';
import '../widgets/put_off.dart';
import '../widgets/quick_add_bar.dart';
import '../widgets/reorderable_task_list.dart';
import '../widgets/screen_header.dart';
import '../widgets/selection.dart';
import '../widgets/slide_into_place.dart';
import '../widgets/sliver_surface.dart';
import '../widgets/task_card.dart';
import '../widgets/tick_off.dart';
import 'search_screen.dart';
import 'task_edit_screen.dart';

/// The landing screen: one run of days, each with what is on it — written out
/// as the same cards the calendar puts under its grid.
class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key});

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  final _scroll = ScrollController();
  final _quickAdd = TextEditingController();

  @override
  void dispose() {
    _scroll.dispose();
    _quickAdd.dispose();
    super.dispose();
  }

  Future<void> _openEditor([Task? task, DateTime? date]) =>
      openTaskForm(context, task: task, initialDate: date);

  /// Files an all-day task on today straight from the field at the foot.
  Future<void> _addQuickTask(
    int? group,
    List<Attachment> attached,
    String? claude,
  ) async {
    final title = _quickAdd.text;
    _quickAdd.clear();
    await quickAddTask(
      context,
      day: dayOf(DateTime.now()),
      title: title,
      group: group,
      attachments: attached,
      claude: claude,
    );
  }

  /// Today is the top of the run, so this is a scroll home.
  void _jumpToToday() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final provider = context.watch<TaskProvider>();
    final country = context.select<SettingsProvider, String?>(
      (settings) => settings.effectiveHolidayCountry,
    );
    final today = dayOf(DateTime.now());
    final overdue = provider.overdue;
    final byDay = provider.upcomingByDay;
    // A day with nothing on it but an event from the phone's calendars is
    // still a day with something on it.
    final events = eventsOnShow(context);
    final horizon = addDays(today, TaskProvider.agendaDays);
    // Nor is one with a birthday on it: it is there to be seen coming.
    final days = {
      ...byDay.keys,
      for (final day in events?.byDay.keys ?? const <DateTime>[])
        if (!day.isBefore(today) && day.isBefore(horizon)) day,
      ...provider.specialDaysBetween(today, horizon),
    }.toList()..sort();
    final undated = provider.undated;
    final hasAnything =
        overdue.isNotEmpty || days.isNotEmpty || undated.isNotEmpty;

    // Public holidays fall in among the days rather than in a list of their
    // own, the same way they do under the calendar. The months either side
    // of today do not always reach the agenda's last day (from the 31st of
    // January it is in March), so those around that day are read as well.
    final holidays = {
      ...provider.daysAround(country, today),
      ...provider.daysAround(country, horizon),
    };

    // A done task is not overdue, so ticking one in the backlog takes it out
    // of the run; ticked anywhere else it stays where it is, crossed out.
    final overdueIds = {for (final t in overdue) t.id};
    // In a desktop's wide window the run keeps to a column in the middle,
    // the groups are in the sidebar and search beside them, and a card is
    // put off from the menu a right click opens rather than by a swipe,
    // which is a finger's gesture.
    final wide = Desk.wideOf(context);
    Widget card(Task task) => AsShown(
      task: task,
      builder: (context, shown) => TaskCard(
        task: shown,
        list: provider.listById(task.listId),
        schedule: true,
        onTap: () => _openEditor(task),
        onToggle: () => tickOff(context, shown),
        ticking: provider.isTicking(task),
        leaving: provider.isLeaving(
          task,
          fromOverdue: overdueIds.contains(task.id),
        ),
      ),
    );
    Widget entry(Task task) => SlideIntoPlace(
      scope: 'schedule',
      id: task.id ?? task,
      trigger: provider.rearranging,
      child: wide
          ? card(task)
          : ClipRect(
              // A swiped row moves inside the edges of the shared panel.
              child: PutOff(
                task: task,
                actionInset: const EdgeInsets.fromLTRB(0, 4, 4, 4),
                child: card(task),
              ),
            ),
    );

    final field = DeskColumn(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const KeyboardNumbers(),
          QuickAddBar(
            date: today,
            controller: _quickAdd,
            onSubmit: _addQuickTask,
            onFullForm: () => _openEditor(null, today),
          ),
        ],
      ),
    );
    // The tab bar's room at the foot of the screen, which the field rests in.
    final barRoom = BarRoom.of(context);
    final overBar = barRoom > 0;

    // A tick on any card here is offered back in this screen's field, and
    // cards picked out here are dealt with there.
    return SelectionScope(
      child: UndoScope(
        child: AppScaffold(
          // The run keeps the height it had and the field is carried up over it,
          // the same way the calendar does it — one mechanism, so the two screens
          // cannot disagree about how a field meets a keyboard. A resizing
          // `Scaffold` moved this one by relayout, which follows every lump
          // Android reports exactly and so jumped on the last of them; the run
          // gets the keys' height as room at its foot instead, so nothing at the
          // bottom of it is out of reach while the keyboard is up.
          resizeToAvoidBottomInset: false,
          body: GlassTop(
            fade: 0,
            head: DeskColumn(
              child: ScreenHeader(
                title: S.of(context).schedule,
                view: AppScreen.schedule,
                actions: [
                  if (!wide)
                    IconButton(
                      icon: Icon(Icons.search, color: p.muted),
                      tooltip: S.of(context).search,
                      onPressed: () => openSearch(context),
                    ),
                  TodayButton(onTap: _jumpToToday),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            below: wide
                ? null
                : const Padding(
                    padding: EdgeInsets.only(top: 2, bottom: 8),
                    child: GroupChips(onGround: true),
                  ),
            // The run of days fades into the ground the add field sits on
            // rather than being cut off square by it, the same way the day's
            // tasks do under the calendar.
            body: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      DeskGutter(
                        builder: (context, gutter) => _RunOfDays(
                          controller: _scroll,
                          gutter: gutter,
                          // Room at the top for the head laid over it.
                          top: HeadRoom.of(context),
                          bottom: barRoom,
                          panel: p.panel,
                          entry: entry,
                          onReorder: provider.reorder,
                          onMove: provider.moveAllToDay,
                          head: hasAnything
                              ? null
                              : Padding(
                                  padding: const EdgeInsets.only(top: 40),
                                  child: EmptyState(
                                    icon: Icons.beach_access_outlined,
                                    title: S.of(context).nothingScheduled,
                                    message: S.of(context).nothingScheduledHint,
                                  ),
                                ),
                          foot: days.isEmpty
                              ? null
                              : Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    18,
                                    20,
                                    0,
                                  ),
                                  child: Text(
                                    S
                                        .of(context)
                                        .shownForNext(TaskProvider.agendaDays),
                                    style: TextStyle(
                                      color: p.faint,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                          runs: [
                            // The backlog is a run like any other. It wants to be
                            // ordered by how late each thing is until somebody says
                            // otherwise, and dragging is them saying otherwise — on
                            // a screen where most of what there is to drag is often
                            // in here.
                            if (overdue.isNotEmpty)
                              _Run(
                                id: 'overdue',
                                heading: () => DayHeader(
                                  word: S.of(context).overdue,
                                  color: AppColors.overdue,
                                ),
                                tasks: overdue,
                                takesDrops: false,
                              ),
                            for (final day in days)
                              _Run(
                                id: '$day',
                                heading: () => DayHeader(
                                  word: Dates.dayWord(day),
                                  label: Dates.dayDate(day),
                                ),
                                holidays: holidays[day] ?? const <Holiday>[],
                                events: events?.on(day) ?? const [],
                                tasks: byDay[day] ?? const [],
                                day: day,
                              ),
                            if (undated.isNotEmpty)
                              _Run(
                                id: 'undated',
                                heading: () =>
                                    DayHeader(word: S.of(context).noDate),
                                tasks: undated,
                              ),
                          ],
                        ),
                      ),
                      // With the tab bar, the field rests in the bar's room
                      // over the foot of the run, and the run goes on under
                      // the bar.
                      if (overBar)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: BarRoom.gestureInsetOf(context),
                          child: FieldInBarRoom(child: field),
                        )
                      else
                        // The fade goes up with the field it belongs to; left
                        // at the foot of the screen it would be fading the run
                        // into a strip behind the keyboard.
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: KeyboardLift(child: GroundFade(ground: p.bg)),
                        ),
                    ],
                  ),
                ),
                // Opaque, now that it rides up over the run rather than sitting in
                // a slot of its own below it.
                if (!overBar)
                  KeyboardLift(
                    child: SurfaceBox(colour: p.bg, child: field),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One run in the schedule: a heading, the holidays that fall on it, and the
/// tasks that can be dragged around inside it.
class _Run {
  final String id;
  final Widget Function() heading;
  final List<Holiday> holidays;
  final List<CalendarEvent> events;
  final List<Task> tasks;

  /// The day a card dropped into this run moves to — null for No date.
  final DateTime? day;

  /// Whether a card from another run can be dropped into this one. Not the
  /// backlog: it holds many dates, so there is no one date to give a card.
  final bool takesDrops;

  const _Run({
    required this.id,
    required this.heading,
    required this.tasks,
    this.holidays = const [],
    this.events = const [],
    this.day,
    this.takesDrops = true,
  });
}

/// Where in which run a carried card would be put down.
typedef _Slot = ({String run, int index});

/// The run of days: a heading and a reorderable list per run, not one list
/// with headings scattered through it.
///
/// That distinction is the whole of this widget. One list cannot tell a
/// heading from a task, so the gap it opens for the card being carried could
/// land at the very top — above the Overdue badge — and the screen appeared
/// to jump. A list per run can only open a gap inside its own run. It also
/// means the drop needs no clamping: a run holds nothing but its own tasks,
/// so there is nowhere else for one to land.
///
/// They are slivers rather than nested lists so the whole thing is still one
/// scroll, still lazy, and still auto-scrolls while a card is being carried
/// near the edge.
class _RunOfDays extends StatefulWidget {
  final ScrollController controller;
  final List<_Run> runs;

  /// The room left either side of the run, in a window wider than a column
  /// of cards should be (`DeskGutter`). The list itself has the whole
  /// width, so a wheel turned beside the cards still scrolls them.
  final double gutter;

  /// The room left above the first run and below the last for what is
  /// laid over the top and the foot of it.
  final double top;
  final double bottom;
  final Color panel;
  final Widget Function(Task) entry;
  final ValueChanged<List<Task>> onReorder;

  /// Moves a task carried out of its run into another — to that run's day,
  /// in the order the run would then read — and with it whatever else was
  /// picked out with it.
  final Future<void> Function(
    List<Task> tasks,
    DateTime? day, {
    List<Task>? among,
  })
  onMove;
  final Widget? head;
  final Widget? foot;

  const _RunOfDays({
    required this.controller,
    required this.runs,
    this.gutter = 0,
    this.top = 0,
    this.bottom = 0,
    required this.panel,
    required this.entry,
    required this.onReorder,
    required this.onMove,
    this.head,
    this.foot,
  });

  @override
  State<_RunOfDays> createState() => _RunOfDaysState();
}

class _RunOfDaysState extends State<_RunOfDays> {
  // A key on each heading, and on the footnote. They are how a card being
  // carried finds which run it is over, and they are the only rows that can
  // do the job: a row that can be dragged is lifted clean out of the list
  // while it is carried, and takes its key with it. Kept by run and reused,
  // because a key that is rebuilt is a subtree that is rebuilt.
  final _anchors = <String, GlobalKey>{};

  GlobalKey _anchorOf(String id) => _anchors.putIfAbsent(id, GlobalKey.new);

  // Each run's list, so a card carried out of it can be taken back off it.
  final _lists = <String, GlobalKey<SliverReorderableListState>>{};

  GlobalKey<SliverReorderableListState> _listOf(String id) =>
      _lists.putIfAbsent(id, GlobalKey<SliverReorderableListState>.new);

  late final _carry = Carry<_Slot>(resolve: _slotAt);
  final _openCounts = <String, int>{};
  String? _sourceRun;

  @override
  void dispose() {
    _carry.dispose();
    super.dispose();
  }

  static double? _topOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero).dy;
  }

  static RenderBox? _cardOf(Task task) =>
      task.id == null ? null : SlideIntoPlace.boxOf('schedule', task.id!);

  /// The run a point on the screen is in, by the headings: each run runs
  /// from its own heading down to the next one.
  _Run? _runAt(double y) {
    var first = 0;
    var end = widget.runs.length;
    while (first < end) {
      final middle = (first + end) ~/ 2;
      final top = _topOf(_anchorOf(widget.runs[middle].id));
      if (top == null) return null;
      if (top > y) {
        end = middle;
      } else {
        first = middle + 1;
      }
    }
    return first == 0 ? null : widget.runs[first - 1];
  }

  /// Where a card let go at [global] would go, if into a run other than its
  /// own. The slivers give the indices of mounted cards directly, even
  /// when the viewport is deep into a run with many tasks.
  _Slot? _slotAt(Task task, Offset global) {
    final run = _runAt(global.dy);
    if (run == null || !run.takesDrops) return null;
    if (run.id == _sourceRun) return null;
    final open = _openCounts[run.id];
    if (open == null) return null;
    var index = 0;
    for (final (key, from) in [(run.id, 0), ('${run.id}/done', open)]) {
      final sliver = _lists[key]?.currentContext?.findRenderObject();
      if (sliver is! RenderSliverMultiBoxAdaptor) continue;
      for (
        var child = sliver.firstChild;
        child != null;
        child = sliver.childAfter(child)
      ) {
        final i = from + sliver.indexOf(child);
        final middle = child.localToGlobal(child.size.center(Offset.zero)).dy;
        if (middle >= global.dy) return (run: run.id, index: i);
        index = i + 1;
      }
    }
    return (run: run.id, index: index);
  }

  /// The rule drawn where a card would be put down: along the top of the card
  /// it would go above, or the foot of the last one.
  Rect? _markOf(_Slot slot) {
    final run = widget.runs.where((r) => r.id == slot.run).firstOrNull;
    if (run == null || run.tasks.isEmpty) return null;
    final below = slot.index < run.tasks.length
        ? _cardOf(run.tasks[slot.index])
        : null;
    final box = below ?? _cardOf(run.tasks.last);
    if (box == null) return null;
    final card = box.localToGlobal(Offset.zero) & box.size;
    final y = below != null ? card.top : card.bottom;
    return Rect.fromLTRB(card.left + 8, y, card.right - 8, y);
  }

  void _drop(Task task, _Slot slot) {
    final run = widget.runs.where((r) => r.id == slot.run).firstOrNull;
    // A pull may have already moved the task while it was being carried.
    if (run == null || run.tasks.any((other) => other.id == task.id)) return;
    final among = [...run.tasks]
      ..insert(slot.index.clamp(0, run.tasks.length), task);
    widget.onMove(Selection.carried(context, task), run.day, among: among);
  }

  void _move(_Run run, int oldIndex, int newIndex) {
    final ordered = [...run.tasks];
    // Flutter reports the slot the card would go into before the gap it left
    // behind is closed up.
    final to = newIndex > oldIndex ? newIndex - 1 : newIndex;
    if (to == oldIndex) return;
    ordered.insert(to, ordered.removeAt(oldIndex));
    widget.onReorder(ordered);
  }

  @override
  Widget build(BuildContext context) {
    // Opacity and effects can change while the palette colours stay equal.
    context.select((SettingsProvider settings) => settings.look);
    // The builder is for a context below `DragWithin`, which is where the
    // card being carried finds the box it has to stay inside.
    return CarryArea<_Slot>(
      carry: _carry,
      onDrop: _drop,
      child: CarryMark<_Slot>(
        carry: _carry,
        mark: _markOf,
        line: true,
        child: DragWithin(child: Builder(builder: _build)),
      ),
    );
  }

  /// The run's tasks from [from] to [to] as a reorderable sliver: its open
  /// ones, or its done ones. Two lists rather than one with the line in it,
  /// so a carried card's gap never opens on the line's wrong side and the
  /// line is never picked up with a card.
  Widget _section(
    BuildContext context,
    _Run run,
    int from,
    int to,
    String list,
  ) {
    return SliverReorderableList(
      key: _listOf(list),
      itemCount: to - from,
      onReorder: (a, b) => _move(run, from + a, from + b),
      onReorderStart: (t) {
        final task = run.tasks[from + t];
        // Picked out by a long press let go where it was; a mouse's
        // drag has no such thing, and picks out with Ctrl and a click.
        if (!Desk.isWide(context)) {
          Selection.maybeOf(context)?.lifted(task);
        }
        _sourceRun = run.id;
        _carry.begin(task, () => _listOf(list).currentState?.cancelReorder());
      },
      onReorderEnd: (_) => _carry.end(),
      // Held inside the schedule rather than inside its own run: every
      // other day on it is somewhere the card can be put down.
      proxyDecorator: (child, _, animation) => liftedCard(
        context,
        widget.panel,
        child,
        animation,
        margin: EdgeInsets.zero,
        background: SurfaceBox(
          surface: Surface.panel,
          colour: widget.panel,
          radius: BorderRadius.circular(TaskCard.radius),
          child: const SizedBox.expand(),
        ),
        carry: _carry,
      ),
      itemBuilder: (context, t) {
        final task = run.tasks[from + t];
        return pickUpListener(
          context,
          key: ValueKey('task-${task.id}'),
          index: t,
          child: widget.entry(task),
        );
      },
    );
  }

  Widget _build(BuildContext context) {
    _openCounts.clear();
    final slivers = <Widget>[
      SliverToBoxAdapter(child: SizedBox(height: widget.top + 4)),
      if (widget.head != null) SliverToBoxAdapter(child: widget.head),
    ];

    for (var i = 0; i < widget.runs.length; i++) {
      final run = widget.runs[i];
      slivers.add(
        SliverToBoxAdapter(
          child: KeyedSubtree(key: _anchorOf(run.id), child: run.heading()),
        ),
      );
      final fixed = fixedCards(
        run.day ?? dayOf(DateTime.now()),
        run.holidays,
        run.events,
      );
      if (fixed.isNotEmpty) {
        slivers.add(
          SliverList.builder(
            itemCount: fixed.length,
            itemBuilder: (context, h) => fixed[h],
          ),
        );
      }
      // Done tasks come after the open ones (`TaskProvider._compare`), under
      // a line of their own where there are open ones to tell them from.
      // Read from the run as given, not as shown: a card being ticked stays
      // above the line until its tick is over and it slides down.
      final firstDone = run.tasks.indexWhere((t) => t.done);
      final open = firstDone < 0 ? run.tasks.length : firstDone;
      _openCounts[run.id] = open;
      if (run.tasks.isEmpty) continue;
      slivers.add(
        SliverPadding(
          key: ValueKey(('schedule-panel', run.id)),
          padding: TaskCard.margin,
          sliver: SliverSurface(
            surface: Surface.panel,
            colour: widget.panel,
            radius: BorderRadius.circular(TaskCard.radius),
            // Both lists stay lazy and keep their own reorder targets.
            sliver: SliverPadding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              sliver: SliverMainAxisGroup(
                slivers: [
                  if (open > 0) _section(context, run, 0, open, run.id),
                  if (open > 0 && open < run.tasks.length)
                    SliverToBoxAdapter(
                      key: ValueKey('done-${run.id}'),
                      child: DoneDivider(count: run.tasks.length - open),
                    ),
                  if (open < run.tasks.length)
                    _section(
                      context,
                      run,
                      open,
                      run.tasks.length,
                      '${run.id}/done',
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    slivers.add(
      SliverToBoxAdapter(
        child: KeyedSubtree(
          key: _anchorOf('foot'),
          child: widget.foot ?? const SizedBox(height: 16),
        ),
      ),
    );
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 16)));
    // The keyboard's own height at the foot, so the end of the run can still
    // be scrolled clear of the keys on a screen that is not shortened for
    // them.
    slivers.add(const SliverToBoxAdapter(child: KeyboardRoom()));
    slivers.add(SliverToBoxAdapter(child: SizedBox(height: widget.bottom)));

    final side = EdgeInsets.symmetric(horizontal: widget.gutter);
    return CustomScrollView(
      controller: widget.controller,
      slivers: widget.gutter == 0
          ? slivers
          : [
              for (final sliver in slivers)
                SliverPadding(padding: side, sliver: sliver),
            ],
    );
  }
}
