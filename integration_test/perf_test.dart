import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/main.dart' as app;
import 'package:caldo/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/utils/days.dart';
import 'package:caldo/widgets/chat_attachment_picker.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:supabase/supabase.dart';

/// Frame times of every tab, and of the popups opening and closing, on a
/// device in profile mode: built with `flutter build apk --profile
/// -P caldoBenchmark=true -t integration_test/perf_test.dart`, an app of
/// its own beside Caldo, run by `tool/perf.sh`, compared by
/// `tool/perf_table.py`.
///
/// Each part is a scroll, a swipe or a popup gone through as a finger
/// would, its frames' build and raster times kept apart; the driver
/// writes them to `build/perf.json`. Built with `--dart-define=PERF_AB=true`
/// it goes on to run Schedule, the vault and the calendar again with the
/// head's and the bar's blurs taken out one by one. Last, Agents, Schedule
/// and the calendar in a heavy look ([heavyLook]); with
/// `--dart-define=PERF_HEAVY_ONLY=true`, those alone. The chat's photo
/// picker over the phone's own photos ([_photos]; `tool/perf_photos.sh`
/// puts some there) alone with `--dart-define=PERF_PHOTOS_ONLY=true`.
/// `PERF_GLASS_ONLY=true` scrolls Schedule and a transcript with both effects.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('frame times', (tester) async {
    await _seed();
    Agents.instance.clientForTest = _agents();
    app.main();
    await _settle(tester, seconds: 4);

    final parts = <String, Object>{};
    Future<void> part(String name, Future<void> Function() run) async {
      final timings = <FrameTiming>[];
      void heard(List<FrameTiming> t) => timings.addAll(t);
      final from = DateTime.now().millisecondsSinceEpoch;
      SchedulerBinding.instance.addTimingsCallback(heard);
      await run();
      // The last frames' timings come in a moment after they are drawn.
      await tester.pump(const Duration(milliseconds: 200));
      SchedulerBinding.instance.removeTimingsCallback(heard);
      parts[name] = {
        'from': from,
        'to': DateTime.now().millisecondsSinceEpoch,
        ..._summary(timings),
      };
    }

    Future<void> tab(String label) async {
      await tester.tap(find.text(label).last);
      await _settle(tester);
    }

    Future<void> view(String label) async {
      await tester.tap(find.text(label).first);
      await _settle(tester);
    }

    final middle = tester.getCenter(find.byType(Scaffold).first);

    if (const bool.fromEnvironment('PERF_GLASS_ONLY')) {
      await Agents.instance.load();
      expect(Agents.instance.chat('chat-0'), isNotNull);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).last,
      );
      final settings = tester
          .element(find.byType(HomeScreen))
          .read<SettingsProvider>();
      final stock = settings.look;
      for (final (label, effects) in [
        ('stock', <Effect>[]),
        ('blur', [Effect(EffectKind.blur)]),
        ('liquid glass', [Effect(EffectKind.refraction)]),
        ('both', [Effect(EffectKind.blur), Effect(EffectKind.refraction)]),
      ]) {
        var look = stock;
        for (final surface in [
          Surface.head,
          Surface.bar,
          Surface.cards,
          Surface.bubble,
          Surface.islands,
        ]) {
          look = look.withEffects(surface, effects);
        }
        await settings.update(look: look);
        await tab('Tasks');
        await part(
          '$label: schedule',
          () => _scroll(tester, middle, rounds: 1),
        );
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(builder: (_) => const ChatScreen(chat: 'chat-0')),
          ),
        );
        await _settle(tester);
        expect(find.byType(TalkView), findsOneWidget);
        expect(find.textContaining('Benchmark message'), findsWidgets);
        await part(
          '$label: transcript',
          () => _scroll(tester, middle, rounds: 1),
        );
        await _back(tester);
      }
      binding.reportData = {'parts': parts};
      Agents.instance.clientForTest = null;
      return;
    }

    // Only the heavy look's parts, to measure a change to the effects
    // quickly.
    if (const bool.fromEnvironment('PERF_HEAVY_ONLY')) {
      await _heavy(tester, part);
      binding.reportData = {'parts': parts};
      Agents.instance.clientForTest = null;
      return;
    }
    if (const bool.fromEnvironment('PERF_PHOTOS_ONLY')) {
      await Agents.instance.load();
      final home = tester.element(find.byType(HomeScreen));
      final settings = home.read<SettingsProvider>();
      final tint = Effect(EffectKind.color, {'colour': 0x404378B4});
      final glass = [
        tint,
        Effect(EffectKind.blur, {'radius': 20.0, 'brightness': 0.9}),
      ];
      var look = settings.look;
      for (final surface in [
        Surface.popups,
        Surface.islands,
        Surface.messageBar,
      ]) {
        look = look.withEffects(surface, glass);
        for (final brightness in Brightness.values) {
          look = look.withColour(surface, brightness, const Color(0x6616202B));
        }
      }
      await settings.update(look: look);
      unawaited(openChat(home, 'chat-0'));
      await _settle(tester);
      final chat = tester.element(find.byType(ChatScreen));
      await _photos(tester, part, context: chat, requirePhotos: true);
      binding.reportData = {'parts': parts};
      Agents.instance.clientForTest = null;
      return;
    }

    await part('schedule scroll', () => _scroll(tester, middle));
    await tab('Calendar');
    await part('calendar open month', () async {
      // The grip's drag: week, month, opened month and back, twice.
      for (var i = 0; i < 2; i++) {
        await _drag(tester, middle.translate(0, -150), const Offset(0, 300));
        await _drag(tester, middle.translate(0, 150), const Offset(0, -300));
      }
    });
    await part('calendar swipe days', () async {
      for (var i = 0; i < 3; i++) {
        await _drag(tester, middle.translate(150, 200), const Offset(-300, 0));
      }
      for (var i = 0; i < 3; i++) {
        await _drag(tester, middle.translate(-150, 200), const Offset(300, 0));
      }
    });
    await part('calendar swipe months', () async {
      for (var i = 0; i < 2; i++) {
        await _drag(tester, middle.translate(150, -150), const Offset(-300, 0));
      }
      for (var i = 0; i < 2; i++) {
        await _drag(tester, middle.translate(-150, -150), const Offset(300, 0));
      }
    });
    await part('tab switching', () async {
      for (final label in [
        'Tasks',
        'Calendar',
        'Vault',
        'Agents',
        'Settings',
      ]) {
        await tester.tap(find.text(label).last);
        await _frames(tester, 30);
      }
    });
    await tab('Tasks');
    await view('Board');
    await part('board scroll', () async {
      await _scroll(tester, middle);
      await _drag(tester, middle, const Offset(-300, 0));
      await _drag(tester, middle, const Offset(300, 0));
    });
    await view('Done');
    await part('done scroll', () => _scroll(tester, middle));
    await view('Schedule');
    await tab('Agents');
    await part('agents scroll', () => _scroll(tester, middle));
    await tab('Vault');
    await part('vault idle', () => _frames(tester, 60));
    await tab('Settings');
    await part('settings scroll', () => _scroll(tester, middle));
    await part('popup page', () async {
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Appearance').first);
        await _frames(tester, 40);
        await _back(tester);
      }
    });
    await tester.tap(find.text('Appearance').first);
    await _settle(tester);
    await part('popup sheet', () async {
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Theme').first);
        await _frames(tester, 40);
        await _back(tester);
      }
    });
    await _back(tester);
    await tab('Tasks');
    await part('popup search', () async {
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byIcon(Icons.search).first);
        await _frames(tester, 40);
        await _back(tester);
      }
    });

    await _photos(tester, part);

    if (const bool.fromEnvironment('PERF_AB')) {
      await _ab(tester, part);
    }
    await _heavy(tester, part);

    binding.reportData = {'parts': parts};
    Agents.instance.clientForTest = null;
  });
}

