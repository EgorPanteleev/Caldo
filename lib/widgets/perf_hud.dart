import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../theme/tweaks.dart';
import 'frame_graph.dart';

part 'perf_panel.dart';

/// Settings › Debug's performance monitor. Sample and draw once a second
/// so the panel itself only asks for one frame per second while idle.
class PerfHud extends StatelessWidget {
  /// Keep the switch for this session, even while Debug mode is off.
  static final shown = ValueNotifier<bool>(false);

  static bool get visible => shown.value && Tweaks.instance.on;

  final Widget child;

  const PerfHud({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // Always the same Stack, so switching the monitor on or off never
    // remounts the app beneath them.
    return ListenableBuilder(
      listenable: Listenable.merge([shown, Tweaks.instance]),
      builder: (context, _) => Stack(
        fit: StackFit.expand,
        children: [child, if (visible) const _Hud()],
      ),
    );
  }
}

/// One set of /proc and GPU reads even when recording with the HUD open.
/// Dropping the last subscription discards that session's frame history.
abstract final class PerfReadings {
  static final _samples = StreamController<_Reading>.broadcast(
    onListen: _start,
    onCancel: _stop,
  );
  static Timer? _timer;
  static _Probe? _probe;

  static Stream<Map<String, Object?>> get log =>
      _samples.stream.map((reading) => reading.toJson());

  static void _start() {
    final probe = _probe = _Probe()..start();
    var busy = false;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (busy) return;
      busy = true;
      try {
        final reading = await probe.read();
        if (probe == _probe) _samples.add(reading);
      } finally {
        busy = false;
      }
    });
  }

  static void _stop() {
    _timer?.cancel();
    _timer = null;
    _probe?.stop();
    _probe = null;
  }
}

class _Hud extends StatefulWidget {
  const _Hud();

  @override
  State<_Hud> createState() => _HudState();
}

class _HudState extends State<_Hud> {
  late final StreamSubscription<_Reading> _subscription;
  _Reading? _reading;

  bool _collapsed = false;
  Offset? _at;
  final _box = GlobalKey();

  // A repaint boundary retains drawing commands. Keep the pixels too,
  // so a scroll doesn't rasterize both plots and all the labels at 120 Hz.
  final _snapshot = SnapshotController(allowSnapshotting: true);

  @override
  void initState() {
    super.initState();
    _subscription = PerfReadings._samples.stream.listen((reading) {
      _snapshot.clear();
      setState(() => _reading = reading);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _snapshot.clear();
  }

  @override
  void dispose() {
    _snapshot.dispose();
    _subscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rate = View.of(context).display.refreshRate;
    // Keep changing keyboard insets out of the snapshot's dependencies.
    // Even when space gets tight, scale the cached pixels at their usual size.
    final panel = FittedBox(
      key: _box,
      fit: BoxFit.scaleDown,
      child: RepaintBoundary(
        child: SnapshotWidget(
          controller: _snapshot,
          autoresize: true,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: _Panel(
              reading: _reading,
              hz: rate > 0 ? rate : 60,
              collapsed: _collapsed,
            ),
          ),
        ),
      ),
    );
    return Builder(builder: (context) => _place(context, panel));
  }

  Widget _place(BuildContext context, Widget panel) {
    final padding =
        MediaQuery.paddingOf(context) +
        MediaQuery.viewInsetsOf(context) +
        const EdgeInsets.all(10);
    return Positioned.fill(
      child: Padding(
        padding: padding,
        child: CustomSingleChildLayout(
          delegate: _Placement(_at),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _collapsed = !_collapsed),
            onPanUpdate: (d) {
              final box = _box.currentContext?.findRenderObject() as RenderBox?;
              if (box == null) return;
              final origin = box.localToGlobal(Offset.zero) - padding.topLeft;
              setState(() => _at = origin + d.delta);
            },
            child: panel,
          ),
        ),
      ),
    );
  }
}

/// One second's worth of numbers.
class _Reading {
  final int fps;

