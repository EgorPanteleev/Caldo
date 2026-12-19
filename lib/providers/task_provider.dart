import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/holidays.dart';
import '../db/database.dart';
import '../models/special_day.dart';
import '../models/task.dart';
import '../models/task_agenda.dart';
import '../models/task_list.dart';
import '../services/background.dart';
import '../services/task_effects.dart';
import '../utils/days.dart';
import 'settings_provider.dart';

export '../utils/days.dart';

/// Owns the user's lists and the dated tasks backing the calendar and the
/// agenda, exposing CRUD to the UI.
class TaskProvider extends ChangeNotifier {
  final AppDatabase _db = AppDatabase.instance;
  final TaskEffects _effects;

  /// A reminder's buttons and the widget change tasks without going through
  /// here; when they do, the lists are read back as after any other change.
  TaskProvider({TaskEffects? effects})
    : _effects = effects ?? TaskEffects.instance {
    Background.changed.addListener(_changedOutside);
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    Background.changed.removeListener(_changedOutside);
    monthRead.dispose();
    _taskTicks.clear();
    super.dispose();
  }

  void _changedOutside() {
    rearranging.value++;
    // A sync may have brought a birthday down, which nothing else here
    // changes behind the provider's back.
    _readSpecialDays().then((_) => _reloadAll());
  }

  List<TaskList> _lists = [];

  /// Whether done tasks are drawn: on Schedule, under the calendar and in
  /// search. Settings says ("Show completed tasks"), and the home-screen
  /// widget reads the same setting for itself.
  bool _showCompleted = true;

  /// First day of the month the calendar is showing.
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  /// Dated tasks of [_month] and its neighbours, grouped by the day they
  /// fall on.
  Map<DateTime, List<Task>> _allByDay = {};

  /// Every task that has a subtask or is one, by id, in the order they
  /// were made ([parentsOf], [subtasksOf]).
  Map<int, Task> _families = const {};

  /// Open tasks whose due date has already passed.
  List<Task> _allOverdue = [];

  /// The day the agenda was last read on, which its runs were sorted against.
  DateTime? _readOn;

  /// Dated tasks from today onwards (done ones included, so a day's progress
  /// is visible), backing the Tasks screen and the calendar.
  List<Task> _allUpcoming = [];

  /// [_allUpcoming] grouped into days, sorted once when it is read in.
  /// Sorting it again on every build put a ticked task at the end of its day
  /// on Schedule the moment it was marked done — before it was crossed out,
  /// and with nothing to slide it there.
  Map<DateTime, List<Task>> _allUpcomingByDay = {};

  /// Tasks with no due date, listed after the dated ones.
  List<Task> _allUndated = [];

  /// The same, narrowed to the [group] on show — what the screens draw.
  /// Worked out once per read rather than per build, for the reason
  /// [_allUpcomingByDay] is.
  Map<DateTime, List<Task>> _byDay = {};
  List<Task> _overdue = [];
  List<Task> _upcoming = [];
  Map<DateTime, List<Task>> _upcomingByDay = {};
  List<Task> _undated = [];

  /// The id of the one group Schedule and the calendar are showing, or null
  /// for every task.
  int? _group;

  List<TaskList> get lists => _lists;
  DateTime get month => _month;
  Map<DateTime, List<Task>> get tasksByDay => _byDay;
  List<Task> get overdue => _overdue;
  List<Task> get upcoming => _upcoming;
  List<Task> get undated => _undated;
  int? get group => _group;

  /// The backlog and the days to come whichever group is on show: the
  /// home-screen widget and the menu's overdue dot are not looking at a
  /// screen, and what they say is about every task there is.
  List<Task> get allOverdue => _allOverdue;
  Map<DateTime, List<Task>> get allUpcomingByDay => _allUpcomingByDay;

  /// The unfiltered agenda shared with reminders and the home-screen widget.
  TaskAgenda get agenda => (
    lists: _lists,
    overdue: _allOverdue,
    upcoming: _allUpcoming,
    upcomingByDay: _allUpcomingByDay,
    undated: _allUndated,
  );

  /// The group a task goes into when nothing says otherwise — the oldest,
  /// "Personal" unless it was renamed, wherever it has been dragged to. It
  /// cannot be deleted.
  int get defaultGroup => _lists.isEmpty ? 1 : TaskList.oldest(_lists).id!;