/// The chat's photo picker over the phone's photos: opened, scrolled
/// through as thumbnails come in, and photos picked and let go.
Future<void> _photos(
  WidgetTester tester,
  Future<void> Function(String, Future<void> Function()) part, {
  BuildContext? context,
  bool requirePhotos = false,
}) async {
  final pickerContext = context ?? tester.element(find.byType(HomeScreen));
  await part('photos open', () async {
    unawaited(showChatAttachmentPicker(pickerContext));
    await _frames(tester, 80);
  });
  if (requirePhotos) expect(find.byType(SliverGrid), findsOneWidget);
  final scroll = find.descendant(
    of: find.byType(DraggableScrollableSheet),
    matching: find.byType(CustomScrollView),
  );
  final controller = tester.widget<CustomScrollView>(scroll).controller!;
  // The sheet first opens all the way, then its photos scroll.
  await part('photos scroll', () async {
    for (var i = 0; i < 3; i++) {
      await _drag(tester, tester.getCenter(scroll), const Offset(0, -260));
    }
    // Keep these drags in the grid so closing is measured in its own phase.
    for (var i = 0; i < 2 && controller.offset >= 150; i++) {
      await _drag(tester, tester.getCenter(scroll), const Offset(0, 150));
    }
  });
  await _settle(tester);
  final marks = find
      .byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.button == true &&
            widget.properties.label == 'Select',
      )
      .hitTestable();
  final count = marks.evaluate().length.clamp(0, 9);
  await part('photos select', () async {
    for (final _ in [1, 2]) {
      for (var i = 0; i < count; i++) {
        await tester.tap(marks.at(i));
        await _frames(tester, 12);
      }
    }
  });
  await part('photos close', () => _back(tester));
}