  /// Animations asking for frames as the reading was taken. Above none
  /// with nothing moving on screen, something is drawing for nothing.
  final int tickers;
  final _FrameStats frames;
  final int jankSince;
  final List<FrameTiming> recent;

  /// Of one core, as `top` counts: two busy cores are 200%.
  final double? cpu;
  final double? ui;
  final double? raster;
  final int cores;
  final double? gpu;
  final int? rss;
  final int? available;
  final int? threads;
  final double? temp;

  const _Reading({
    required this.fps,
    required this.tickers,
    required this.frames,
    required this.jankSince,
    required this.recent,
    required this.cpu,
    required this.ui,
    required this.raster,
    required this.cores,
    required this.gpu,
    required this.rss,
    required this.available,
    required this.threads,
    required this.temp,
  });

  /// Rounded to what is worth reading; frame by frame times are logged
  /// apart, so the graphs are left out.
  Map<String, Object?> toJson() {
    double? one(double? v) => v == null ? null : (v * 10).round() / 10;
    return {
      'fps': fps,
      'tickers': tickers,
      'slow': frames.janky,
      'buildAvg': one(frames.buildAvg),
      'buildMax': one(frames.buildMax),
      'rasterAvg': one(frames.rasterAvg),
      'rasterMax': one(frames.rasterMax),
      'cpu': one(cpu),
      'ui': one(ui),
      'raster': one(raster),
      'gpu': one(gpu),
      'rssMb': rss == null ? null : rss! >> 20,
      'freeMb': available == null ? null : available! >> 20,
      'threads': threads,
      'temp': one(temp),
    };
  }
}

class _FrameStats {
  final int count;
  final int janky;
  final double buildAvg, buildMax, rasterAvg, rasterMax;

  const _FrameStats({
    required this.count,
    required this.janky,
    required this.buildAvg,
    required this.buildMax,
    required this.rasterAvg,
    required this.rasterMax,
  });
}

/// Gathers the numbers: frames as the engine reports them, and the rest
/// from `/proc` and `/sys`, which both Android and Linux have. What the
/// system won't let an app read (most GPUs on Android, often temperatures)
/// comes back null and shows as a dash.
class _Probe {
  /// The engine hands timings over in batches — in release, about once a
  /// second — so the times shown are of the frames reported in the last
  /// two seconds, not of exactly the last one.
  static const _window = Duration(seconds: 2);

  final _timings = <(DateTime, FrameTiming)>[];
  final _recent = <FrameTiming>[];
  int _jankSince = 0;
  double _budgetMs = 1000 / 60;

  _Ticks? _lastTicks;
  // The process stat already includes every thread. For the breakdown,
  // always read main, UI, raster and new IDs. Recheck the others in batches
  // in case a thread changed its name after launch or an ID was reused.
  Set<String> _others = {};
  int _batch = 0;
  static const _batches = 12;
  DateTime? _lastAt;
  String? _gpuPath;
  bool _gpuLooked = false;
  List<String>? _thermal;

  void start() {
    _updateBudget();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _countFrames();
    _framesSeen = _frames;
  }

