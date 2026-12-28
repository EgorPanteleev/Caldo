import 'package:caldo/models/task.dart';
import 'package:caldo/models/task_draft.dart';
import 'package:caldo/utils/days.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final day = CivilDate.of(DateTime(2026, 12, 21));
  final later = CivilDate.of(DateTime(2026, 12, 22));
  final original = Task(
    listId: 1,
    title: 'Water',
    dueDate: day,
    createdAt: 1,
    repeat: Repeat.daily,
    snoozedUntil: 100,
    sortOrder: 3,
    subtasks: const [Subtask('  Leaves  '), Subtask('  ')],
  );

  test('new drafts are unassigned and editing preserves older assignments', () {
    final draft = TaskDraft(listId: 1, title: 'Water upstairs', day: day);
    final created = draft.create(now: 1);
    expect([
      created.agent,
      created.agentState,
      created.claude,
    ], everyElement(isNull));
    final latest = original.copyWith(
      claude: 'opus',
      agent: 'Desktop',
      agentState: 'review',
    );
    final edited = draft.merge(original: original, current: latest);
    expect(edited.title, draft.title);
    expect(edited.claude, latest.claude);
    expect(edited.agent, latest.agent);
    expect(edited.agentState, latest.agentState);
  });

  test('a draft trims text and keeps only nonempty checklist steps', () {
    expect(TaskDraft.titleOf(' \n\t '), isNull);
    final draft = TaskDraft(
      listId: 4,
      title: TaskDraft.titleOf(' Water ')!,
      notes: '  From the tap  ',
      day: day,
      subtasks: const [Subtask('  Leaves  ', done: true), Subtask('  ')],
    );
    final made = draft.create(now: 10, parentId: 7);
    expect(made.listId, 4);
    expect(made.parentId, 7);
    expect(made.createdAt, 10);
    expect(made.title, 'Water');
    expect(made.notes, 'From the tap');
    expect(made.dueDate, day);
    expect(made.hasTime, isFalse);
    expect(made.subtasks, const [Subtask('Leaves', done: true)]);
  });

  test('an untouched date and checklist keep the newer stored values', () {
    final current = original.copyWith(
      hasTime: true,
      dueAt: later.atLocal(minutes: 600).millisecondsSinceEpoch,
      duration: 30,
      repeat: Repeat.weekly,
      notes: 'New notes',
      subtasks: const [Subtask('Stems')],
    );
    final saved = TaskDraft(
      listId: 1,
      title: 'Water outside',
      day: day,
      repeat: Repeat.daily,
      subtasks: const [Subtask('Leaves')],
    ).merge(original: original, current: current);
    expect(saved.title, 'Water outside');
    expect(saved.notes, current.notes);
    expect(saved.dueAt, current.dueAt);
    expect(saved.hasTime, isTrue);
    expect(saved.duration, 30);
    expect(saved.repeat, Repeat.weekly);
    expect(saved.subtasks, current.subtasks);
    expect(saved.snoozedUntil, 100);
    expect(saved.sortOrder, 3);
  });

  test('a new day and repeat change clear the previous reminder and order', () {
    final saved =
        TaskDraft(
          listId: 1,
          title: 'Water',
          day: later,
          minuteOfDay: 15 * 60,
          duration: 40,
          repeat: Repeat.weekly,
        ).merge(
          original: original,
          current: original.copyWith(notes: 'Keep me'),
        );
    expect(saved.due, later.atLocal(minutes: 15 * 60));
    expect(saved.dueDate, isNull);
    expect(saved.hasTime, isTrue);
    expect(saved.notes, 'Keep me');
    expect(saved.duration, 40);
    expect(saved.repeat, Repeat.weekly);
    expect(saved.snoozedUntil, isNull);
    expect(saved.sortOrder, isNull);
  });

  test('clearing a date clears its duration and repeat', () {
    final timed = original.copyWith(
      hasTime: true,
      dueAt: day.atLocal(minutes: 600).millisecondsSinceEpoch,
      duration: 30,
    );
    final saved = TaskDraft(
      listId: 1,
      title: 'Water',
      repeat: Repeat.daily,
    ).merge(original: timed, current: timed);
    expect(saved.due, isNull);
    expect(saved.hasTime, isFalse);
    expect(saved.duration, isNull);
    expect(saved.repeat, Repeat.none);
  });
}