/// A look as heavy as a user's: the ground a colour in a blend and noise
/// over it, and the rest a colour in a blend, a blur and noise — the shell
/// and everything on a screen glass.
Look heavyLook(Look from) {
  Effect colour(int argb, String blend) => Effect(EffectKind.color, {
    'colour': argb,
    'blend': blendModes.indexOf(blend),
  });
  final noise = Effect(EffectKind.noise, {'noise': 0.3});
  Effect blur(double r) => Effect(EffectKind.blur, {'radius': r});
  var look = from.withEffects(Surface.ground, [
    colour(0x30FF8040, 'overlay'),
    noise,
  ]);
  for (final surface in [Surface.head, Surface.bar]) {
    look = look.withEffects(surface, [
      colour(0x40336699, 'softLight'),
      blur(20),
      noise,
    ]);
  }
  for (final surface in [
    Surface.cards,
    Surface.panel,
    Surface.pills,
    Surface.chips,
    Surface.field,
    Surface.actionBars,
    Surface.bubble,
    Surface.chatCards,
  ]) {
    look = look.withEffects(surface, [
      colour(0x30406080, 'softLight'),
      blur(12),
      noise,
    ]);
  }
  return look;
}

/// Agents, Schedule and the calendar in [heavyLook].
Future<void> _heavy(
  WidgetTester tester,
  Future<void> Function(String, Future<void> Function()) part,
) async {
  final settings = Provider.of<SettingsProvider>(
    tester.element(find.byType(HomeScreen)),
    listen: false,
  );
  final stock = settings.look;
  final middle = tester.getCenter(find.byType(Scaffold).first);
  await settings.update(look: heavyLook(stock));
  await tester.tap(find.text('Agents').last);
  await _settle(tester);
  await part('heavy: agents scroll', () => _scroll(tester, middle));
  await part('heavy: agents idle', () => _frames(tester, 60));
  await tester.tap(find.text('Tasks').last);
  await _settle(tester);
  await part('heavy: schedule scroll', () => _scroll(tester, middle));
  await tester.tap(find.text('Calendar').last);
  await _settle(tester);
  await part('heavy: calendar swipe', () async {
    await _drag(tester, middle.translate(150, 200), const Offset(-300, 0));
    await _drag(tester, middle.translate(-150, 200), const Offset(300, 0));
  });
  await settings.update(look: stock);
}

/// The same scroll and idle with the glass's parts taken out one by one,
/// to tell what each costs.
Future<void> _ab(
  WidgetTester tester,
  Future<void> Function(String, Future<void> Function()) part,
) async {
  final settings = Provider.of<SettingsProvider>(
    tester.element(find.byType(HomeScreen)),
    listen: false,
  );
  final stock = settings.look;
  final middle = tester.getCenter(find.byType(Scaffold).first);
  Effect blur(double r) => Effect(EffectKind.blur, {'radius': r});
  final looks = {
    'stock': stock,
    'no head blur': stock.withEffects(Surface.head, const []),
    'no bar blur': stock.withEffects(Surface.bar, const []),
    'no blur': stock
        .withEffects(Surface.head, const [])
        .withEffects(Surface.bar, const []),
    'blur 6': stock.withEffects(Surface.head, [blur(6)]).withEffects(
      Surface.bar,
      [blur(6)],
    ),
  };
  for (final MapEntry(key: name, value: look) in looks.entries) {
    await settings.update(look: look);
    await tester.tap(find.text('Tasks').last);
    await _settle(tester);
    await part('$name: schedule', () => _scroll(tester, middle));
    await tester.tap(find.text('Vault').last);
    await _settle(tester);
    await part('$name: vault', () => _frames(tester, 60));
    await tester.tap(find.text('Calendar').last);
    await _settle(tester);
    await part('$name: calendar', () async {
      await _drag(tester, middle.translate(150, 200), const Offset(-300, 0));
      await _drag(tester, middle.translate(-150, 200), const Offset(300, 0));
    });
  }
  await settings.update(look: stock);
}

/// Frames' build and raster times, in milliseconds: their middle, the
/// worst tenth, the worst, and how many went over the phone's 120 Hz.
Map<String, Object> _summary(List<FrameTiming> timings) {
  double ms(Duration d) => d.inMicroseconds / 1000;
  Map<String, double> of(List<double> all) {
    if (all.isEmpty) return const {};
    all.sort();
    double at(double q) => all[((all.length - 1) * q).round()];
    return {'p50': at(0.5), 'p90': at(0.9), 'p99': at(0.99), 'worst': all.last};
  }

  final build = [for (final t in timings) ms(t.buildDuration)];
  final raster = [for (final t in timings) ms(t.rasterDuration)];
  return {
    'frames': timings.length,
    'build': of(build),
    'raster': of(raster),
    'over 8.3ms': timings
        .where((t) => ms(t.buildDuration) > 8.3 || ms(t.rasterDuration) > 8.3)
        .length,
  };
}