  void stop() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }

  /// Frames begun on the UI thread, counted as they begin, which the
  /// batched timings can't do to the second. A persistent callback asks
  /// for no frame of its own, but can't be taken off again: there is one
  /// for the app's life, counting whether shown or not.
  static int _frames = 0;
  static bool _counting = false;
  int _framesSeen = 0;

  static void _countFrames() {
    if (_counting) return;
    _counting = true;
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _frames++);
  }

  void _onTimings(List<FrameTiming> timings) {
    final now = DateTime.now();
    for (final t in timings) {
      _timings.add((now, t));
      _recent.add(t);
      if (_overBudget(t)) _jankSince++;
    }
    if (_recent.length > FrameGraph.capacity) {
      _recent.removeRange(0, _recent.length - FrameGraph.capacity);
    }
  }

  bool _overBudget(FrameTiming t) =>
      t.buildDuration.inMicroseconds / 1000 > _budgetMs ||
      t.rasterDuration.inMicroseconds / 1000 > _budgetMs;

  void _updateBudget() {
    final dispatcher = SchedulerBinding.instance.platformDispatcher;
    final view = dispatcher.implicitView ?? dispatcher.views.firstOrNull;
    final hz = view?.display.refreshRate ?? 0;
    _budgetMs = 1000 / (hz > 0 ? hz : 60);
  }

  Future<_Reading> read() async {
    _updateBudget();
    final now = DateTime.now();
    _timings.removeWhere((e) => now.difference(e.$1) > _window);
    final fps = _frames - _framesSeen;
    _framesSeen = _frames;

    final ticks = await _readTicks();
    double? cpu, ui, raster;
    final last = _lastTicks, lastAt = _lastAt;
    if (ticks != null && last != null && lastAt != null) {
      // Ticks are hundredths of a second on both Android and Linux.
      final elapsed = now.difference(lastAt).inMicroseconds / 1e6 * 100;
      if (elapsed > 0) {
        double share(int a, int b) => (a - b) / elapsed * 100;
        cpu = share(ticks.process, last.process);
        ui = share(ticks.ui, last.ui);
        raster = share(ticks.raster, last.raster);
      }
    }
    _lastTicks = ticks;
    _lastAt = now;

    return _Reading(
      fps: fps,
      tickers: SchedulerBinding.instance.transientCallbackCount,
      frames: _stats(),
      jankSince: _jankSince,
      recent: List.of(_recent),
      cpu: cpu,
      ui: ui,
      raster: raster,
      cores: Platform.numberOfProcessors,
      gpu: await _readGpu(),
      rss: ProcessInfo.currentRss,
      available: await _readAvailable(),
      threads: ticks?.threads,
      temp: await _readTemp(),
    );
  }

  _FrameStats _stats() {
    if (_timings.isEmpty) {
      return const _FrameStats(
        count: 0,
        janky: 0,
        buildAvg: 0,
        buildMax: 0,
        rasterAvg: 0,
        rasterMax: 0,
      );
    }
    var build = 0.0, buildMax = 0.0, raster = 0.0, rasterMax = 0.0;
    var janky = 0;
    for (final (_, t) in _timings) {
      final b = t.buildDuration.inMicroseconds / 1000;
      final r = t.rasterDuration.inMicroseconds / 1000;
      build += b;
      raster += r;
      buildMax = math.max(buildMax, b);
      rasterMax = math.max(rasterMax, r);
      if (_overBudget(t)) janky++;
    }
    final n = _timings.length;
    return _FrameStats(
      count: n,
      janky: janky,
      buildAvg: build / n,
      buildMax: buildMax,
      rasterAvg: raster / n,
      rasterMax: rasterMax,
    );
  }

  /// The process's CPU ticks, and those of the threads Dart and the
  /// rasteriser run on. Flutter names its raster thread `N.raster`; Dart
  /// runs on `N.ui` where there is one, and on the main thread where the
  /// engine has merged the two (Android, since Flutter 3.29).
  Future<_Ticks?> _readTicks() async {
    try {
      final process = _cpuOf(await File('/proc/self/stat').readAsString());
      final self = Directory('/proc/self/task');
      var ui = 0, raster = 0, threads = 0;
      int? main;
      var namedUi = false;
      final mainTask = '/$pid';
      final others = <String>{};
      await for (final task in self.list()) {
        threads++;
        if (_others.contains(task.path) &&
            task.path.hashCode % _batches != _batch) {
          others.add(task.path);
          continue;
        }
        final String stat;
        try {
          stat = await File('${task.path}/stat').readAsString();
        } on FileSystemException {
          continue; // Ended since it was listed.
        }
        final name = stat.substring(
          stat.indexOf('(') + 1,
          stat.lastIndexOf(')'),
        );
        final isMain = task.path.endsWith(mainTask);
        if (name.endsWith('.raster')) {
          raster += _cpuOf(stat);
        } else if (name.endsWith('.ui')) {
          ui += _cpuOf(stat);
          namedUi = true;
        } else if (isMain) {
          main = _cpuOf(stat);
        } else {
          others.add(task.path);
        }
      }
      _others = others;
      _batch = (_batch + 1) % _batches;
      return _Ticks(
        process: process,
        ui: namedUi ? ui : (main ?? 0),
        raster: raster,
        threads: threads,
      );
    } on FileSystemException {
      return null;
    }
  }

  /// utime + stime from a `stat` line: the 14th and 15th fields, counted
  /// after the name, which may itself hold spaces and brackets.
  static int _cpuOf(String stat) {
    final rest = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    // rest[0] is field 3 (state), so fields 14 and 15 are rest[11], rest[12].
    return int.parse(rest[11]) + int.parse(rest[12]);
  }

  /// The few places a GPU's load is written down: Qualcomm's and Mali's on
  /// phones, AMD's on a Linux desktop. Looked for once; SELinux keeps most
  /// phones' from an app.
  static const _gpuPaths = [
    '/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage',
    '/sys/kernel/gpu/gpu_busy',
    '/sys/class/misc/mali0/device/utilization',
    '/sys/class/drm/card0/device/gpu_busy_percent',
    '/sys/class/drm/card1/device/gpu_busy_percent',
  ];

  Future<double?> _readGpu() async {
    if (!_gpuLooked) {
      _gpuLooked = true;
      for (final path in _gpuPaths) {
        if (await _gpuAt(path) != null) {
          _gpuPath = path;
          break;
        }
      }
    }
    final path = _gpuPath;
    return path == null ? null : _gpuAt(path);
  }

  static Future<double?> _gpuAt(String path) async {
    try {
      final text = (await File(path).readAsString()).trim();
      final numbers = RegExp(
        r'\d+',
      ).allMatches(text).map((m) => int.parse(m[0]!)).toList();
      if (numbers.isEmpty) return null;
      // kgsl's older `gpubusy` style: busy and total cycles.
      if (numbers.length == 2 && numbers[1] > 100) {
        return numbers[1] == 0 ? 0 : numbers[0] / numbers[1] * 100;
      }
      return numbers.first.toDouble();
    } on FileSystemException {
      return null;
    }
  }

  Future<int?> _readAvailable() async {
    try {
      final info = await File('/proc/meminfo').readAsString();
      final m = RegExp(r'MemAvailable:\s+(\d+) kB').firstMatch(info);
      return m == null ? null : int.parse(m[1]!) * 1024;
    } on FileSystemException {
      return null;
    }
  }

  /// The warmest CPU zone, where they can be read; any zone if none says
  /// it is the CPU's.
  Future<double?> _readTemp() async {
    try {
      _thermal ??= await _thermalZones();
      double? warmest;
      for (final zone in _thermal!) {
        try {
          final v = int.parse((await File('$zone/temp').readAsString()).trim());
          final c = v > 1000 ? v / 1000 : v.toDouble();
          if (c > 0 && c < 150) warmest = math.max(warmest ?? c, c);
        } on Object {
          continue;
        }
      }
      return warmest;
    } on FileSystemException {
      return null;
    }
  }

  static Future<List<String>> _thermalZones() async {
    final zones = <String>[];
    final cpu = <String>[];
    try {
      await for (final e in Directory('/sys/class/thermal').list()) {
        if (!e.path.contains('thermal_zone')) continue;
        zones.add(e.path);
        try {
          final type = (await File(
            '${e.path}/type',
          ).readAsString()).toLowerCase();
          if (type.contains('cpu') || type.contains('x86_pkg')) {
            cpu.add(e.path);
          }
        } on FileSystemException {
          continue;
        }
      }
    } on FileSystemException {
      return const [];
    }
    return cpu.isNotEmpty ? cpu : zones;
  }
}

class _Ticks {
  final int process, ui, raster, threads;

  const _Ticks({
    required this.process,
    required this.ui,
    required this.raster,
    required this.threads,
  });
}
