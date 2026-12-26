import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/day_hours.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  final day = DateTime(2026, 11, 4);

  Task at(String title, int hour, {int minute = 0, int? duration}) => Task(
    id: title.hashCode,
    listId: 1,
    title: title,
    dueAt: DateTime(2026, 11, 4, hour, minute).millisecondsSinceEpoch,
    hasTime: true,
    duration: duration,
    createdAt: 0,
  );

  Future<void> pump(WidgetTester tester, List<Task> tasks) async {
    // A small phone, so anything drawn past its room fails the run.
    tester.view.physicalSize = const Size(960, 1600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => TaskProvider(),
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: Scaffold(
            body: DayHours(
              date: day,
              tasks: tasks,
              holidays: const [],
              events: const [],
              lists: [TaskList(id: 1, name: 'Personal', createdAt: 0)],
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a block runs from its start to its end', (tester) async {
    await pump(tester, [at('Dentist', 13, duration: 90)]);
    final box = tester.getRect(
      find
          .ancestor(of: find.text('Dentist'), matching: find.byType(Material))
          .first,
    );
    expect(box.height, closeTo(1.5 * DayHours.hour - 2, 0.5));
  });

  testWidgets('blocks that overlap share the width', (tester) async {
    await pump(tester, [
      at('Standup', 10, duration: 60),
      at('Review', 10, minute: 30, duration: 60),
      at('Lunch', 12, duration: 60),
    ]);
    Rect rect(String title) => tester.getRect(
      find
          .ancestor(of: find.text(title), matching: find.byType(Material))
          .first,
    );
    final standup = rect('Standup');
    final review = rect('Review');
    final lunch = rect('Lunch');
    // Side by side, half the width each.
    expect(review.left, greaterThan(standup.right - 1));
    expect(standup.width, closeTo(review.width, 1));
    // Lunch overlaps neither, so it has the whole width.
    expect(lunch.width, greaterThan(standup.width * 1.8));
  });

  testWidgets('all-day tasks use Schedule rows above the timeline', (
    tester,
  ) async {
    await pump(tester, [
      Task(
        id: 1,
        listId: 1,
        title: 'Pay rent',
        dueAt: day.millisecondsSinceEpoch,
        createdAt: 0,
      ),
      at('Gym', 7),
    ]);
    expect(find.widgetWithText(TaskCard, 'Pay rent'), findsOneWidget);
    expect(find.widgetWithText(TaskCard, 'Gym'), findsNothing);
    expect(find.byType(CardGlass), findsNothing);
    expect(find.byKey(taskCardTintKey), findsOneWidget);
    expect(find.text('All day'), findsNothing);
    final card = tester.getRect(find.byType(TaskCard));
    final block = tester.getRect(
      find
          .ancestor(of: find.text('Gym'), matching: find.byType(Material))
          .first,
    );
    final panel = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.panel,
    );
    expect(
      tester.widget<SurfaceBox>(panel).radius,
      BorderRadius.circular(TaskCard.radius),
    );
    expect(
      tester.getRect(panel),
      const EdgeInsets.symmetric(vertical: 4).inflateRect(card),
    );
    expect(card.left, 12);
    expect(card.right, tester.getSize(find.byType(DayHours)).width - 12);
    expect(block.right, card.right);
    expect(
      tester.getTopLeft(find.text('Pay rent')).dy,
      lessThan(tester.getTopLeft(find.text('Gym')).dy),
    );
    await tester.ensureVisible(find.text('Pay rent'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(TaskCard), const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(find.text('Pick day'), findsOneWidget);
  });

  testWidgets('it opens a little above the first thing on the day', (
    tester,
  ) async {
    await pump(tester, [at('Lunch', 13)]);
    await tester.pump();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // Half an hour above one o'clock, under the scroll's top padding.
    expect(position.pixels, closeTo(4 + 12.5 * DayHours.hour, 1));
  });
}
