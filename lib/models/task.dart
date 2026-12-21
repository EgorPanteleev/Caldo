import 'dart:convert';
import 'dart:typed_data';

// Not Flutter's foundation: the Caldo MCP server (`bin/caldo_mcp.dart`)
// runs this file on plain Dart, so a tick there is the app's tick.
import 'package:meta/meta.dart';
import 'package:pointycastle/digests/sha256.dart';

import '../utils/days.dart';

/// The unit a rule repeats by.
enum RepeatUnit { none, day, week, month, year }

/// How often a task comes back after it is completed: every [every]
/// [unit]s, on chosen [weekdays] when it is weekly, on the month's last day
/// when [monthEnd], and until a date or for a number of rounds.
///
/// The five rules there were before this could say more are kept as
/// constants and stored under their old names (`daily`, `weekly`…), so no
/// row written before needed touching and a plain rule still reads plainly
/// in the database. Anything richer is stored as a short RRULE-like string.
@immutable
class Repeat {
  final RepeatUnit unit;
  final int every;

  /// `DateTime.weekday` values (1 Monday … 7 Sunday) a weekly rule falls
  /// on. Empty means the weekday the task is due on, as it always was.
  final Set<int> weekdays;

  /// Whether a monthly rule falls on the last day of each month rather than
  /// on the due date's day.
  final bool monthEnd;

  final DateTime? _until;

  /// The last calendar day a round may fall on, or null for no end.
  DateTime? get until => _end?.calendar;

  CivilDate? get _end => _until == null ? null : CivilDate.of(_until);

  /// How many rounds are left, this one included, or null for no count.
  final int? left;

  const Repeat({
    this.unit = RepeatUnit.none,
    this.every = 1,
    this.weekdays = const {},
    this.monthEnd = false,
    DateTime? until,
    this.left,
  }) : _until = until;

  static const none = Repeat();
  static const daily = Repeat(unit: RepeatUnit.day);
  static const weekly = Repeat(unit: RepeatUnit.week);
  static const monthly = Repeat(unit: RepeatUnit.month);
  static const yearly = Repeat(unit: RepeatUnit.year);
  static const weekdaysOnly = Repeat(
    unit: RepeatUnit.week,
    weekdays: {1, 2, 3, 4, 5},
  );

  bool get isNone => unit == RepeatUnit.none;

  /// Whether this is one of the five plain rules, which are stored by name.
  bool get _plain =>
      every == 1 &&
      weekdays.isEmpty &&
      !monthEnd &&
      _until == null &&
      left == null;

  static const _names = {
    'none': RepeatUnit.none,
    'daily': RepeatUnit.day,
    'weekly': RepeatUnit.week,
    'monthly': RepeatUnit.month,
    'yearly': RepeatUnit.year,
  };

  static const _freq = {
    RepeatUnit.day: 'DAILY',
    RepeatUnit.week: 'WEEKLY',
    RepeatUnit.month: 'MONTHLY',
    RepeatUnit.year: 'YEARLY',
  };

  /// What is written to the `repeat_rule` column.
  String toRule() {
    if (isNone) return 'none';
    if (_plain) {
      return _names.entries.firstWhere((e) => e.value == unit).key;
    }
    final end = _end;
    return [
      'FREQ=${_freq[unit]}',
      if (every != 1) 'INTERVAL=$every',
      if (weekdays.isNotEmpty) 'BYDAY=${(weekdays.toList()..sort()).join(',')}',
      if (monthEnd) 'BYMONTHDAY=-1',
      if (end != null) "UNTIL=${end.toString().replaceAll('-', '')}",
      if (left != null) 'COUNT=$left',
    ].join(';');
  }

