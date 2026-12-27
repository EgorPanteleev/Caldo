// Standalone profile run with -P caldoBenchmark=true, next to the installed app.
// Uses synthetic rows and Flutter scroll animations. No capture, account or HUD.
import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase;
import 'dart:math' as math;

import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/perf_hud.dart';
import 'package:caldo/widgets/probe_rows.dart';
import 'package:caldo/widgets/scroll_glass.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatUsage;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:xterm/xterm.dart' show TerminalView;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Effects.load();
  runApp(const ScrollProbe());
}

Chat _shell(DateTime now, {int cols = 80, int rows = 24}) => Chat(
  id: 'shell',
  title: 'Shell',
  agent: 'shell',
  inChat: false,
  workerId: 'desk',
  state: ChatState.running,
  updatedAt: now,
  cols: cols,
  rows: rows,
);

void seedScrollProbe() {
  final now = DateTime.now();
  Agents.instance
    ..signedInForTest = true
    ..loaded = true
    ..projects = const [AgentProject(id: 'project', name: 'Caldo')]
    ..workers = [
      AgentWorker(
        id: 'desk',
        name: 'Desk',
        seenAt: now,
        dirs: const [],
        agents: const [AgentKind(id: 'codex', label: 'Codex', subchats: true)],
      ),
    ]
    ..chats = [
      _shell(now),
      for (var i = 0; i < 110; i++)
        Chat(
          id: 'chat-$i',
          title: 'Sample conversation $i',
          agent: 'codex',
          workerId: 'desk',
          inChat: true,
          state: ChatState.finished,
          usage: const ChatUsage(context: 7400, turns: 2),
          updatedAt: now.subtract(Duration(minutes: i)),
        ),
    ]
    ..talksForTest = (id) => TalkFeed.held(id, [
      for (var i = 0; i < 120; i++)
        ChatItem(
          id: 'item-$i',
          seq: i + 1,
          kind: i % 5 == 0 ? 'user' : 'text',
          body: {
            'text':
                'Sample message $i. A few lines of **formatted text** to scroll behind the header and composer.',
          },
          at: now,
        ),
    ]);
}

enum _Page { plain, list, chat, shell }

class ScrollProbe extends StatefulWidget {
  const ScrollProbe({super.key});
  @override
  State<ScrollProbe> createState() => _ProbeState();
}

class _ProbeState extends State<ScrollProbe> {
  final _page = GlobalKey();
  var _listStorage = PageStorageBucket();
  final _report = StringBuffer();
  _Page? _showing;
  var _preset = LookPreset.builtIn.first;
  bool _running = false;