Future<void> _settle(WidgetTester tester, {int seconds = 1}) =>
    tester.pump(Duration(seconds: seconds));

/// [count] frames drawn as they come.
Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 8));
  }
}

/// A finger dragging [by] from [from] over a third of a second, then let
/// go and what it set going let run out.
Future<void> _drag(WidgetTester tester, Offset from, Offset by) async {
  final gesture = await tester.startGesture(from);
  const steps = 20;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(by / steps.toDouble());
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await _frames(tester, 50);
}

/// Up and down a list, slowly then flung.
Future<void> _scroll(
  WidgetTester tester,
  Offset middle, {
  int rounds = 2,
}) async {
  for (var i = 0; i < rounds; i++) {
    await _drag(tester, middle.translate(0, 200), const Offset(0, -400));
  }
  for (var i = 0; i < rounds; i++) {
    await _drag(tester, middle.translate(0, -200), const Offset(0, 400));
  }
}

Future<void> _back(WidgetTester tester) async {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator).last);
  navigator.pop();
  await _frames(tester, 40);
}

/// A month of tasks round today: some timed, some all day, a few done,
/// in three groups.
Future<void> _seed() async {
  final db = AppDatabase.instance;
  if ((await db.getTasks()).length > 100) return;
  final lists = await db.getLists();
  final now = DateTime.now().millisecondsSinceEpoch;
  final today = dayOf(DateTime.now());
  final groups = [
    lists.first.id!,
    for (final (name, style) in [('Work', 'blue'), ('Home', 'green')])
      (await db.insertList(
        TaskList(name: name, styleId: style, createdAt: now),
      )).id!,
  ];
  for (var i = 0; i < 160; i++) {
    final day = today.add(Duration(days: i % 40 - 10));
    final task = await db.insert(
      Task(
        listId: groups[i % 3],
        title: 'Task number $i ${i.isEven ? 'with a longer title' : ''}',
        notes: i % 4 == 0 ? 'Some notes' : '',
        dueAt: day.add(Duration(hours: 8 + i % 10)).millisecondsSinceEpoch,
        hasTime: i % 3 != 0,
        createdAt: now,
      ),
    );
    if (i % 5 == 0 && i < 50) await db.complete(task, now - i * 60000);
  }
}

/// The agents' server, in memory: a worker and sixty chats.
SupabaseClient _agents() {
  final now = DateTime.now().toUtc();
  String at(int minutes) =>
      now.subtract(Duration(minutes: minutes)).toIso8601String();
  final states = ['idle', 'running', 'finished', 'your_turn', 'asking'];
  final chats = [
    for (var i = 0; i < 60; i++)
      {
        'id': 'chat-$i',
        'worker_id': 'pc',
        'agent': i % 4 == 0 ? 'codex' : 'claude',
        'state': states[i % states.length],
        'title': 'Chat about thing number $i',
        'context': 'What it was about',
        'updated_at': at(i * 17),
        'created_at': at(i * 17 + 60),
        'mode': 'chat',
        'project_name': i % 3 == 0 ? 'Caldo' : null,
        'project_colour': i % 3 == 0 ? '#336699' : null,
      },
  ];
  final client = SupabaseClient(
    'https://example.invalid',
    'anon',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    realtimeClientOptions: RealtimeClientOptions(
      transport: (_, _) => throw StateError('Realtime unavailable'),
    ),
    httpClient: MockClient((request) async {
      final rows = switch (request.url.path) {
        '/rest/v1/workers' => [
          {
            'id': 'pc',
            'name': 'Desktop',
            'agents': const [],
            'seen_at': now.toIso8601String(),
          },
        ],
        '/rest/v1/chats' => chats,
        '/rest/v1/chat_items' => [
          if (request.url.queryParameters['seq']?.startsWith('lt.') != true)
            for (var i = 50; i >= 1; i--)
              {
                'id': 'message-$i',
                'seq': i,
                'kind': i.isEven ? 'user' : 'text',
                'body': {
                  'text':
                      'Benchmark message $i. '
                      'Some text to wrap across a few lines as the chat scrolls.',
                },
                'at': at(50 - i),
              },
        ],
        _ => <Object>[],
      };
      return http.Response(jsonEncode(rows), 200, request: request);
    }),
  );
  return client;
}