  /// Reads back what [toRule] wrote. Anything unreadable does not repeat:
  /// a task is worth more than a rule that will not parse.
  static Repeat fromRule(String? rule) {
    if (rule == null) return none;
    final plain = _names[rule];
    if (plain != null) return Repeat(unit: plain);
    final parts = {
      for (final part in rule.split(';'))
        if (part.split('=') case [final key, final value]) key: value,
    };
    final unit = _freq.entries
        .where((e) => e.value == parts['FREQ'])
        .firstOrNull
        ?.key;
    if (unit == null) return none;
    final untilText = parts['UNTIL'];
    return Repeat(
      unit: unit,
      every: int.tryParse(parts['INTERVAL'] ?? '')?.clamp(1, 999) ?? 1,
      weekdays: (parts['BYDAY'] ?? '')
          .split(',')
          .map(int.tryParse)
          .whereType<int>()
          .where((n) => n >= 1 && n <= 7)
          .toSet(),
      monthEnd: parts['BYMONTHDAY'] == '-1',
      until: untilText != null && untilText.length == 8
          ? CivilDate.tryParse(
              '${untilText.substring(0, 4)}-${untilText.substring(4, 6)}-'
              '${untilText.substring(6)}',
            )?.asUtc
          : null,
      left: int.tryParse(parts['COUNT'] ?? ''),
    );
  }

  Repeat copyWith({
    RepeatUnit? unit,
    int? every,
    Set<int>? weekdays,
    bool? monthEnd,
    DateTime? until,
    bool clearUntil = false,
    int? left,
    bool clearLeft = false,
  }) => Repeat(
    unit: unit ?? this.unit,
    every: every ?? this.every,
    weekdays: weekdays ?? this.weekdays,
    monthEnd: monthEnd ?? this.monthEnd,
    until: clearUntil ? null : (until ?? _until),
    left: clearLeft ? null : (left ?? this.left),
  );

  /// The rule as it stands for the round after this one: a count of rounds
  /// goes down by the one just done.
  Repeat rolled() => left == null ? this : copyWith(left: left! - 1);

  /// The next due date after [from], or null when there is none — the task
  /// does not repeat, its end date has passed, or this was its last round.
  DateTime? next(DateTime from) {
    if (isNone || (left != null && left! <= 1)) return null;
    final DateTime next = switch (unit) {
      RepeatUnit.none => from,
      RepeatUnit.day => _onDay(from, from.day + every),
      RepeatUnit.week when weekdays.isEmpty => _onDay(
        from,
        from.day + 7 * every,
      ),
      RepeatUnit.week => _nextWeekday(from),
      RepeatUnit.month =>
        monthEnd ? _monthEnd(from, every) : _shiftMonths(from, every),
      RepeatUnit.year => _shiftMonths(from, 12 * every),
    };
    final end = _end;
    if (end != null && CivilDate.of(next).compareTo(end) > 0) {
      return null;
    }
    return next;
  }

  /// [from]'s time of day on day [day] of its month, which may run past
  /// the month's end and on into the next — as `DateTime` allows.
  static DateTime _onDay(DateTime from, int day) =>
      _onDate(from, from.year, from.month, day);

  static DateTime _onDate(DateTime from, int year, int month, int day) =>
      (from.isUtc ? DateTime.utc : DateTime.new)(
        year,
        month,
        day,
        from.hour,
        from.minute,
      );

  /// The next chosen weekday after [from]: later in its own week if one is
  /// left there, otherwise the first in the week [every] weeks on. Weeks
  /// are counted from Monday.
  DateTime _nextWeekday(DateTime from) {
    for (var d = from.weekday + 1; d <= 7; d++) {
      if (weekdays.contains(d)) {
        return _onDay(from, from.day + d - from.weekday);
      }
    }
    final monday = from.day - (from.weekday - 1) + 7 * every;
    final first = weekdays.reduce((a, b) => a < b ? a : b);
    return _onDay(from, monday + first - 1);
  }

  static DateTime _monthEnd(DateTime from, int months) {
    final last = DateTime.utc(from.year, from.month + months + 1, 0);
    return _onDate(from, last.year, last.month, last.day);
  }

  // Clamps to the last day of the target month (31 Jan -> 28/29 Feb).
  static DateTime _shiftMonths(DateTime from, int months) {
    final total = from.month - 1 + months;
    final year = from.year + total ~/ 12;
    final month = total % 12 + 1;
    final lastDay = DateTime.utc(year, month + 1, 0).day;
    return _onDate(from, year, month, from.day.clamp(1, lastDay));
  }