  /// The group a task made on a screen now goes into: the one on show, or
  /// the default group when everything is.
  int get groupForNew => _group ?? defaultGroup;

  /// Shows only the tasks of group [id] on Schedule and the calendar, or
  /// every task again when it is null. Held for the run of the app and not
  /// stored: a group left chosen yesterday is tasks gone missing today.
  void showGroup(int? id) {
    if (id == _group) return;
    _group = id;
    _narrow();
    notifyListeners();
  }

  /// Puts the narrowed views back in step with what was read: the group on
  /// show, and the done tasks only if they are wanted.
  void _narrow() {
    _narrowMonth();
    _narrowAgenda();
  }

  List<Task> _keep(List<Task> tasks) => _group == null && _showCompleted
      ? tasks
      : [
          for (final t in tasks)
            if ((_group == null || t.listId == _group) &&
                (_showCompleted || !t.done))
              t,
        ];

  Map<DateTime, List<Task>> _keepDays(Map<DateTime, List<Task>> days) =>
      _group == null && _showCompleted
      ? days
      : {
          for (final MapEntry(:key, :value) in days.entries)
            if (_keep(value) case final kept when kept.isNotEmpty) key: kept,
        };

  void _narrowMonth() => _byDay = _keepDays(_allByDay);

  void _narrowAgenda() {
    _overdue = _keep(_allOverdue);
    _upcoming = _keep(_allUpcoming);
    _upcomingByDay = _keepDays(_allUpcomingByDay);
    _undated = _keep(_allUndated);
  }

  TaskList? listById(int id) {
    for (final l in _lists) {
      if (l.id == id) return l;
    }
    return null;
  }

  /// How many days ahead the Tasks screen looks.
  static const agendaDays = taskAgendaDays;

  // ---- Special days -------------------------------------------------------

  List<SpecialDay> _specialDays = const [];

  /// Birthdays and the user's other yearly days, in the order of the year.
  List<SpecialDay> get specialDays => _specialDays;

  /// [_around]'s maps, kept until the special days or the country change:
  /// it is called from inside the calendar's build, on every frame the
  /// month is dragged open, as [Holidays.around] is for the same reason.
  final _around = <String, Map<DateTime, List<Holiday>>>{};

  /// The public holidays of [month] and its neighbours in [country], with
  /// the special days of the same months after them, keyed by day.
  Map<DateTime, List<Holiday>> daysAround(String? country, DateTime month) {
    final public = Holidays.around(country, month);
    if (_specialDays.isEmpty) return public;
    return _around.putIfAbsent('$country|${month.year}-${month.month}', () {
      final map = {
        for (final MapEntry(:key, :value) in public.entries) key: [...value],
      };
      for (var m = month.month - 1; m <= month.month + 1; m++) {
        final shown = DateTime(month.year, m);
        for (final special in _specialDays) {
          final on = special.inYear(shown.year);
          if (on.month != shown.month) continue;
          map.putIfAbsent(on, () => []).add(Holiday.of(special, on));
        }
      }
      return map;
    });
  }

  /// The days from [from] up to [until] that have a special day on them.
  Iterable<DateTime> specialDaysBetween(DateTime from, DateTime until) sync* {
    for (final special in _specialDays) {
      final on = special.nextFrom(from);
      if (on.isBefore(until)) yield on;
    }
  }

  Future<void> loadSpecialDays() async {
    await _readSpecialDays();
    notifyListeners();
    await _afterRead();
  }

  /// The app's first read: the special days, then the agenda, so the
  /// first reminders set include theirs. Not on every read of the agenda,
  /// which a tick is: they change only here, or with a sync.
  Future<bool> start({bool rebookPending = false}) async {
    await _readSpecialDays();
    return loadTasks(rebookPending: rebookPending);
  }

  /// The maps made from them are only let go of when they changed.
  Future<void> _readSpecialDays() async {
    final read = await _db.getSpecialDays();
    if (_sameDays(read, _specialDays)) return;
    _specialDays = read;
    _around.clear();
  }