  ScrollPosition _scroll() {
    ScrollPosition? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final pos = (e.state as ScrollableState).position;
        if (pos.axis == Axis.vertical &&
            pos.hasContentDimensions &&
            pos.maxScrollExtent - pos.minScrollExtent > 300) {
          found = pos;
          return;
        }
      }
      e.visitChildren(visit);
    }

    visit(_page.currentContext! as Element);
    return found ?? (throw StateError('No scrollable content'));
  }

  // A driven scroll stops at its target without triggering Android's
  // edge effect. Pull past the bound as a finger would and let it settle.
  Future<void> _pull(ScrollPosition scroll, bool atEnd) async {
    final dy = atEnd ? -160.0 : 160.0;
    final drag = scroll.drag(
      DragStartDetails(globalPosition: Offset.zero),
      () {},
    );
    drag.update(
      DragUpdateDetails(
        globalPosition: Offset(0, dy),
        primaryDelta: dy,
        delta: Offset(0, dy),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    drag.end(DragEndDetails(primaryVelocity: 0));
    await Future<void>.delayed(const Duration(milliseconds: 320));
  }

  Future<void> _run({
    bool long = false,
    bool compare = false,
    bool edge = false,
  }) async {
    if (_running) return;
    _running = true;
    seedScrollProbe();
    final hz = View.of(context).display.refreshRate;
    _report
      ..clear()
      ..writeln(
        "Caldo profile · ${hz.round()} Hz · ${edge
            ? 'edge'
            : long
            ? 'long'
            : 'short'}",
      )
      ..writeln('CPU GPU FPS UI Raster Slow/frames');
    final timings = <FrameTiming>[];
    void collect(List<FrameTiming> batch) => timings.addAll(batch);
    SchedulerBinding.instance.addTimingsCallback(collect);
    final samples = <Map<String, Object?>>[];
    final probe = PerfReadings.log.listen(samples.add);
    try {
      final cases = [
        if (!edge) ('Dark', _Page.plain, 3),
        for (final name in ['Dark', 'Dark Frost', 'Midnight Glass']) ...[
          for (final count in compare ? [1, 3] : [3]) ...[
            (name, _Page.list, count),
            (name, _Page.chat, count),
          ],
        ],
        if (!compare && !edge) ('Midnight Glass', _Page.shell, 1),
      ];
      final windows = <(String, int, int, List<Map<String, Object?>>)>[];
      for (final (name, page, count) in cases) {
        if (!compare) GlassProfile.current = GlassProfile();
        if (compare) ProbeRows.begin(rowsPerImage: count);
        final label = '$name ${page.name}${compare ? " x$count" : ""}';
        if (!mounted) return;
        setState(() {
          _preset = LookPreset.builtIn.singleWhere((p) => p.name == name);
          Look.current = _preset.look;
          _showing = page;
          // Each list sample starts at the top, independent of the last run.
          if (page == _Page.list) _listStorage = PageStorageBucket();
        });
        await Future<void>.delayed(
          Duration(milliseconds: page == _Page.shell ? 200 : 450),
        );
        if (!mounted) return;
        if (page == _Page.shell) {
          void fill(Element e) {
            final view = e.widget;
            if (view is TerminalView) {
              // Match the worker's saved size before the resize debounce.
              // This synthetic shell has no server to acknowledge a resize.
              final agents = Agents.instance;
              agents.chats = [
                _shell(
                  agents.chat('shell')!.updatedAt,
                  cols: view.terminal.viewWidth,
                  rows: view.terminal.viewHeight,
                ),
                ...agents.chats.skip(1),
              ];
              view.terminal.write(
                List.generate(
                  750,
                  (i) =>
                      'Sample terminal output at line $i. A message to scroll.\r\n',
                ).join(),
              );
            } else {
              e.visitChildren(fill);
            }
          }

          fill(_page.currentContext! as Element);
          await Future<void>.delayed(const Duration(milliseconds: 450));
        }
        final scroll = _scroll();
        if (edge) {
          scroll.jumpTo(
            page == _Page.chat
                ? scroll.maxScrollExtent
                : scroll.minScrollExtent,
          );
          await SchedulerBinding.instance.endOfFrame;
        }
        final start = scroll.pixels;
        final distance = long ? 7700.0 : 550.0;
        final end =
            page == _Page.chat || (page == _Page.shell && start > distance)
            ? math.max(scroll.minScrollExtent, start - distance)
            : math.min(scroll.maxScrollExtent, start + distance);
        if ((end - start).abs() < 200) throw StateError('Too little travel');
        final data = <Map<String, Object?>>[];
        if (!compare) {
          debugPrint('CALDOTEST mount $label ${GlassProfile.current}');
          GlassProfile.current = GlassProfile();
        }
        ProbeRows.clearStats();
        final time = Timeline.now;
        final first = samples.length;
        var forward = true;
        while (samples.length < first + 4) {
          if (!mounted) return;
          if (Timeline.now - time > 8000000 ||
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) {
            throw StateError('Run interrupted');
          }
          if (edge) {
            await _pull(scroll, page == _Page.chat);
            continue;
          }
          await scroll.animateTo(
            forward ? end : start,
            duration: Duration(milliseconds: long ? 4900 : 350),
            curve: Curves.linear,
          );
          forward = !forward;
        }
        debugPrint(
          'CALDOTEST stats $label ${compare ? ProbeRows.stats : GlassProfile.current}',
        );
        data.addAll(samples.getRange(first + 2, first + 4));
        windows.add((label, time + 800000, Timeline.now, data));
        // Finish the final scroll frame before mounting the next scene.
        // Otherwise the same frame can include all of the next page build.
        await SchedulerBinding.instance.endOfFrame;
      }
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      for (final (label, from, to, data) in windows) {
        final frames = timings.where((t) {
          final t0 = t.timestampInMicroseconds(FramePhase.buildStart);
          return t0 >= from && t0 < to;
        }).toList();
        final slow = frames.where(
          (t) =>
              math.max(
                t.buildDuration.inMicroseconds,
                t.rasterDuration.inMicroseconds,
              ) >
              1000000 / hz,
        );
        for (final t in slow) {
          debugPrint(
            'CALDOTEST slow $label build=${t.buildDuration.inMicroseconds} raster=${t.rasterDuration.inMicroseconds}',
          );
        }
        final gaps = <int>[];
        for (var i = 1; i < frames.length; i++) {
          final interval =
              frames[i].timestampInMicroseconds(FramePhase.vsyncStart) -
              frames[i - 1].timestampInMicroseconds(FramePhase.vsyncStart);
          if (interval > 1500000 / hz) gaps.add(interval);
        }
        debugPrint(
          'CALDOTEST vsync $label gaps=${gaps.length} maxUs=${gaps.fold<int>(0, math.max)}',
        );
        String avg(String key) {
          final values = data.map((s) => s[key]).whereType<num>();
          if (values.isEmpty) return '—';
          return (values.reduce((a, b) => a + b) / values.length)
              .toStringAsFixed(1);
        }

        _report
          ..writeln(label)
          ..writeln(
            "${['cpu', 'gpu', 'fps', 'ui', 'raster'].map(avg).join('  ')}  ${slow.length}/${frames.length}",
          );
      }
      for (final line in _report.toString().split('\n')) {
        debugPrint('CALDOTEST $line');
      }
    } catch (error) {
      debugPrint('CALDOTEST $error');
      _report.writeln('Stopped — $error');
    } finally {
      GlassProfile.current = null;
      ProbeRows.end();
      unawaited(probe.cancel());
      SchedulerBinding.instance.removeTimingsCallback(collect);
      _running = false;
      if (mounted) setState(() => _showing = null);
    }
  }

  @override
  Widget build(BuildContext context) => MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => TaskProvider()),
      ChangeNotifierProvider(create: (_) => SettingsProvider()),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(_preset.accent, look: _preset.look),
      themeAnimationDuration: Duration.zero,
      home: _showing == null
          ? Scaffold(
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    const Text(
                      'Caldo scroll test',
                      style: TextStyle(fontSize: 24),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _report.isEmpty
                          ? 'Keep this screen open for 35 seconds. The test scrolls sample data without recording video.'
                          : _report.toString(),
                    ),
                    FilledButton(
                      onPressed: _run,
                      child: const Text('Run test'),
                    ),
                    OutlinedButton(
                      onPressed: () => _run(long: true),
                      child: const Text('Long scroll (46 seconds)'),
                    ),
                    OutlinedButton(
                      onPressed: () => _run(long: true, compare: true),
                      child: const Text('Compare row groups (72 seconds)'),
                    ),
                    OutlinedButton(
                      onPressed: () => _run(edge: true),
                      child: const Text('Pull past edges'),
                    ),
                    if (_report.isNotEmpty)
                      OutlinedButton(
                        onPressed: () => Clipboard.setData(
                          ClipboardData(text: _report.toString()),
                        ),
                        child: const Text('Copy results'),
                      ),
                  ],
                ),
              ),
            )
          : AbsorbPointer(
              key: _page,
              child: switch (_showing) {
                _Page.plain => ListView.builder(
                  itemCount: 100,
                  itemExtent: 76,
                  itemBuilder: (_, i) => ColoredBox(
                    color: i.isEven ? Colors.black : Colors.blueGrey,
                  ),
                ),
                _Page.list => PageStorage(
                  bucket: _listStorage,
                  child: const HomeScreen(start: AppScreen.agents),
                ),
                _Page.shell => const ChatScreen(chat: 'shell'),
                _ => const ChatScreen(chat: 'chat-0'),
              },
            ),
    ),
  );
}