  @override
  bool operator ==(Object other) =>
      other is Repeat &&
      other.unit == unit &&
      other.every == every &&
      other.weekdays.length == weekdays.length &&
      other.weekdays.containsAll(weekdays) &&
      other.monthEnd == monthEnd &&
      other._end == _end &&
      other.left == left;

  @override
  int get hashCode => Object.hash(
    unit,
    every,
    Object.hashAllUnordered(weekdays),
    monthEnd,
    _end,
    left,
  );

  @override
  String toString() => 'Repeat(${toRule()})';
}

/// Task importance. Shown as a coloured flag on the task row.
enum Priority {
  none('None'),
  low('Low'),
  medium('Medium'),
  high('High');

  const Priority(this.label);

  final String label;

  static Priority byIndex(int? index) =>
      index == null || index < 0 || index >= Priority.values.length
      ? Priority.none
      : Priority.values[index];
}

/// The models a task can be handed to ([Task.claude]), by the names
/// `claude --model` takes, which stand for the latest of each.
abstract final class ClaudeModels {
  static const all = ['opus', 'sonnet', 'haiku', 'fable'];

  /// How a model is written: its name, which no language translates.
  static String name(String model) =>
      model.isEmpty ? model : model[0].toUpperCase() + model.substring(1);
}

/// Where an agent stands with a task sent to it ([Task.agentState]):
/// sent, to start once due or once its computer takes it; at work; held
/// up on a question or a permission only the user can give; answered and
/// waiting for the user to look it over and tick it off; or stopped
/// without an answer. The words are what is stored.
abstract final class AgentState {
  static const waiting = 'waiting';
  static const working = 'working';
  static const asking = 'asking';
  static const review = 'review';
  static const failed = 'failed';

  /// What a chat's state on the server says of its task
  /// while it runs, or null for a state that says nothing new: an idle or
  /// finished chat's answer is told by its turn's end instead.
  static String? ofChat(String state) => switch (state) {
    'running' => working,
    'asking' => asking,
    'failed' => failed,
    _ => null,
  };
}

/// What a task's chat is told first: [said] for every task sent together,
/// then, for a subtask, the tasks it is part of ([parents], the outermost
/// first) — what it is a piece of is its context — and last the task as its
/// card holds it: title, when it is due, notes and checklist. Here rather
/// than in the app, as the worker says it again for a task left to start
/// when due, with whatever it holds by then.
String taskMessage(Task task, String said, {List<Task> parents = const []}) {
  final out = StringBuffer();
  if (said.trim().isNotEmpty) out.write('${said.trim()}\n\n');
  if (parents.isNotEmpty) {
    out.writeln(
      'This task is a subtask. What it is part of, the outermost first:',
    );
    for (final parent in parents) {
      out.writeln();
      _describe(out, 'Parent task', parent);
    }
    out.writeln();
  }
  _describe(out, 'Task from Caldo', task);
  return out.toString().trim();
}

/// [task] under [heading]: its title, when it is due, notes and checklist.
void _describe(StringBuffer out, String heading, Task task) {
  out.writeln('$heading: ${task.title.trim()}');
  final due = task.due;
  if (due != null) {
    out.writeln(
      'Due: ${_dayName(due)}${task.hasTime ? ', ${_clock(due)}' : ''}',
    );
  }
  if (task.notes.trim().isNotEmpty) out.write('Notes:\n${task.notes.trim()}\n');
  if (task.subtasks.isNotEmpty) {
    out.writeln('Checklist:');
    for (final step in task.subtasks) {
      out.writeln('- [${step.done ? 'x' : ' '}] ${step.title}');
    }
  }
}

/// A day as an agent reads it best, whatever language the app is in:
/// "Wednesday 25 November 2026".
String _dayName(DateTime d) {
  const days = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
    'Sunday', //
  ];
  const months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July',
    'August', 'September', 'October', 'November', 'December', //
  ];
  return '${days[d.weekday - 1]} ${d.day} ${months[d.month - 1]} ${d.year}';
}

