import 'package:caldo_worker/utils/days.dart';
import 'package:caldo_worker/models/task.dart';

/// The editable fields shared by the task form and quick add. The caller
/// resolves the destination group and reads the current task before saving.
class TaskDraft {
  final int listId;
  final String title;
  final String notes;
  final CivilDate? day;
  final int? minuteOfDay;
  final int? duration;
  final Priority priority;
  final Repeat repeat;
  final String? styleId;
  final List<Subtask> subtasks;
  final List<Attachment> attachments;
  final int? remindBefore;
  final String? claude;

  TaskDraft({
    required this.listId,
    required this.title,
    String notes = '',
    this.day,
    this.minuteOfDay,
    this.duration,
    this.priority = Priority.none,
    this.repeat = Repeat.none,
    this.styleId,
    Iterable<Subtask> subtasks = const [],
    List<Attachment> attachments = const [],
    this.remindBefore,
    this.claude,
  }) : notes = notes.trim(),
       subtasks = _cleanSteps(subtasks),
       attachments = List.of(attachments);

  /// Returns a title ready to save, or null if the field is empty.
  static String? titleOf(String? text) {
    final trimmed = text?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  bool get _hasTime => minuteOfDay != null;

  DateTime? get _due =>
      _hasTime ? day?.atLocal(minutes: minuteOfDay!) : day?.calendar;

  static List<Subtask> _cleanSteps(Iterable<Subtask> steps) => [
    for (final step in steps)
      if (titleOf(step.title) case final title?)
        Subtask(title, done: step.done),
  ];

  Task create({required int now, int? parentId}) => Task(
    listId: listId,
    title: title,
    notes: notes,
    dueAt: _hasTime ? _due?.millisecondsSinceEpoch : null,
    dueDate: _hasTime ? null : day,
    hasTime: _hasTime,
    priority: priority,
    repeat: day == null ? Repeat.none : repeat,
    styleId: styleId,
    createdAt: now,
    subtasks: subtasks,
    attachments: attachments,
    remindBefore: remindBefore,
    duration: _hasTime ? duration : null,
    claude: claude,
    parentId: parentId,
  );

  /// Apply the user's changes against the row the form took its values from.
  /// Fields the user left alone come from the latest stored task.
  Task merge({required Task original, required Task current}) {
    T kept<T>(T draft, T was, T stored) => draft == was ? stored : draft;
    List<T> keptList<T>(List<T> draft, List<T> was, List<T> stored) {
      if (draft.length != was.length) return draft;
      for (var i = 0; i < draft.length; i++) {
        if (draft[i] != was[i]) return draft;
      }
      return stored;
    }

    final due = _due;
    final dueMs = _hasTime ? due?.millisecondsSinceEpoch : null;
    final formDate = _hasTime ? null : day;
    // The date and time flag describe one field together.
    final dueMoved =
        _hasTime != original.hasTime ||
        (_hasTime ? dueMs != original.dueAt : formDate != original.dueDate);
    final timed = dueMoved ? _hasTime : current.hasTime;
    final dueAt = timed ? (dueMoved ? dueMs : current.dueAt) : null;
    final date = dueMoved ? formDate : current.dueDate;
    final undated = dueAt == null && date == null;
    final lead = kept(
      remindBefore,
      original.remindBefore,
      current.remindBefore,
    );
    final length = timed
        ? kept(
            _hasTime ? duration : null,
            original.hasTime ? original.duration : null,
            current.duration,
          )
        : null;
    final style = kept(styleId, original.styleId, current.styleId);
    final model = kept(claude, original.claude, current.claude);
    // Snoozes belong to the previous reminder and sort positions to the
    // previous day.
    final reminderMoved = dueMoved || remindBefore != original.remindBefore;
    final dayMoved =
        dueMoved && (due == null ? null : dayOf(due)) != original.dueDay;
    return current.copyWith(
      listId: kept(listId, original.listId, current.listId),
      title: kept(title, original.title.trim(), current.title),
      notes: kept(notes, original.notes.trim(), current.notes),
      dueAt: dueAt,
      dueDate: date,
      clearDueAt: undated,
      hasTime: timed,
      priority: kept(priority, original.priority, current.priority),
      repeat: undated
          ? Repeat.none
          : kept(
              day == null ? Repeat.none : repeat,
              original.repeat,
              current.repeat,
            ),
      styleId: style,
      clearStyleId: style == null,
      subtasks: keptList(
        subtasks,
        _cleanSteps(original.subtasks),
        current.subtasks,
      ),
      attachments: keptList(
        attachments,
        original.attachments,
        current.attachments,
      ),
      remindBefore: lead,
      clearRemindBefore: lead == null,
      clearSnoozedUntil: reminderMoved,
      clearSortOrder: dayMoved,
      duration: length,
      clearDuration: length == null,
      claude: model,
      clearClaude: model == null,
    );
  }
}
