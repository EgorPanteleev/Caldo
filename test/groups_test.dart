import 'package:caldo/db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/groups.dart';
import 'package:caldo/widgets/quick_add_bar.dart';
import 'package:caldo/widgets/selection.dart';
import 'package:caldo/widgets/surface_places.dart';
import 'package:caldo/widgets/tick_off.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/test_db.dart';

/// Groups: one per task, and what the screens can be narrowed to.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initTestDatabase);

  setUp(resetTestDatabase);

  // Loading the settings sets the dates' locale by name, and only the
  // default one is there without asking for it.
  setUpAll(() => initializeDateFormatting());

  Future<TaskList> makeGroup(TaskProvider p, String name) => p.addList(
    TaskList(name: name, createdAt: DateTime.now().millisecondsSinceEpoch),
  );

  test('the screens can show one group, and nothing else follows', () async {
    final today = dayOf(DateTime.now());
    final provider = TaskProvider();
    await provider.loadLists();
    final uni = await makeGroup(provider, 'University');
    final friends = await makeGroup(provider, 'Friends');
    Future<void> add(String title, int list, {int days = 0}) => provider.add(
      Task(
        listId: list,
        title: title,
        dueAt: today.add(Duration(days: days)).millisecondsSinceEpoch,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await add('Essay', uni.id!);
    await add('Lecture', uni.id!, days: 1);
    await add('Pizza', friends.id!);
    await add('Laundry', provider.defaultGroup);
    await add('Old reading', uni.id!, days: -3);

    String titles(Map<DateTime, List<Task>> days) => [
      for (final day in days.keys.toList()..sort())
        for (final t in days[day]!) t.title,
    ].join(', ');

    provider.showGroup(uni.id);
    expect(titles(provider.upcomingByDay), 'Essay, Lecture');
    expect(provider.overdue.map((t) => t.title), ['Old reading']);
    expect(provider.tasksForDay(today).map((t) => t.title), ['Essay']);
    expect(provider.groupForNew, uni.id);
    // The widget and the menu's dot still see everything.
    expect(titles(provider.allUpcomingByDay), contains('Pizza'));
    expect(provider.allOverdue, hasLength(1));

    provider.showGroup(null);
    expect(titles(provider.upcomingByDay), contains('Laundry'));
    expect(provider.groupForNew, provider.defaultGroup);
  });

  test('deleting a group keeps its tasks, in the default group', () async {
    final provider = TaskProvider();
    await provider.loadLists();
    final friends = await makeGroup(provider, 'Friends');
    await provider.add(Task(listId: friends.id!, title: 'Pizza', createdAt: 1));
    provider.showGroup(friends.id);

    await provider.deleteList(friends.id!);
    expect(provider.lists.map((l) => l.name), ['Personal']);
    expect((await taskNamed('Pizza')).listId, provider.defaultGroup);
    expect(provider.group, isNull);

    // The default group is the one thing that cannot go.
    await provider.deleteList(provider.defaultGroup);
    expect(provider.lists, hasLength(1));
  });

  test('the colour new tasks used to start in becomes the default '
      "group's", () async {
    SharedPreferences.setMockInitialValues({'default_task_style': 'green'});
    await SettingsProvider().load();
    final lists = await AppDatabase.instance.getLists();
    expect(lists.first.styleId, 'green');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('default_task_style'), isNull);
  });

  test('the groups keep the order they are dragged into, and the default '
      'stays the oldest', () async {
    final provider = TaskProvider();
    await provider.loadLists();
    final personal = provider.defaultGroup;
    final uni = await makeGroup(provider, 'University');
    await makeGroup(provider, 'Friends');

    await provider.reorderLists([
      uni,
      ...provider.lists.where((l) => l.id != uni.id),
    ]);
    await provider.loadLists();
    expect(provider.lists.map((l) => l.name), [
      'University',
      'Personal',
      'Friends',
    ]);
    expect(provider.defaultGroup, personal);

    // One made after the arranging goes at the end, where its plus was.
    await makeGroup(provider, 'Gym');
    expect(provider.lists.last.name, 'Gym');
  });

  group('the row of chips', () {
    Future<TaskProvider> pumpChips(WidgetTester tester) async {
      late TaskProvider provider;
      await tester.runAsync(() async {
        provider = TaskProvider();
        await provider.loadLists();
        await makeGroup(provider, 'University');
        await makeGroup(provider, 'Friends');
      });
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.dark(AppAccent.presets.first),
            home: const Scaffold(
              body: Center(
                child: SizedBox(width: double.infinity, child: GroupChips()),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return provider;
    }

    testWidgets('a chip held and carried moves along the row', (tester) async {
      final provider = await pumpChips(tester);
      await tester.tap(find.text('Friends'));
      await tester.pumpAndSettle();
      final from = tester.getCenter(find.text('Friends'));
      final to = tester.getCenter(find.text('Personal'));
      final gesture = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(
          Offset.lerp(from, to - const Offset(30, 0), i / 10)!,
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      final pill = find.byType(PillSurface);
      expect(pill, findsOneWidget);
      expect(tester.getCenter(pill).dx, lessThan(from.dx));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(provider.lists.map((l) => l.name), [
        'Friends',
        'Personal',
        'University',
      ]);
      expect(provider.group, provider.lists.first.id);
      expect(pill, findsOneWidget);
      final selected = find.ancestor(
        of: find.text('Friends'),
        matching: find.byType(IslandTab),
      );
      expect(tester.getCenter(pill).dx, tester.getCenter(selected).dx);
      expect(find.byKey(groupNameFieldKey), findsNothing);
    });

    testWidgets('the groups are folders in one track, only the one on show '
        'on a pill', (tester) async {
      final provider = await pumpChips(tester);
      expect(find.byType(Island), findsOneWidget);
      // All, the three groups and the plus, and the plus has no words.
      expect(find.byType(IslandTab), findsNWidgets(5));
      final pill = find.byType(PillSurface);
      Finder tab(String name) =>
          find.ancestor(of: find.text(name), matching: find.byType(IslandTab));
      final start = tester.getCenter(tab('All')).dx;
      expect(pill, findsOneWidget);
      expect(tester.getCenter(pill).dx, start);

      await tester.tap(find.text('University'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final end = tester.getCenter(tab('University')).dx;
      expect(pill, findsOneWidget);
      expect(tester.getCenter(pill).dx, inExclusiveRange(start, end));
      await tester.pumpAndSettle();
      expect(provider.group, provider.lists[1].id);
      expect(pill, findsOneWidget);
      expect(tester.getCenter(pill).dx, end);
    });

    testWidgets('a chip held and let go where it was opens it', (tester) async {
      final provider = await pumpChips(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('University')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byKey(groupNameFieldKey), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(groupNameFieldKey))
            .controller!
            .text,
        'University',
      );
      expect(provider.lists.map((l) => l.name), [
        'Personal',
        'University',
        'Friends',
      ]);
    });
  });

  testWidgets('the open field hands a task to a Claude model, or none', (
    tester,
  ) async {
    late TaskProvider provider;
    await tester.runAsync(() async {
      provider = TaskProvider();
      await provider.loadLists();
    });
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final filed = <String?>[];
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: SelectionScope(
              child: UndoScope(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: QuickAddBar(
                    date: DateTime.now(),
                    controller: controller,
                    onSubmit: (_, _, claude) => filed.add(claude),
                    onFullForm: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    // Offered with one group too, where there is no group chip beside it.
    expect(find.byKey(quickAddGroupsKey), findsNothing);
    expect(find.byKey(quickAddClaudeKey), findsOneWidget);

    await tester.tap(find.byKey(quickAddClaudeKey));
    await tester.pumpAndSettle();
    expect(find.text("Don't send"), findsOneWidget);
    await tester.tap(find.text('Opus'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(quickAddClaudeKey),
        matching: find.text('Opus'),
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'Tidy the downloads');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();

    // The next task starts on none again.
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text('Opus'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Laundry');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();
    expect(filed, ['opus', null]);
  });

  testWidgets('with every group on show, the open field offers the groups '
      'to file into', (tester) async {
    late TaskProvider provider;
    late TaskList uni;
    await tester.runAsync(() async {
      provider = TaskProvider();
      await provider.loadLists();
      uni = await makeGroup(provider, 'University');
    });
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final filed = <int?>[];
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: Scaffold(
            // As the screens do: the keyboard rides over them.
            resizeToAvoidBottomInset: false,
            body: SelectionScope(
              child: UndoScope(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: QuickAddBar(
                    date: DateTime.now(),
                    controller: controller,
                    onSubmit: (group, _, _) => filed.add(group),
                    onFullForm: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(quickAddGroupsKey), findsNothing);

    // The keyboard comes up as the field is opened; a test has to say so.
    void keyboard(bool up) =>
        tester.view.viewInsets = FakeViewPadding(bottom: up ? 300 : 0);
    addTearDown(tester.view.resetViewInsets);

    await tester.tap(find.byType(TextField));
    keyboard(true);
    await tester.pumpAndSettle();
    expect(find.byKey(quickAddGroupsKey), findsOneWidget);

    // The plus under the title offers what can be attached, laid over the
    // screen rather than pushed, so the field keeps the keyboard.
    await tester.tap(find.byKey(quickAddAttachKey));
    await tester.pumpAndSettle();
    expect(find.text('Photo'), findsOneWidget);
    await tester.tap(find.byKey(quickAddAttachKey));
    await tester.pumpAndSettle();
    expect(find.text('Photo'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );

    // Back puts the keyboard away and leaves the field open; the groups go
    // with the keys, and come back with them.
    keyboard(false);
    await tester.pumpAndSettle();
    expect(find.byKey(quickAddGroupsKey), findsNothing);
    expect(find.byKey(quickAddAttachKey), findsNothing);
    keyboard(true);
    await tester.pumpAndSettle();
    // The chip under the title opens the groups; picking one closes them.
    await tester.tap(find.byKey(quickAddGroupsKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('University'));
    await tester.pumpAndSettle();
    expect(find.text('University'), findsOneWidget);
    // Picking a group keeps the field, and the keyboard, open.
    expect(find.byKey(quickAddGroupsKey), findsOneWidget);
    expect(find.byKey(quickAddButtonKey), findsOneWidget);
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(quickAddButtonKey),
              matching: find.byType(Icon),
            ),
          )
          .icon,
      Icons.check_rounded,
    );
    await tester.enterText(find.byType(TextField), 'Essay');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();
    expect(filed, [uni.id]);
    expect(find.byKey(quickAddGroupsKey), findsNothing);

    // Opened again, it is back on the default.
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Laundry');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();
    expect(filed, [uni.id, null]);

    // With one group on show the chip is still offered, starting on that
    // group, and another can be picked.
    provider.showGroup(uni.id);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.byKey(quickAddGroupsKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(quickAddGroupsKey),
        matching: find.text('University'),
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'Thesis');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();
    expect(filed, [uni.id, null, null]);

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(quickAddGroupsKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Personal').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Groceries');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();
    expect(filed.last, provider.defaultGroup);
  });
}
