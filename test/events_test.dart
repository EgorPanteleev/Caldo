import 'package:caldo/providers/events_provider.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/tasks_screen.dart';
import 'package:caldo/services/device_calendars.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/sliver_surface.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

/// Events handed in directly, in place of the phone's calendars.
class _FakeEvents extends EventsProvider {
  final Map<DateTime, List<CalendarEvent>> events;

  _FakeEvents(this.events);

  @override
  Map<DateTime, List<CalendarEvent>> get byDay => events;

  @override
  List<CalendarEvent> on(DateTime day) => events[dayOf(day)] ?? const [];
}

CalendarEvent event({
  required int begin,
  required int end,
  bool allDay = false,
  String title = 'Dentist',
  String calendarName = 'Home',
}) => CalendarEvent.fromMap({
  'id': 1,
  'begin': begin,
  'end': end,
  'allDay': allDay,
  'title': title,
  'colour': 0xFF3F7DE0,
  'calendar': '3',
  'calendarName': calendarName,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });

  Future<void> pumpSchedule(
    WidgetTester tester,
    TaskProvider provider,
    Map<DateTime, List<CalendarEvent>> events,
  ) async {
    tester.view.physicalSize = const Size(960, 1920);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider<EventsProvider>(
            create: (_) => _FakeEvents(events),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const TasksScreen(),
        ),
      ),
    );
    await tester.pump();
  }

  Finder panelOf(Finder row) =>
      find.ancestor(of: row, matching: find.byType(SliverSurface));

  group('the days an event is on', () {
    test('an all-day event keeps its dates whatever the zone', () {
      // Stored at midnight UTC: read in the device's zone, west of
      // Greenwich, that would be the evening before.
      final holiday = event(
        begin: DateTime.utc(2026, 11, 5).millisecondsSinceEpoch,
        end: DateTime.utc(2026, 11, 6).millisecondsSinceEpoch,
        allDay: true,
      );
      expect(holiday.days, [DateTime(2026, 11, 5)]);

      final trip = event(
        begin: DateTime.utc(2026, 11, 5).millisecondsSinceEpoch,
        end: DateTime.utc(2026, 11, 8).millisecondsSinceEpoch,
        allDay: true,
      );
      expect(trip.days, [
        DateTime(2026, 11, 5),
        DateTime(2026, 11, 6),
        DateTime(2026, 11, 7),
      ]);
    });

    test('a timed event is on every day it touches, and no more', () {
      final party = event(
        begin: DateTime(2026, 11, 5, 21).millisecondsSinceEpoch,
        end: DateTime(2026, 11, 6, 2).millisecondsSinceEpoch,
      );
      expect(party.days, [DateTime(2026, 11, 5), DateTime(2026, 11, 6)]);

      // Ending at midnight is ending on the day it started.
      final evening = event(
        begin: DateTime(2026, 11, 5, 20).millisecondsSinceEpoch,
        end: DateTime(2026, 11, 6).millisecondsSinceEpoch,
      );
      expect(evening.days, [DateTime(2026, 11, 5)]);
    });
  });

  testWidgets('Schedule draws a day panel for a calendar event by itself', (
    tester,
  ) async {
    final tomorrow = addDays(dayOf(DateTime.now()), 1);
    final dentist = event(
      begin: tomorrow.add(const Duration(hours: 9)).millisecondsSinceEpoch,
      end: tomorrow.add(const Duration(hours: 10)).millisecondsSinceEpoch,
    );
    late TaskProvider provider;
    await tester.runAsync(() async {
      provider = TaskProvider();
      await provider.loadLists();
      await provider.loadTasks();
    });
    await pumpSchedule(tester, provider, {
      tomorrow: [dentist],
    });

    final row = find.byType(EventCard);
    expect(tester.widget<SliverSurface>(panelOf(row)).surface, Surface.panel);
    expect(find.byType(CardGlass), findsNothing);
    expect(find.text('Dentist'), findsOneWidget);
    expect(find.textContaining('Home'), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byKey(taskCardTickKey)),
      findsNothing,
    );
  });

  testWidgets('Schedule gives an imported holiday the same panel as tasks', (
    tester,
  ) async {
    final today = dayOf(DateTime.now());
    final holiday = event(
      begin: DateTime.utc(
        today.year,
        today.month,
        today.day,
      ).millisecondsSinceEpoch,
      end: DateTime.utc(
        today.year,
        today.month,
        today.day + 1,
      ).millisecondsSinceEpoch,
      allDay: true,
      title: 'New Year Holiday',
      calendarName: 'Holidays in Russia',
    );
    final provider = (await tester.runAsync(seedProvider))!;
    await pumpSchedule(tester, provider, {
      today: [holiday],
    });

    final row = find.byType(EventCard);
    final taskTitle = find.text('Ship');
    final taskRow = find.ancestor(
      of: taskTitle,
      matching: find.byType(TaskCard),
    );
    final holidayTitle = find.text(holiday.title);
    expect(tester.widget(panelOf(row)), same(tester.widget(panelOf(taskRow))));
    expect(tester.getSize(row).width, tester.getSize(taskRow).width);
    expect(tester.getTopLeft(holidayTitle).dx, tester.getTopLeft(taskTitle).dx);
    expect(find.text('All day · Holidays in Russia'), findsOneWidget);
    final icon = find.descendant(
      of: row,
      matching: find.byIcon(Icons.event_outlined),
    );
    final tint = find.descendant(
      of: row,
      matching: find.byKey(taskCardTintKey),
    );
    final fade = tester.getRect(tint);
    expect(fade.contains(tester.getCenter(icon)), isTrue);
    expect(fade.contains(tester.getCenter(holidayTitle)), isTrue);
    final box =
        tester.widget<AnimatedContainer>(tint).decoration as BoxDecoration;
    expect(
      (box.gradient as RadialGradient).colors.first,
      holiday.color.withValues(alpha: 0.10),
    );

    const channel = MethodChannel('caldo/calendars');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    MethodCall? opened;
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened = call;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    DeviceCalendars.enable();
    await tester.tap(holidayTitle);
    await tester.pumpAndSettle();
    expect(opened?.method, 'open');
    expect(opened?.arguments, {
      'id': holiday.eventId,
      'begin': holiday.beginMs,
      'end': holiday.endMs,
    });
  });
}