String _clock(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// Where a task stands on the board: not begun, under way, or finished.
/// Only the middle one is stored ([Task.startedAt]); the other two are
/// whether the task is done.
enum Stage { notStarted, inProgress, done }

/// One step of a task's checklist. Kept with the task rather than in a table
/// of its own: a task is written back whole — by Undo, and by a repeating
/// task rolling on — and its checklist has to go with it every time.
class Subtask {
  final String title;
  final bool done;

  const Subtask(this.title, {this.done = false});

  Subtask copyWith({String? title, bool? done}) =>
      Subtask(title ?? this.title, done: done ?? this.done);

  Map<String, Object?> toJson() => {'title': title, 'done': done};

  static Subtask? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = json['title'];
    if (title is! String) return null;
    return Subtask(title, done: json['done'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is Subtask && other.title == title && other.done == done;

  @override
  int get hashCode => Object.hash(title, done);
}

/// A file or photo kept with a task. What is kept is a copy, in Caldo's own
/// storage ([file] names it there; `Attachments` knows where that is), made
/// when it was attached: a link to the original would break the moment it
/// was moved or deleted, and the photo picker only lends a photo for as long
/// as the app that asked is running.
///
/// Kept with the task, as its checklist is, for the same reason: a task is
/// written back whole, and what is attached has to go with it.
class Attachment {
  /// Where the copy is in the attachments directory: a folder of its own,
  /// and in it the copy under the name it came with.
  final String file;

  /// What it was called where it came from — what is shown.
  final String name;

  /// Its media type, as Android gave it.
  final String mime;

  /// Its size in bytes.
  final int size;

  const Attachment({
    required this.file,
    required this.name,
    required this.mime,
    this.size = 0,
  });

  bool get isImage => mime.startsWith('image/');

  static final _localPath = RegExp(r'^([^/\\]+)/([^/\\]+)$');
  static final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');

  /// Paths from old backups can use an older folder name, but must still
  /// point to a file one directory below attachment storage.
  String? get storageFolder {
    final path = _localPath.firstMatch(file);
    if (path == null ||
        file.contains('\u0000') ||
        path[1] == '.' ||
        path[1] == '..' ||
        path[2] == '.' ||
        path[2] == '..') {
      return null;
    }
    return path[1];
  }

  /// Only app-issued UUIDs address an object in cloud storage.
  String? get storageKey {
    final folder = storageFolder;
    return folder != null && _uuid.hasMatch(folder) ? folder : null;
  }

  Map<String, Object?> toJson() => {
    'file': file,
    'name': name,
    'mime': mime,
    'size': size,
  };

  static Attachment? fromJson(Object? json) {
    if (json is! Map) return null;
    final file = json['file'];
    if (file is! String || file.isEmpty) return null;
    final name = json['name'];
    final mime = json['mime'];
    final size = json['size'];
    return Attachment(
      file: file,
      name: name is String ? name : file,
      mime: mime is String ? mime : 'application/octet-stream',
      size: size is int ? size : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Attachment &&
      other.file == file &&
      other.name == name &&
      other.mime == mime &&
      other.size == size;

  @override
  int get hashCode => Object.hash(file, name, mime, size);
}

/// A single to-do item: a title, optional notes, an optional due date (with or
/// without a time of day) and a repeat rule.
class Task {
  final int? id;

  /// The list this task belongs to.
  final int listId;

  final String title;
  final String notes;

  final int? _dueAt;
  final CivilDate? _dueDate;

  /// Whether the task's due date is an instant rather than a calendar day.
  final bool hasTime;

  final bool done;
  final Priority priority;
  final Repeat repeat;

  /// Id of a [ListStyle] overriding the colour this task inherits from its
  /// list, or null to follow the list.
  final String? styleId;

  /// Epoch millis of creation, used for sorting.
  final int createdAt;

  /// Epoch millis the task was last completed, or null while it is open.
  final int? completedAt;

  /// The last completion or reopen applied to this task. Rows written by
  /// older devices can still identify their occurrence by its other fields.
  final String? tickMark;

  /// Where the user has dragged this task within its day, or null if its day
  /// has never been reordered. Null means "wherever the ordinary rules put
  /// it", which is why it is nullable rather than defaulted to zero: a column
  /// of zeros would claim every task had been placed by hand.
  final int? sortOrder;

  /// The task's checklist, in the order it was written.
  final List<Subtask> subtasks;

  /// The files and photos attached to it, in the order they were added.
  final List<Attachment> attachments;

  /// How many minutes ahead of its time the task is announced, or null to
  /// follow Settings. [silent] for a task that is never announced. An all-day
  /// task counts only whole days of it: it is announced at the hour Settings
  /// names, on its day or on one before.
  final int? remindBefore;

  /// Epoch millis a snoozed reminder comes back at, or null. While set, it
  /// is the one time the task is announced — the snooze answers "not now",
  /// and the time worked out from the due date has already gone by.
  final int? snoozedUntil;

  /// Epoch millis the task was put in progress on the board, or null while
  /// it has not been. A tick ends it: a repeating task's next round has not
  /// been started, and a done one is past being in progress.
  final int? startedAt;

  /// How many minutes a timed task lasts, or null for one that only has a
  /// start. Kept as a length rather than an end, so moving the task, rolling
  /// it on or changing its start carries the end along with nothing to
  /// remember.
  final int? duration;

  /// The Claude model the task is handed to on the user's computer, by
  /// the name `claude --model` takes ([ClaudeModels]), or null for one kept
  /// to oneself. `caldo-mcp watch` takes such a task up once it is due and
  /// not started, and writes the answer into its notes.
  final String? claude;

  /// What the task was sent to from Schedule or the calendar, as its card
  /// names it — "Opus", "Codex · gpt-5" — or null. Only a mark: the chat
  /// is the agent's, and nothing takes the task up by it, as the watcher
  /// does by [claude].
  final String? agent;

  /// Where the agent the task went to stands with it ([AgentState]), as
  /// the worker running it last wrote, or null for one never sent. Kept
  /// on the task, not read from its chat, so every card — the widget's,
  /// an unsigned device's — says it with nothing more to ask.
  final String? agentState;

  /// The task this one is a subtask of, or null for one standing alone. A
  /// subtask is a task like any other — its own day, colour, tick and agent —
  /// that an agent sent it is told its parents of ([taskMessage]).
  final int? parentId;

  /// [remindBefore] for a task that is never announced.
  static const silent = -1;

  const Task({
    this.id,
    required this.listId,
    required this.title,
    this.notes = '',
    int? dueAt,
    CivilDate? dueDate,
    this.hasTime = false,
    this.done = false,
    this.priority = Priority.none,
    this.repeat = Repeat.none,
    this.styleId,
    required this.createdAt,
    this.completedAt,
    this.tickMark,
    this.sortOrder,
    this.subtasks = const [],
    this.attachments = const [],
    this.remindBefore,
    this.snoozedUntil,
    this.startedAt,
    this.duration,
    this.claude,
    this.agent,
    this.agentState,
    this.parentId,
  }) : _dueAt = dueAt,
       _dueDate = dueDate;

  /// When a timed task with a length ends, or null.
  DateTime? get end {
    final d = due;
    final minutes = duration;
    if (!hasTime || d == null || minutes == null) return null;
    return d.add(Duration(minutes: minutes));
  }

  /// Whether it has come due by [now]: one with no date at once, an
  /// all-day one on its day, a timed one at its time.
  bool isDueBy(DateTime now) {
    if (dueDate case final day?) {
      return day.compareTo(CivilDate.of(now.toLocal())) <= 0;
    }
    return due?.isAfter(now) != true;
  }

  /// Whether ticking this task off rolls it on to its next date rather than
  /// closing it.
  bool get rollsOn => !done && _nextDue != null;

  DateTime? get _nextDue {
    final date = dueDate?.asUtc ?? due;
    return date == null ? null : repeat.next(date);
  }

  /// The completion state the caller saw. Include the schedule so a tap
  /// queued before a reschedule cannot complete the newly scheduled task.
  /// An older client can complete again without replacing the tick mark.
  String get occurrence => _taskDigest([
    createdAt,
    tickMark,
    done,
    completedAt,
    hasTime,
    if (hasTime) dueAt else dueDate?.toString(),
    repeat.toRule(),
  ]);

  /// Use the identity of the occurrence as the identity of its log entry
  /// on every device. Undo changes the mark, so a subsequent tick is new.
  static String reopenMark(String taskUuid, String occurrence) =>
      'undo-${tickId(taskUuid, occurrence)}';

  static String tickId(String taskUuid, String occurrence) {
    final hex = _taskDigest([taskUuid, occurrence]);
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '8${hex.substring(13, 16)}-8${hex.substring(17, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// This task as it is written back once ticked off at [now]: on its next
  /// date with its checklist cleared, if it repeats, and done otherwise.
  /// Either way a snooze is over — what it was put off for has been done.
  ///
  /// The one definition of a tick, shared by the cards, a reminder's Done and
  /// the home-screen widget, which must not come to disagree about what a
  /// repeating task does.
  Task completed(int now) {
    final nextDue = done ? null : _nextDue;
    if (nextDue != null) {
      final next = _nextRound(now, nextDue);
      return copyWith(
        dueAt: hasTime ? next.millisecondsSinceEpoch : null,
        dueDate: hasTime ? null : CivilDate.of(next),
        repeat: repeat.rolled(),
        completedAt: now,
        clearSnoozedUntil: true,
        clearStartedAt: true,
        // Its next time round has not been worked on by anyone.
        clearAgentState: true,
        // Its next time round starts with nothing on the checklist done.
        subtasks: [for (final s in subtasks) s.copyWith(done: false)],
      );
    }
    return copyWith(
      done: true,
      completedAt: now,
      clearSnoozedUntil: true,
      clearStartedAt: true,
    );
  }

  /// The date a repeating task rolls on to when ticked off at [now]: its
  /// next round, or, if that has gone by already, the first that has not.
  /// Rolled on only one round, a task overdue by a week stayed overdue —
  /// its card faded out of the backlog and came straight back into it, six
  /// ticks short of today. Rounds missed are passed over, not counted off:
  /// they were not done. If the rule ends before today the next round is
  /// kept as it is, so this agrees with [rollsOn] about whether there is one.
  DateTime _nextRound(int now, DateTime next) {
    final at = DateTime.fromMillisecondsSinceEpoch(now);
    final today = hasTime ? dayOf(at) : CivilDate.of(at).asUtc;
    final uncounted = repeat.copyWith(clearLeft: true);
    var round = next;
    // Ten thousand rounds is a daily task untouched for twenty-seven years.
    for (var i = 0; i < 10000 && round.isBefore(today); i++) {
      final after = uncounted.next(round);
      if (after == null) return next;
      round = after;
    }
    return round.isBefore(today) ? next : round;
  }

  /// This task with its tick taken back.
  Task reopened() => copyWith(done: false, clearCompletedAt: true);

  /// This task as it is written back once moved on the board to [stage] at
  /// [now]. Into Done is [completed], so a repeating task rolls on to a
  /// round not yet started; out of it, the tick is taken back.
  Task toStage(Stage stage, int now) => switch (stage) {
    Stage.done => completed(now),
    Stage.inProgress => reopened().copyWith(startedAt: now),
    Stage.notStarted => reopened().copyWith(clearStartedAt: true),
  };

  /// Which of the board's columns this task is in.
  Stage get stage => done
      ? Stage.done
      : startedAt != null
      ? Stage.inProgress
      : Stage.notStarted;

  /// How many of the checklist's steps are ticked.
  int get subtasksDone => subtasks.where((s) => s.done).length;

  /// The date of an all-day task as stored. The numeric fallback is for
  /// legacy readers and callers still handing us a local-midnight epoch.
  CivilDate? get dueDate => hasTime
      ? null
      : _dueDate ?? (_dueAt == null ? null : CivilDate.fromLegacy(_dueAt));

  /// Existing views compare dated tasks with local instants for ordering.
  int? get dueAt => dueDate?.atLocal().millisecondsSinceEpoch ?? _dueAt;

  /// A timed task's instant, or an all-day task's calendar key.
  DateTime? get due =>
      dueDate?.calendar ??
      (_dueAt == null ? null : DateTime.fromMillisecondsSinceEpoch(_dueAt));

  /// The task's stored all-day date or the local day of its timed instant.
  CivilDate? get civilDueDay {
    if (dueDate case final day?) return day;
    final instant = _dueAt;
    return instant == null
        ? null
        : CivilDate.of(DateTime.fromMillisecondsSinceEpoch(instant));
  }

  /// The due date with the time stripped — the calendar day this task sits on.
  DateTime? get dueDay => civilDueDay?.calendar;

  /// True when an open task's due moment is already in the past. All-day tasks
  /// only count as overdue once their whole day has passed.
  bool get isOverdue {
    final d = due;
    if (done || d == null) return false;
    final now = DateTime.now();
    if (dueDate case final day?) {
      return day.compareTo(CivilDate.of(now)) < 0;
    }
    return d.isBefore(now);
  }

  Task copyWith({
    int? id,
    int? listId,
    String? title,
    String? notes,
    int? dueAt,
    CivilDate? dueDate,
    bool clearDueAt = false,
    bool? hasTime,
    bool? done,
    Priority? priority,
    Repeat? repeat,
    String? styleId,
    bool clearStyleId = false,
    int? createdAt,
    int? completedAt,
    bool clearCompletedAt = false,
    String? tickMark,
    int? sortOrder,
    bool clearSortOrder = false,
    List<Subtask>? subtasks,
    List<Attachment>? attachments,
    int? remindBefore,
    bool clearRemindBefore = false,
    int? snoozedUntil,
    bool clearSnoozedUntil = false,
    int? startedAt,
    bool clearStartedAt = false,
    int? duration,
    bool clearDuration = false,
    String? claude,
    bool clearClaude = false,
    String? agent,
    bool clearAgent = false,
    String? agentState,
    bool clearAgentState = false,
    int? parentId,
    bool clearParentId = false,
  }) {
    final timed = hasTime ?? this.hasTime;
    final date = clearDueAt || timed
        ? null
        : dueDate ??
              (dueAt == null ? this.dueDate : CivilDate.fromLegacy(dueAt));
    return Task(
      id: id ?? this.id,
      listId: listId ?? this.listId,
      title: title ?? this.title,
      notes: notes ?? this.notes,
      dueAt: clearDueAt || date != null ? null : (dueAt ?? this.dueAt),
      dueDate: date,
      hasTime: timed,
      done: done ?? this.done,
      priority: priority ?? this.priority,
      repeat: repeat ?? this.repeat,
      styleId: clearStyleId ? null : (styleId ?? this.styleId),
      createdAt: createdAt ?? this.createdAt,
      completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
      tickMark: tickMark ?? this.tickMark,
      sortOrder: clearSortOrder ? null : (sortOrder ?? this.sortOrder),
      subtasks: subtasks ?? this.subtasks,
      attachments: attachments ?? this.attachments,
      remindBefore: clearRemindBefore
          ? null
          : (remindBefore ?? this.remindBefore),
      snoozedUntil: clearSnoozedUntil
          ? null
          : (snoozedUntil ?? this.snoozedUntil),
      startedAt: clearStartedAt ? null : (startedAt ?? this.startedAt),
      duration: clearDuration ? null : (duration ?? this.duration),
      claude: clearClaude ? null : (claude ?? this.claude),
      agent: clearAgent ? null : (agent ?? this.agent),
      agentState: clearAgentState ? null : (agentState ?? this.agentState),
      parentId: clearParentId ? null : (parentId ?? this.parentId),
    );
  }

  Map<String, Object?> toMap() {
    return {
      'id': id,
      'list_id': listId,
      'title': title,
      'notes': notes,
      'due_at': hasTime ? _dueAt : null,
      'due_day': dueDate?.toString(),
      'has_time': hasTime ? 1 : 0,
      'done': done ? 1 : 0,
      'priority': priority.index,
      'repeat_rule': repeat.toRule(),
      'style_id': styleId,
      'created_at': createdAt,
      'completed_at': completedAt,
      'tick_mark': tickMark,
      'sort_order': sortOrder,
      'subtasks': jsonEncode([for (final s in subtasks) s.toJson()]),
      'attachments': jsonEncode([for (final a in attachments) a.toJson()]),
      'remind_before': remindBefore,
      'snoozed_until': snoozedUntil,
      'started_at': startedAt,
      'duration': duration,
      'claude': claude,
      'agent': agent,
      'agent_state': agentState,
      'parent_id': parentId,
    };
  }

  /// Decode the server's date, or return null for an unreadable value.
  /// Legacy timestamp strings follow the old reader's timezone rules. An
  /// all-day timestamp keeps the day that instant showed on this device.
  static ({int? dueAt, CivilDate? dueDate})? dateFromWire(
    Object? value, {
    required bool hasTime,
  }) {
    if (value == null) return (dueAt: null, dueDate: null);
    if (value is String) {
      if (CivilDate.hasIsoShape(value)) {
        final day = CivilDate.tryParse(value);
        if (day == null) return null;
        if (!hasTime) return (dueAt: null, dueDate: day);
      }
      value = DateTime.tryParse(value)?.millisecondsSinceEpoch;
    }
    if (value is! int) return null;
    if (hasTime) return (dueAt: value, dueDate: null);
    try {
      return (dueAt: null, dueDate: CivilDate.fromLegacy(value));
    } on ArgumentError {
      return null;
    }
  }

  /// Older devices already use date strings in `due_at` on the wire.
  static void dateToWire(Map<String, Object?> data) {
    final day = data.remove('due_day');
    if (day != null) {
      data['due_at'] = day;
    } else if (data['due_at'] case final int epoch when data['has_time'] == 0) {
      // v21 upgrade snapshots and queued Undo still carry local epochs.
      data['due_at'] = CivilDate.fromLegacy(epoch).toString();
    }
  }

  factory Task.fromMap(Map<String, Object?> map) {
    final due = map['due_at'];
    return Task(
      id: map['id'] as int?,
      listId: map['list_id'] as int? ?? 1,
      title: map['title'] as String? ?? '',
      notes: map['notes'] as String? ?? '',
      dueAt: due is int ? due : null,
      dueDate: CivilDate.tryParse(map['due_day'] ?? due),
      hasTime: (map['has_time'] as int? ?? 0) == 1,
      done: (map['done'] as int? ?? 0) == 1,
      priority: Priority.byIndex(map['priority'] as int?),
      repeat: Repeat.fromRule(map['repeat_rule'] as String?),
      styleId: map['style_id'] as String?,
      createdAt: map['created_at'] as int? ?? 0,
      completedAt: map['completed_at'] as int?,
      tickMark: map['tick_mark'] as String?,
      sortOrder: map['sort_order'] as int?,
      subtasks: _listFrom(map['subtasks'] as String?, Subtask.fromJson),
      attachments: attachmentsFrom(map['attachments'] as String?),
      remindBefore: map['remind_before'] as int?,
      snoozedUntil: map['snoozed_until'] as int?,
      startedAt: map['started_at'] as int?,
      duration: map['duration'] as int?,
      claude: map['claude'] as String?,
      agent: map['agent'] as String?,
      agentState: map['agent_state'] as String?,
      parentId: map['parent_id'] as int?,
    );
  }

  static List<Attachment> attachmentsFrom(String? text) =>
      _listFrom(text, Attachment.fromJson);

  /// A stored checklist or list of attachments, or none if there is none or
  /// it cannot be read — a task is worth more than a list that will not
  /// parse.
  static List<T> _listFrom<T>(String? text, T? Function(Object?) read) {
    if (text == null || text.isEmpty) return const [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is! List) return const [];
      return [for (final item in decoded) ?read(item)];
    } on FormatException {
      return const [];
    }
  }
}

String _taskDigest(List<Object?> values) => SHA256Digest()
    .process(Uint8List.fromList(utf8.encode(jsonEncode(values))))
    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
    .join();