  static bool _sameDays(List<SpecialDay> a, List<SpecialDay> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!mapEquals(a[i].toMap(), b[i].toMap())) return false;
    }
    return true;
  }

  Future<void> addSpecialDay(SpecialDay day) async {
    await _db.insertSpecialDay(day);
    await loadSpecialDays();
  }

  Future<void> updateSpecialDay(SpecialDay day) async {
    await _db.updateSpecialDay(day);
    await loadSpecialDays();
  }

  Future<void> deleteSpecialDay(int id) async {
    await _db.deleteSpecialDay(id);
    await loadSpecialDays();
  }

  // ---- Lists --------------------------------------------------------------

  Future<void> loadLists() async {
    _lists = await _db.getLists();
    notifyListeners();
  }

  Future<TaskList> addList(TaskList list) async {
    final created = await _db.insertList(list);
    await loadLists();
    return created;
  }

  /// Puts the groups in the order of [ordered]. It is on screen at once and
  /// written after: waiting for the write would put the chip back where it
  /// came from for the length of the read.
  Future<void> reorderLists(List<TaskList> ordered) async {
    _lists = ordered;
    notifyListeners();
    await _db.reorderLists([for (final l in ordered) l.id!]);
  }

  /// Renames or recolours a group. Its tasks are read back, since every one
  /// without a colour of its own is drawn in the group's.
  Future<void> updateList(TaskList list) async {
    await _db.updateList(list);
    await _reloadAll();
  }

  /// Deletes a group, moving its tasks into the default group. The default
  /// group itself stays.
  Future<void> deleteList(int id) async {
    if (id == defaultGroup) return;
    await _db.deleteList(id, into: defaultGroup);
    if (_group == id) _group = null;
    rearranging.value++;
    await _reloadAll();
  }

  /// Takes the "show completed" setting. It was only ever handed to search,
  /// and only once it was switched in Settings: switched off, done tasks
  /// stayed on Schedule and the calendar while the widget left them out, and
  /// search showed them again on every start. Handed over by the provider
  /// above this one as Settings changes, which is during a build, so the
  /// notify waits for it to finish.
  void setShowCompleted(bool value) {
    if (value == _showCompleted) return;
    _showCompleted = value;
    _narrow();
    scheduleMicrotask(notifyListeners);
  }

  /// Every task whose title or notes match [query], across all lists. Returned
  /// rather than held, since the search screen is the only thing that wants it.
  Future<List<Task>> searchAll(String query) =>
      _db.getTasks(query: query, includeDone: _showCompleted);

  // ---- Calendar and agenda ------------------------------------------------

  /// Loads the dated tasks of the month containing [date], and of the month
  /// either side of it with a week beyond those for their grids' outer rows.
  /// The neighbours are what is on screen while a swipe is under way, and
  /// the month only changes halfway through it: read alone, the month going
  /// out was emptied as it went.
  ///
  /// With [keep], that day's tasks stay as they were even if the new month's
  /// range does not reach it: a task being carried across months is still a
  /// card in that day's list, and the list must not lose it from under the
  /// finger.
  Future<void> loadMonth(DateTime date, {DateTime? keep}) async {
    final kept = keep == null ? null : _allByDay[dayOf(keep)];
    final request = ++_monthRequest;
    _month = DateTime(date.year, date.month);
    final (from, to) = _monthWindow(_month);
    final tasks = await _db.getTasksInRange(from, to);
    if (_disposed || request != _monthRequest) return;
    _allByDay = _groupByDay(tasks);
    if (kept != null) _allByDay.putIfAbsent(dayOf(keep!), () => kept);
    _narrowMonth();
    monthRead.value++;
  }

  /// Fires when [loadMonth] has read a month in: only the calendar and the
  /// day sheet over it show [tasksByDay], so telling every listener had
  /// Schedule, kept built behind the calendar, rebuilt with each month
  /// turned, in the middle of the swipe.
  final ValueNotifier<int> monthRead = ValueNotifier<int>(0);
  int _monthRequest = 0;

  static (DateTime, DateTime) _monthWindow(DateTime month) => (
    addDays(DateTime(month.year, month.month - 1), -7),
    addDays(DateTime(month.year, month.month + 2), 7),
  );

  /// Tasks due on [day], open ones first.
  /// The title of the task [task] is a subtask of, or null for one standing
  /// alone — or whose parent has gone.
  String? parentTitleOf(Task task) => _families[task.parentId]?.title;

  /// The tasks [task] sits under, the outermost first. A parent gone
  /// (deleted on another device) ends the line there.
  List<Task> parentsOf(Task task) {
    final line = <Task>[];
    final seen = {?task.id};
    var above = _families[task.parentId];
    while (above != null && seen.add(above.id!)) {
      line.insert(0, above);
      above = _families[above.parentId];
    }
    return line;
  }

  /// The tasks right under task [id], in the order they were made.
  List<Task> subtasksOf(int id) => [
    for (final t in _families.values)
      if (t.parentId == id) t,
  ];

  List<Task> tasksForDay(DateTime day) => _byDay[dayOf(day)] ?? const [];

  /// Loads the agenda and refreshes the reminders and home-screen widget.
  Future<bool> loadTasks({bool rebookPending = false}) =>
      _refresh(rebookPending: rebookPending);

  /// Catch the date up when the app returns or the user switches back.
  Future<void> catchUp({bool zoneChanged = false}) async {
    if (!zoneChanged && (_readOn == null || _readOn == dayOf(DateTime.now()))) {
      return;
    }
    await _refresh(month: true, rebookPending: zoneChanged);
  }

  /// The background isolate reads the agenda for the widget without
  /// notifying any screen or booking alarms again.
  Future<void> readAgenda() => _readAgenda(month: false);

  Future<void> _readAgenda({required bool month}) async {
    final today = dayOf(DateTime.now());
    final to = addDays(today, agendaDays);
    final monthRequest = _monthRequest;
    final (monthFrom, monthTo) = _monthWindow(_month);
    final sharesWindow =
        month && !today.isBefore(monthFrom) && !to.isAfter(monthTo);
    final overdue = await _db.getOverdue(today);
    final dated = await _db.getTasksInRange(
      sharesWindow ? monthFrom : today,
      sharesWindow ? monthTo : to,
    );
    final calendar = !month
        ? null
        : sharesWindow
        ? dated
        : await _db.getTasksInRange(monthFrom, monthTo);
    final undated = await _db.getUndated();
    final families = await _db.getFamilies();
    if (_disposed) return;
    bool inAgenda(DateTime day) => !day.isBefore(today) && day.isBefore(to);
    final byDay = calendar == null ? null : _groupByDay(calendar);
    _readOn = today;
    _families = {for (final t in families) t.id!: t};
    _allOverdue = overdue;
    _allUpcoming = sharesWindow
        ? [
            for (final t in dated)
              if (t.dueDay case final day? when inAgenda(day)) t,
          ]
        : dated;
    _allUndated = undated;
    _allUpcomingByDay = sharesWindow
        ? {
            for (final entry in byDay!.entries)
              if (inAgenda(entry.key)) entry.key: entry.value,
          }
        : _groupByDay(dated);
    _narrowAgenda();
    if (byDay != null && monthRequest == _monthRequest) {
      _allByDay = byDay;
      _narrowMonth();
    }
  }

  /// Notify the screens first so cards can begin sliding into place before
  /// alarm booking makes calls on the platform's main thread.
  Future<bool> _afterRead({bool rebookPending = false}) => _effects.refresh(
    () => agenda,
    specialDays: _specialDays,
    remindedAhead: remindedAhead,
    rebookPending: rebookPending,
  );

  /// The tasks past the agenda's last day that may still be announced
  /// within it: one due in five weeks, asked to be reminded two weeks
  /// before, had no alarm until the app was next opened after its reminder
  /// came within the agenda — too late, if it was not opened in time.
  @visibleForTesting
  Future<List<Task>> remindedAhead() async {
    final today = _readOn ?? dayOf(DateTime.now());
    final from = addDays(today, agendaDays);
    final to = addDays(today, agendaDays + _longestLead + 1);
    final tasks = await _db.getTasksInRange(from, to);
    return [
      for (final task in tasks)
        if (!task.done && (task.remindBefore ?? 0) > 0) task,
    ];
  }

  /// The furthest ahead a task can ask to be reminded, in days.
  static final _longestLead =
      SettingsProvider.dayLeads.last ~/ Duration.minutesPerDay;

  /// The dated tasks grouped into days, ordered soonest first.
  Map<DateTime, List<Task>> get upcomingByDay => _upcomingByDay;

  Map<DateTime, List<Task>> _groupByDay(List<Task> tasks) {
    final map = <DateTime, List<Task>>{};
    for (final task in tasks) {
      final day = task.dueDay;
      if (day == null) continue;
      map.putIfAbsent(day, () => []).add(task);
    }
    for (final entry in map.entries) {
      entry.value.sort(_compare);
    }
    return map;
  }

  /// Open before done, then where the day was dragged into, then high
  /// priority before low, then earlier before later and all-day before
  /// timed.
  ///
  /// A finished task goes to the end of its day, under the ones still to do —
  /// asked for, once the move was something to watch rather than a jump: the
  /// list is read back with it in its new place, and every card slides from
  /// where it was to where it has landed (`SlideIntoPlace`, [rearranging]).
  /// The hand-placed order sits under "open before done" rather than over it,
  /// since ticking a task off is about whether it is still to be done. A task
  /// with no placement of its own goes after the ones that have it — it
  /// arrived in a day somebody had already arranged.
  ///
  /// Done tasks are in the order they were ticked, the latest last, ahead
  /// of any hand placement: the one just ticked off is the one that slides
  /// to the very end, rather than to wherever its creation date put it among
  /// the others already done.
  ///
  /// Priority comes under the hand placement and over the time: a day
  /// somebody has arranged stays as they arranged it, and in one nobody
  /// has, the high-priority tasks lead whatever hour they are at.
  static int _compare(Task a, Task b) {
    if (a.done != b.done) return a.done ? 1 : -1;
    if (a.done) {
      final byTick = (a.completedAt ?? 0).compareTo(b.completedAt ?? 0);
      if (byTick != 0) return byTick;
    }
    if (a.sortOrder != b.sortOrder) {
      if (a.sortOrder == null) return 1;
      if (b.sortOrder == null) return -1;
      return a.sortOrder!.compareTo(b.sortOrder!);
    }
    // Higher priority first among what nobody has placed by hand.
    if (a.priority != b.priority) {
      return b.priority.index.compareTo(a.priority.index);
    }
    if (a.hasTime != b.hasTime) return a.hasTime ? 1 : -1;
    final byDue = (a.dueAt ?? 0).compareTo(b.dueAt ?? 0);
    if (byDue != 0) return byDue;
    return b.createdAt.compareTo(a.createdAt);
  }

  // ---- Task mutations -----------------------------------------------------

  Future<void> add(Task task) async {
    await _db.insert(task);
    rearranging.value++;
    await _reloadAll();
  }

  Future<void> update(Task task) async {
    await _db.update(task);
    rearranging.value++;
    await _reloadAll();
  }

  Future<void> remove(int id) async {
    await _db.delete(id);
    rearranging.value++;
    await _reloadAll();
  }

  /// How long the tick takes to be drawn on a card. Matched to the card's
  /// own settle.
  static const settle = Duration(milliseconds: 240);

  /// How long a ticked card waits, tick drawn, before it is crossed out —
  /// and before a card that is leaving its run starts to go. The tick is
  /// the answer to the tap; being crossed out and leaving are what follow
  /// from it, and they follow a beat later so the tap is seen to have been
  /// taken before the card changes underneath it.
  static const linger = Duration(milliseconds: 250);

  /// How long a crossed-out card that is staying in its run holds still
  /// before the run is read back and it slides to the end of its day — long
  /// enough to be seen crossed out where it was.
  static const hold = Duration(milliseconds: 150);

  /// How long a leaving card takes to fade and close up the gap it leaves.
  /// Matched to the card's own (`TaskCard`).
  static const leave = Duration(milliseconds: 280);

  /// Ticked just before a tick, an untick or an undo has the lists read back
  /// in a new order. Cards note where they stand when it does, and slide from
  /// there to wherever the new order puts them (`SlideIntoPlace`): a
  /// finished task drifts to the end of its day and the ones below it rise,
  /// rather than the card vanishing from one place and turning up in another.
  final ValueNotifier<int> rearranging = ValueNotifier<int>(0);

  // Cards can be mounted in several views. Only the copies of the task
  // whose tick is playing need to change, and unmounted cards need no entry.
  final _taskTicks = <int, _TaskTick>{};

  void addTickListener(int id, VoidCallback listener) =>
      (_taskTicks[id] ??= _TaskTick()).addListener(listener);

  void removeTickListener(int id, VoidCallback listener) {
    final tick = _taskTicks[id];
    if (tick == null) return;
    tick.removeListener(listener);
    if (!tick.inUse) _taskTicks.remove(id);
  }

  /// Tasks shown done, or not, ahead of the lists being read back.
  final Map<int, bool> _shownDone = {};

  /// [task] as it should be drawn right now: ticked the moment it was tapped,
  /// although the list it came from is only read back once the tick is over.
  Task shown(Task task) {
    final done = _shownDone[task.id];
    if (done == null || done == task.done) return task;
    return task.copyWith(
      done: done,
      completedAt: done ? DateTime.now().millisecondsSinceEpoch : null,
      clearCompletedAt: !done,
    );
  }

  /// Tasks whose tick has been drawn and that are not yet crossed out.
  final Set<int> _ticking = {};

  /// Tasks crossed out a moment ago, before the run is read back — the
  /// stretch in which a card that is leaving its run fades out of it.
  final Set<int> _settled = {};

  /// Ticked repeating tasks, which roll on to their next date and so leave
  /// every run they are in.
  final Set<int> _rolling = {};

  /// The latest tick on each task, so a second tap while a card is waiting
  /// — taking it back — stops the first one from finishing.
  final Map<int, int> _ticks = {};
  int _tickCount = 0;

  /// Whether [task]'s tick is drawn but its card not yet crossed out.
  bool isTicking(Task task) => task.id != null && _ticking.contains(task.id);

  /// Whether [task]'s card is fading out of its run. Only cards whose task
  /// will not be in that run once it is read back: a repeating task rolling
  /// on to another date leaves every run, and a done task leaves the overdue
  /// backlog — [fromOverdue] says that is the run being asked about. Any
  /// other ticked task stays where it is, crossed out; fading it out only to
  /// have the reload put it back was a card disappearing and reappearing.
  /// With done tasks hidden, every ticked card leaves.
  bool isLeaving(Task task, {bool fromOverdue = false}) =>
      task.id != null &&
      _settled.contains(task.id) &&
      (fromOverdue || !_showCompleted || _rolling.contains(task.id));

  /// Ticks a task off. A repeating task with a due date is not closed: it
  /// rolls forward to its next occurrence instead, which is what makes a
  /// recurring chore behave like one.
  ///
  /// The database is written at once; what is shown follows in steps. The
  /// tick is drawn on the card where it stands; [linger] later the card is
  /// crossed out, and a card that is leaving its run starts to fade; and
  /// [leave] after that the run is read back. Taken back, a tick goes
  /// straight away — undoing is a correction, not a flourish.
  Future<void> toggleDone(Task task) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = task.id;
    if (id == null) return;
    final written = await _db.setDone(
      id,
      task.occurrence,
      done: !task.done,
      now: now,
    );
    if (written == null) return;
    final rolls = !task.done && !written.done;
    final tick = ++_tickCount;
    _ticks[id] = tick;
    _ticking.remove(id);
    _settled.remove(id);
    _rolling.remove(id);
    // A repeating task is shown ticked too, where it stands, even though
    // what was written is its next date: it is being done today, and that
    // is what the tap should be seen to do.
    final done = rolls || !task.done;
    _shownDone[id] = done;

    if (!done) {
      _taskTicks[id]?.changed();
      await Future<void>.delayed(settle);
      await _readBack(id, tick);
      return;
    }
    _ticking.add(id);
    if (rolls) _rolling.add(id);
    _taskTicks[id]?.changed();

    await Future<void>.delayed(settle + linger);
    if (_ticks[id] == tick) {
      _ticking.remove(id);
      _settled.add(id);
      _taskTicks[id]?.changed();
      // A card that is leaving fades out first; one that is staying only has
      // to be seen crossed out before it moves.
      await Future<void>.delayed(
        rolls || !_showCompleted || _allOverdue.any((t) => t.id == id)
            ? leave
            : hold,
      );
      _settled.remove(id);
      _rolling.remove(id);
    }
    await _readBack(id, tick);
  }

  /// Reads the lists back once a tick on [id] is over, with the cards told
  /// first so they can slide to their new places. What the card was shown
  /// as is dropped only by the latest tick on it, and only once the lists
  /// say the same.
  Future<void> _readBack(int id, int tick) async {
    rearranging.value++;
    await _reloadAll();
    if (_ticks[id] == tick) _shownDone.remove(id);
  }

  /// Takes back the tick made from [original], including its recurrence
  /// advance if it still stands. Unrelated edits remain and the animation
  /// for this tick stops.
  Future<void> restore(Task original) async {
    final id = original.id;
    if (id == null || !await _db.undoCompletion(original)) return;
    _ticks[id] = ++_tickCount;
    _ticking.remove(id);
    _settled.remove(id);
    _rolling.remove(id);
    _shownDone.remove(id);
    _taskTicks[id]?.changed();
    rearranging.value++;
    await _reloadAll();
  }

  /// Moves [task] to [day] — or off the calendar, when null — keeping the
  /// time of day it had.
  ///
  /// With [among], the run it was dropped into in its new order, that order
  /// is written for the whole run, the moved task included. Without, the
  /// task lets go of the place it had in its old day and goes after whatever
  /// the new one already has arranged, the way a task added to it would.
  /// Writes [original] back as it was before a move, for the Undo a card
  /// put off offers. Not [restore], which takes a tick out of the Done log:
  /// a move made no tick.
  Future<void> putBack(Task original) async {
    await _db.update(original);
    rearranging.value++;
    await _reloadAll();
  }

  Future<void> moveToDay(Task task, DateTime? day, {List<Task>? among}) =>
      moveAllToDay([task], day, among: among);

  /// Moves every one of [tasks] to [day], as [moveToDay] moves one — with
  /// one read back for the lot, so they all slide to their new places
  /// together.
  Future<void> moveAllToDay(
    List<Task> tasks,
    DateTime? day, {
    List<Task>? among,
  }) async {
    await _db.updateAll([for (final task in tasks) _movedTo(task, day)]);
    final ids = [
      for (final t in among ?? const <Task>[])
        if (t.id != null) t.id!,
    ];
    if (ids.length > 1) await _db.setOrder(ids);
    rearranging.value++;
    await _reloadAll();
  }

  static Task _movedTo(Task task, DateTime? day) {
    if (day == null) {
      return task.copyWith(
        clearDueAt: true,
        hasTime: false,
        clearSortOrder: true,
        clearSnoozedUntil: true,
      );
    }
    final due = task.due;
    final at = task.hasTime && due != null
        ? DateTime(day.year, day.month, day.day, due.hour, due.minute)
        : dayOf(day);
    // A snooze was a reminder put off on the old date; the new one has its
    // own.
    return task.copyWith(
      dueAt: task.hasTime ? at.millisecondsSinceEpoch : null,
      dueDate: task.hasTime ? null : CivilDate.of(day),
      clearSortOrder: true,
      clearSnoozedUntil: true,
    );
  }

  /// Puts every one of [tasks] in group [id], back on the group's colour —
  /// as the form does when a task changes group.
  Future<void> moveAllToGroup(List<Task> tasks, int id) async {
    await _db.updateAll([
      for (final task in tasks)
        if (task.listId != id) task.copyWith(listId: id, clearStyleId: true),
    ]);
    rearranging.value++;
    await _reloadAll();
  }

  /// Ticks off every one of [tasks] that is still open, or with [done]
  /// false takes the tick back from every one that is done. Each tick is
  /// logged and a repeating task rolls on, as when it is ticked on its card;
  /// the cards are not played through a tick each, only slid to where the
  /// read back puts them.
  Future<void> setAllDone(List<Task> tasks, {required bool done}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final changing = [
      for (final task in tasks)
        if (task.done != done) task,
    ];
    if (done) {
      await _db.completeAll(changing, now);
    } else {
      await _db.reopenAll(changing, now);
    }
    rearranging.value++;
    await _reloadAll();
  }

  /// Marks each of [sent] with what it was sent to and puts it in
  /// progress, as the board says of a task an agent is working on: a done
  /// one is opened again, one in progress already keeps its start. Those
  /// [later] wait for their day as they are, until their worker takes them
  /// up. Either way each waits ([AgentState.waiting]) until its worker
  /// says otherwise: a computer that is off has not begun.
  Future<void> sentToAgents(
    Map<Task, String> sent, {
    Set<Task> later = const {},
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.assignAgents(sent, later, now);
    rearranging.value++;
    await _reloadAll();
  }

  Future<void> removeAll(List<Task> tasks) async {
    await _db.deleteAll([
      for (final task in tasks)
        if (task.id != null) task.id!,
    ]);
    rearranging.value++;
    await _reloadAll();
  }

  /// The task with [id] as it was last read, wherever it is on show.
  Task? taskById(int id) {
    for (final run in [
      _allOverdue,
      _allUpcoming,
      _allUndated,
      for (final day in _allByDay.values) day,
    ]) {
      for (final task in run) {
        if (task.id == id) return task;
      }
    }
    return null;
  }

  /// The task with [id] as the database holds it now, wherever it is —
  /// for a form about to write it back.
  Future<Task?> fresh(int id) => _db.getTask(id);

  /// Puts [task] in the board's column for [stage]. Into Done is a tick like
  /// any other, logged and rolling a repeating task on; out of it is the
  /// tick taken back, so the log forgets it.
  Future<void> moveToStage(Task task, Stage stage) async {
    if (stage == task.stage) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (stage == Stage.done) {
      await _db.complete(task, now);
    } else if (task.done) {
      await _db.setDone(
        task.id!,
        task.occurrence,
        done: false,
        now: now,
        reopenTo: stage,
      );
    } else {
      await _db.update(task.toStage(stage, now));
    }
    rearranging.value++;
    await _reloadAll();
  }

  /// Writes the order a run of tasks was dragged into — the whole run, in the
  /// order it now reads, not just the one that moved.
  Future<void> reorder(List<Task> ordered) async {
    final ids = [
      for (final task in ordered)
        if (task.id != null) task.id!,
    ];
    if (ids.length < 2) return;
    await _db.setOrder(ids);
    await _reloadAll();
  }

  /// Deletes every completed task.
  Future<int> clearCompleted() async {
    final removed = await _db.clearCompleted();
    await _reloadAll();
    return removed;
  }

  /// Reloads whatever the UI currently has on screen after a mutation.
  /// Reads everything back after the database has been replaced under it
  /// by a restore. The group on show may not exist any more, so all are.
  Future<void> reloadRestored() async {
    _group = null;
    await _readSpecialDays();
    await _reloadAll();
  }

  /// Reads added copies without changing the selected group.
  Future<void> reloadImported() => _reloadAll();

  Future<bool> _reloadAll() => _refresh(month: true, lists: true);

  _TaskRefresh? _waiting;
  bool _reading = false;

  /// Requests queued before a read share it. A change that commits during
  /// a read gets another pass, so a partially read snapshot cannot be the
  /// last one published after that change.
  Future<bool> _refresh({
    bool month = false,
    bool lists = false,
    bool rebookPending = false,
  }) {
    if (_disposed) return Future.value(false);
    final batch = _waiting ??= _TaskRefresh();
    batch.month |= month;
    batch.lists |= lists;
    batch.rebookPending |= rebookPending;
    if (!_reading) {
      _reading = true;
      scheduleMicrotask(_drainRefreshes);
    }
    return batch.result.future;
  }

  Future<void> _drainRefreshes() async {
    while (_waiting != null) {
      final batch = _waiting!;
      _waiting = null;
      try {
        if (batch.lists) _lists = await _db.getLists();
        await _readAgenda(month: batch.month);
        if (_disposed) {
          batch.result.complete(false);
          continue;
        }
        notifyListeners();
        batch.result.complete(_afterRead(rebookPending: batch.rebookPending));
      } catch (error, stack) {
        batch.result.completeError(error, stack);
      }
    }
    _reading = false;
  }
}

class _TaskTick extends ChangeNotifier {
  bool get inUse => hasListeners;
  void changed() => notifyListeners();
}

class _TaskRefresh {
  bool month = false;
  bool lists = false;
  bool rebookPending = false;
  final result = Completer<bool>();
}
