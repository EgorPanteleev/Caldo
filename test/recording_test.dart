import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/recordings_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/recording.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/tweaks.dart';
import 'package:caldo/widgets/perf_hud.dart';
import 'package:caldo/widgets/recording_overlay.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('caldo/record');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('a recording writes its log on the video\'s clock', () async {
    final dir = await Directory.systemTemp.createTemp('caldo_record');
    addTearDown(() => dir.delete(recursive: true));
    final video = '${dir.path}/caldo-test.mp4';
    final other = File('${dir.path}/caldo-other.mp4')
      ..writeAsStringSync('another')
      ..setLastModifiedSync(DateTime(2099));
    final shared = <List<Object?>>[];
    final startedUs = Timeline.now;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'start':
          File(video).writeAsStringSync('video');
          return {
            'path': video,
            'startedUs': startedUs,
            'width': 1072,
            'height': 1920,
            'fps': 60,
          };
        case 'device':
          return {'model': 'test'};
        case 'files':
          return [other.path, video, '${dir.path}/caldo-test.log.jsonl'];
        case 'share':
          shared.add((call.arguments as Map)['files'] as List<Object?>);
          return true;
        case 'stop':
          // Android answers with the video once it is closed.
          await messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall('stopped', video)),
            (_) {},
          );
          return null;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // Sent straight on only while the app is in front.
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    SharedPreferences.setMockInitialValues({});
    final oldLook = Look.current;
    final debugBefore = Tweaks.instance.on;
    addTearDown(() async {
      Look.current = oldLook;
      PerfHud.shown.value = false;
      await Tweaks.instance.setOn(debugBefore);
    });
    await Tweaks.instance.setOn(true);
    PerfHud.shown.value = true;
    Look.current = Look.defaults
        .withEffects(Surface.head, [
          Effect(EffectKind.blur, {'radius': 12}),
        ])
        .withEffects(Surface.ground, [
          Effect(EffectKind.image, {'path': '/private/wallpaper.png'}),
        ]);
    final recording = Recording.instance;
    expect(await recording.start(), isNull);
    expect(recording.on.value, isTrue);
    expect((await recording.look()).single.video, other.path);
    final vsync = Timeline.now;
    PlatformDispatcher.instance.onReportTimings!([
      FrameTiming(
        frameNumber: 123,
        vsyncStart: vsync,
        buildStart: vsync + 1000,
        buildFinish: vsync + 3000,
        rasterStart: vsync + 7000,
        rasterFinish: vsync + 15000,
        rasterFinishWallTime: 0,
      ),
    ]);
    recording.pointer(
      PointerDownEvent(
        timeStamp: Duration(microseconds: startedUs + 250000),
        position: const Offset(100, 200),
      ),
    );
    recording.mark();
    PerfHud.shown.value = false;
    Look.current = Look.defaults;
    await PerfReadings.log.first.timeout(const Duration(seconds: 10));
    await recording.stop();
    // The log stays open a moment for the last frame times.
    while (shared.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    final lines = File('${dir.path}/caldo-test.log.jsonl')
        .readAsLinesSync()
        .map((l) => jsonDecode(l) as Map<String, Object?>)
        .toList();
    final kinds = lines.map((l) => l['k']).toList();
    expect(kinds.first, 'start');
    expect(lines.first['model'], 'test');
    expect(kinds, containsAllInOrder(['touch', 'mark', 'perf', 'stop']));
    final render = lines.where((l) => l['k'] == 'render').toList();
    expect(render, hasLength(2));
    expect(render.first['graphs'], isTrue);
    expect(render.first['numbers'], isTrue);
    expect(
      render.first['hz'],
      lines.first['screen'] is Map
          ? (lines.first['screen'] as Map)['hz']
          : null,
    );
    final effects = render.first['effects'] as Map;
    expect(effects['head'], [
      {'kind': 'blur', 'radius': 12},
    ]);
    expect(effects['ground'], [
      {'kind': 'image'},
    ]);
    expect(render.last['graphs'], isFalse);
    expect(render.last['numbers'], isFalse);
    expect(render.last['effects'], isEmpty);
    final frame = lines.singleWhere((l) => l['k'] == 'frame' && l['n'] == 123);
    expect(frame['vsyncOverhead'], 1.0);
    expect(frame['rasterWait'], 4.0);
    expect(frame['build'], 2.0);
    expect(frame['raster'], 8.0);
    final touch = lines.firstWhere((l) => l['k'] == 'touch');
    expect(touch['t'], 250.0);
    expect(touch['x'], 100.0);
    expect(touch['e'], 'down');
    expect(shared.single, [video, '${dir.path}/caldo-test.log.jsonl']);
    expect(recording.kept.value.first.video, other.path);
  });

  testWidgets('the record button is over the app only with Debug mode on', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final asked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return null; // Nothing started: the button stays a button.
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      Recording.instance.button.value = false;
      Tweaks.instance.clear();
    });

    await tester.pumpWidget(
      const MaterialApp(home: RecordingOverlay(child: SizedBox.expand())),
    );
    Recording.instance.button.value = true;
    await tester.pump();
    expect(find.byKey(recordBadgeKey), findsNothing);

    await tester.runAsync(() => Tweaks.instance.setOn(true));
    await tester.pump();
    final dot = find.byKey(recordBadgeKey);
    expect(dot, findsOneWidget);

    await tester.tap(dot);
    await tester.pump();
    expect(asked, contains('start'));
    expect(Recording.instance.on.value, isFalse);
    expect(dot, findsOneWidget);
  });

  /// A previous recording with its log and a newer video on its own.
  Future<Directory> kept() async {
    final dir = await Directory.systemTemp.createTemp('caldo_kept');
    File('${dir.path}/caldo-test.log.jsonl').writeAsStringSync('{"k":"start"}');
    File(
      '${dir.path}/caldo-test.mp4',
    ).writeAsStringSync('a video, longer than its log');
    File('${dir.path}/caldo-new.mp4')
      ..writeAsStringSync('new')
      ..setLastModifiedSync(DateTime(2099));
    File('${dir.path}/caldo-empty.mp4').createSync();
    File('${dir.path}/caldo-orphan.log.jsonl').writeAsStringSync('orphan');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'files') {
        return dir.listSync().map((f) => f.path).toList();
      }
      return null;
    });
    await Recording.instance.look();
    final before = Attachments.instance.dir;
    Attachments.instance.dir = '${dir.path}/attachments';
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      Recording.instance.kept.value = const [];
      Attachments.instance.dir = before;
      return dir.delete(recursive: true);
    });
    return dir;
  }

  test('a recording is copied in to be sent, the video first', () async {
    await kept();
    final saved = Recording.instance.kept.value;
    expect(saved.map((r) => r.name), ['caldo-new', 'caldo-test']);
    expect(saved.first.log, isNull);
    expect(saved.first.bytes, 3);
    final made = await saved.last.attachments(limit: 100);
    expect(made.attached.map((a) => a.name), [
      'caldo-test.mp4',
      'caldo-test.log.jsonl',
    ]);
    expect(made.attached.first.mime, 'video/mp4');
    expect(
      Attachments.instance.fileOf(made.attached.first)!.existsSync(),
      true,
    );

    // A video over what a chat takes is left out; its log still goes.
    final small = await saved.last.attachments(limit: 20);
    expect(small.attached.map((a) => a.name), ['caldo-test.log.jsonl']);
    expect(small.tooBig, ['caldo-test.mp4']);
  });

  Future<void> openPicker(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(kept);
    final now = DateTime.now();
    Chat chat(String id, String title, String agent, Duration ago) => Chat(
      id: id,
      title: title,
      agent: agent,
      workerId: 'w',
      inChat: true,
      state: ChatState.finished,
      updatedAt: now.subtract(ago),
    );
    final agents = Agents.instance
      ..signedInForTest = true
      ..talksForTest = ((chat) => TalkFeed.held(chat, const []))
      ..workers = [
        AgentWorker(
          id: 'w',
          name: 'Desk',
          seenAt: now,
          dirs: const [],
          agents: const [
            AgentKind(id: 'claude', label: 'Claude', files: true),
            AgentKind(id: 'old', label: 'Old'),
          ],
        ),
      ]
      ..chats = [
        chat('a', 'Older', 'claude', const Duration(hours: 2)),
        chat('b', 'Newer', 'claude', Duration.zero),
        chat('c', 'Takes none', 'old', Duration.zero),
      ];
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..talksForTest = null
        ..workers = const []
        ..chats = const [];
      agents.draftOf('b').value = '';
    });

    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        supportedLocales: S.supported,
        localizationsDelegates: const [
          S.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const RecordingsScreen(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Video only'), findsOneWidget);
    expect(find.textContaining('Video + log'), findsOneWidget);
    await tester.tap(find.byTooltip('Send recording').last);
    await tester.pumpAndSettle();

    // A new chat, then the newest chats that take files, then elsewhere.
    expect(find.text('Send the recording'), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('New chat'), lessThan(top('Newer')));
    expect(top('Newer'), lessThan(top('Older')));
    expect(top('Older'), lessThan(top('Another app')));
    expect(find.text('Takes none'), findsNothing);
  }

  testWidgets('a recording evicted while choosing a chat leaves no draft', (
    tester,
  ) async {
    await openPicker(tester);
    final video = Recording.instance.kept.value.last.video;
    await tester.runAsync(() => File(video).delete());
    await tester.tap(find.text('Newer'));
    await tester.pumpAndSettle();
    final error = find.text('Could not send this recording');
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(Durations.short1));
      await tester.pump();
      if (error.evaluate().isNotEmpty &&
          find.textContaining('Video + log').evaluate().isEmpty) {
        break;
      }
    }
    expect(error, findsOneWidget);
    expect(find.textContaining('Video + log'), findsNothing);
    expect(find.byType(ChatScreen), findsNothing);
    expect(Agents.instance.draftOf('b').value, isEmpty);
  });

  for (final create in [false, true]) {
    testWidgets(
      create
          ? 'an earlier recording opens New chat with its own attachments'
          : 'an earlier recording goes to a recent chat that takes files',
      (tester) async {
        await openPicker(tester);
        await tester.tap(find.text(create ? 'New chat' : 'Newer'));
        final destination = find.byType(create ? NewChatScreen : ChatScreen);
        await tester.pumpAndSettle();
        // A copy checks the input, reads bounded chunks and closes each file.
        // Yield to real I/O between pumps until the completed copies can open.
        for (var i = 0; i < 100 && destination.evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(Durations.short1));
          await tester.pump();
        }
        await tester.pumpAndSettle();

        if (create) {
          final form = tester.widget<NewChatScreen>(destination);
          expect(form.draft, Recording.sentWith);
          expect(form.files.map((a) => a.name), [
            'caldo-test.mp4',
            'caldo-test.log.jsonl',
          ]);
          return;
        }
        final screen = tester.widget<ChatScreen>(destination);
        expect(screen.chat, 'b');
        expect(screen.files.map((a) => a.name), [
          'caldo-test.mp4',
          'caldo-test.log.jsonl',
        ]);
        expect(Agents.instance.draftOf('b').value, Recording.sentWith);
        expect(find.text(Recording.sentWith), findsOneWidget);
      },
    );
  }
}
