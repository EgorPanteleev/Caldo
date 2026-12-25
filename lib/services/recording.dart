import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caldo_worker/models/task.dart';
import '../theme/effect_settings.dart';
import '../theme/look.dart';
import '../theme/tweaks.dart';
import '../utils/platform.dart';
import '../widgets/perf_hud.dart';
import '../widgets/keys_carry.dart';
import '../widgets/quick_add_bar.dart';
import 'attachments.dart';
import 'desktop.dart';

/// One capture in the Android cache. Keep this identity through the picker
/// even if another recording finishes while the user is choosing a chat.
class SavedRecording {
  final String video;
  final String? log;
  final DateTime modified;
  final int bytes;

  const SavedRecording._(this.video, this.log, this.modified, this.bytes);

  String get name => path.basenameWithoutExtension(video);
  List<String> get files => [video, ?log];

  Future<({List<Attachment> attached, List<String> tooBig})> attachments({
    required int limit,
  }) => Desktop.attach(files, into: Attachments.instance.dir, limit: limit);

  Future<bool> share() async {
    try {
      final available = <String>[
        for (final file in files)
          if (await File(file).exists()) file,
      ];
      if (!available.contains(video)) return false;
      return await Recording._channel.invokeMethod<bool>('share', {
            'files': available,
          }) ??
          false;
    } on PlatformException {
      return false;
    }
  }
}

/// Settings › Debug's recording: a video of Caldo and its keyboard alone —
/// the app copied out of Flutter's own surface, the keyboard's strip from
/// a capture of the screen Android lends (`ScreenRecord.kt`), so no other
/// app, the status bar or a notification is ever in it — and, beside it,
/// a log of what the app was doing meanwhile, the two to be sent on
/// together for a look at what went wrong. Android only; a desktop has
/// its own recorders.
///
/// The log is JSON, a line to an event, each with `t`, milliseconds from
/// the video's first frame, and `k`, what it is: `start` (the phone, the
/// build, the screen), `touch` (every pointer down, move and up, in
/// logical points), `frame` (each frame's build and raster times, at its
/// vsync), `render` (display, overlays and configured effects when they
/// change), `perf` (the HUD's numbers, once a second), `route`, `life`,
/// `insets` (the keyboard's height among them), `error`, `print`, `mark`
/// (the
/// badge's flag) and `stop`. Touches, the HUD's numbers and the time
/// shown in the badge are all in the video too, so the two can be lined
/// up by eye as well as by the clock. Frame times arrive in batches about
/// a second late, so lines are not quite in time order: sort by `t`
/// (`tool/recording.py` does).
class Recording {
  Recording._() {
    _channel.setMethodCallHandler(_heard);
  }

  static final instance = Recording._();

  static const _channel = MethodChannel('caldo/record');

  /// Writes pushed and popped routes to the log, sheets and dialogs
  /// among them; on the app's navigator.
  static final routes = _Routes();

  /// Whether a recording is going: the badge and the touches show while
  /// it is.
  final on = ValueNotifier<bool>(false);

  /// Whether Debug's "Button on every screen" is on: a red dot over the
  /// app that starts a recording. Kept on this device, like Debug mode.
  final button = ValueNotifier<bool>(false);

  /// Whether the dot is drawn: switched on, here, and Debug mode on.
  bool get buttonShown => available && button.value && Tweaks.instance.on;

  static const _buttonKey = 'record_button';

  /// Reads whether the button is on; from `main`, after `Tweaks`.
  Future<void> load() async {
    if (!available) return;
    final prefs = await SharedPreferences.getInstance();
    button.value = prefs.getBool(_buttonKey) ?? false;
  }

  Future<void> setButton(bool on) async {
    button.value = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_buttonKey, on);
  }

  /// Finished captures, newest first. Android may reclaim cache files.
  final kept = ValueNotifier<List<SavedRecording>>(const []);
  String? _writing;
  int _scan = 0;

  bool get available => !onDesktop;

  /// When the video began, on the monotonic clock, in microseconds.
  int _startUs = 0;
  int? _stopUs;

  /// The log, and its lines not yet written to it. Written once a second
  /// and whenever the app goes from view, so an app closed mid-recording
  /// — Back on the start screen ends the activity, and Dart with it —
  /// loses a second at most.
  RandomAccessFile? _file;
  final _pending = StringBuffer();
  StreamSubscription<Map<String, Object?>>? _readings;
  Future<void> _writes = Future.value();
  int _lastSignal = 0;
  AppLifecycleListener? _life;
  _Insets? _insets;
  FlutterExceptionHandler? _errorsBefore;
  DebugPrintCallback? _printBefore;
  ({Look look, double hz, bool monitor})? _renderSettings;

  /// How long the recording has been going.
  Duration get elapsed =>
      Duration(microseconds: on.value ? Timeline.now - _startUs : 0);

  Future<List<SavedRecording>> look() async {
    if (!available) return const [];
    final scan = ++_scan;
    final recordings = <SavedRecording>[];
    try {
      final files =
          await _channel.invokeListMethod<String>('files') ?? const [];
      for (final video in files) {
        if (video == _writing ||
            !video.endsWith('.mp4') ||
            !path.basename(video).startsWith('caldo-')) {
          continue;
        }
        final stat = await FileStat.stat(video);
        if (stat.type != FileSystemEntityType.file || stat.size == 0) continue;
        final log = path.setExtension(video, '.log.jsonl');
        final sidecar = await FileStat.stat(log);
        final hasLog = sidecar.type == FileSystemEntityType.file;
        recordings.add(
          SavedRecording._(
            video,
            hasLog ? log : null,
            stat.modified,
            stat.size + (hasLog ? sidecar.size : 0),
          ),
        );
      }
    } on MissingPluginException {
      return const [];
    }
    recordings.sort((a, b) => b.modified.compareTo(a.modified));
    if (scan == _scan) kept.value = recordings;
    return recordings;
  }

  /// Asks Android to lend the screen, for the keyboard, and starts once it
  /// does. Null when going or backed out of; otherwise why it could not.
  Future<String?> start() async {
    if (!available || on.value) return null;
    if (_writing != null) return 'Finishing the previous recording';
    try {
      final started = await _channel.invokeMapMethod<String, Object?>('start');
      if (started == null) return null;
      await _open(started);
      return null;
    } on PlatformException catch (e) {
      return e.message ?? e.code;
    } on MissingPluginException {
      return 'Not on this device';
    }
  }

  /// Ends it; the log is closed once Android says the video is.
  Future<void> stop() async {
    if (!on.value) return;
    await _channel.invokeMethod<void>('stop');
  }

  /// Notes a moment in the log, for "it went wrong here".
  void mark() => _write('mark');

  /// What follows a recording stopped from within the app: the app's
  /// choice of where to send it (`sendRecording`), set in `main`; the
  /// share sheet while unset.
  Future<void> Function(SavedRecording)? onKept;

  /// The words a recording goes to an agent with, for the user to say
  /// what went wrong after.
  static const sentWith =
      'A recording of Caldo from Settings › Debug: the video and its log '
      '(tool/recording.py reads them). ';

  Future<void> _heard(MethodCall call) async {
    if (call.method == 'stopped') await _close(call.arguments as String?);
  }

  Future<void> _open(Map<String, Object?> started) async {
    _lastSignal = 0;
    _startUs = (started['startedUs']! as num).toInt();
    _stopUs = null;
    final video = started['path']! as String;
    _pending.clear();
    _writing = video;
    try {
      _file = File(
        path.setExtension(video, '.log.jsonl'),
      ).openSync(mode: FileMode.write);
    } on FileSystemException {
      // The video can still be useful when the log cannot be opened.
    }
    Map<String, Object?> device = const {};
    try {
      device = await _channel.invokeMapMethod<String, Object?>('device') ?? {};
    } on PlatformException {
      // The log goes without it.
    }
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final view = dispatcher.implicitView ?? dispatcher.views.first;
    final dpr = view.devicePixelRatio;
    _write('start', {
      'wall': DateTime.now().toIso8601String(),
      'build': kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug',
      ...device,
      'video': {
        'w': started['width'],
        'h': started['height'],
        'fps': started['fps'],
      },
      'screen': {
        'w': _one(view.physicalSize.width / dpr),
        'h': _one(view.physicalSize.height / dpr),
        'dpr': dpr,
        'hz': view.display.refreshRate,
      },
      'locale': dispatcher.locale.toLanguageTag(),
      'brightness': dispatcher.platformBrightness.name,
    });
    _renderSettings = null;
    _writeRenderSettings();
    on.value = true;

    _tellOfFrames();
    SchedulerBinding.instance.addTimingsCallback(_frames);
    _readings = PerfReadings.log.listen((reading) {
      _writeRenderSettings();
      _write('perf', reading);
      _flush();
    });
    _life = AppLifecycleListener(
      onStateChange: (state) {
        _write('life', {'state': state.name});
        if (state != AppLifecycleState.resumed) _flush();
      },
    );
    _insets = _Insets(this)..attach();
    _errorsBefore = FlutterError.onError;
    FlutterError.onError = (details) {
      _write('error', {
        'what': details.exceptionAsString(),
        'stack': details.stack?.toString().split('\n').take(16).join('\n'),
      });
      (_errorsBefore ?? FlutterError.presentError)(details);
    };
    final printBefore = _printBefore = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      _write('print', {'text': message});
      printBefore(message, wrapWidth: wrapWidth);
    };
  }

  // Sample with the performance readings so tracking settings asks for no
  // extra frames and only serializes the effects when a setting changes.
  void _writeRenderSettings() {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final view = dispatcher.implicitView ?? dispatcher.views.firstOrNull;
    if (view == null) return;
    final current = (
      look: Look.current,
      hz: view.display.refreshRate,
      monitor: PerfHud.visible,
    );
    if (current == _renderSettings) return;
    _renderSettings = current;
    _write('render', {
      'hz': current.hz,
      // Keep both fields for readers of earlier recording logs.
      'numbers': current.monitor,
      'graphs': current.monitor,
      'effects': {
        for (final surface in Surface.values)
          if (current.look.effectsOf(surface) case final effects
              when effects.isNotEmpty)
            surface.name: [
              for (final effect in effects) effect.toJson()..remove('path'),
            ],
      },
    });
  }

  /// Android follows a signal for 80 ms. A short pulse during motion
  /// keeps capture active without crossing the channel at display Hz. A
  /// persistent callback asks for no frame of its own, but can't be taken
  /// off again, so there is one for the app's life.
  static bool _telling = false;

  static void _tellOfFrames() {
    if (_telling) return;
    _telling = true;
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      if (!instance.on.value) return;
      final now = Timeline.now;
      if (now - instance._lastSignal < 32000) return;
      instance._lastSignal = now;
      _channel.invokeMethod<void>('drew').catchError((_) {});
    });
  }

  Future<void> _close(String? video) async {
    if (!on.value) return;
    _stopUs = Timeline.now;
    _write('stop', {'video': video != null});
    on.value = false;
    _readings?.cancel();
    _life?.dispose();
    _insets?.detach();
    FlutterError.onError = _errorsBefore;
    if (_printBefore case final before?) debugPrint = before;
    // The last second's frame times are still to come.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    SchedulerBinding.instance.removeTimingsCallback(_frames);
    _flush();
    final file = _file;
    _file = null;
    await _writes;
    await file?.close();
    _writing = null;
    final recordings = await look();
    final saved = recordings.where((r) => r.video == video).firstOrNull;
    // Straight on to where it goes, unless the notification stopped it
    // from over another app.
    if (saved != null &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      if (onKept case final send?) {
        await send(saved);
      } else {
        await saved.share();
      }
    }
  }

  void _frames(List<FrameTiming> timings) {
    for (final t in timings) {
      final at = t.timestampInMicroseconds(FramePhase.vsyncStart);
      if (at < _startUs || (_stopUs != null && at > _stopUs!)) continue;
      _write('frame', {
        'n': t.frameNumber,
        'vsyncOverhead': _ms(t.vsyncOverhead),
        'build': _ms(t.buildDuration),
        'rasterWait': _ms(
          Duration(
            microseconds:
                t.timestampInMicroseconds(FramePhase.rasterStart) -
                t.timestampInMicroseconds(FramePhase.buildFinish),
          ),
        ),
        'raster': _ms(t.rasterDuration),
        'total': _ms(t.totalSpan),
      }, at);
    }
  }

  void _flush() {
    final file = _file;
    if (file == null || _pending.isEmpty) return;
    final batch = _pending.toString();
    _pending.clear();
    _writes = _writes.then((_) async {
      try {
        await file.writeString(batch);
      } on FileSystemException {
        // Out of room: the video goes on without the log.
      }
    });
  }

  /// One pointer event, from the overlay over the whole app.
  void pointer(PointerEvent e) {
    if (_file == null) return;
    final kind = switch (e) {
      PointerDownEvent() => 'down',
      PointerMoveEvent() => 'move',
      PointerUpEvent() => 'up',
      PointerCancelEvent() => 'cancel',
      _ => null,
    };
    if (kind == null) return;
    _write('touch', {
      'e': kind,
      'id': e.pointer,
      'x': _one(e.position.dx),
      'y': _one(e.position.dy),
    }, e.timeStamp.inMicroseconds);
  }

  void _write(String kind, [Map<String, Object?> data = const {}, int? atUs]) {
    if (_file == null) return;
    final now = Timeline.now;
    var at = atUs ?? now;
    // Pointer events and frame timings read the same monotonic clock as
    // the video's start on Android; one that is plainly not is not
    // believed, and the line goes at the time it was written.
    if ((at - now).abs() > 10 * Duration.microsecondsPerSecond) at = now;
    _pending.writeln(
      jsonEncode({'t': _one((at - _startUs) / 1000), 'k': kind, ...data}),
    );
  }

  static double _one(double v) => (v * 10).round() / 10;

  static double _ms(Duration d) => _one(d.inMicroseconds / 1000);
}

/// The view's insets, written down as they change: the keyboard's above
/// all, which is half of what has ever gone wrong here.
class _Insets with WidgetsBindingObserver {
  final Recording _to;

  _Insets(this._to);

  void attach() {
    WidgetsBinding.instance.addObserver(this);
    KeyboardGap.instance.covered.addListener(_reach);
    KeyboardGap.instance.carried.addListener(_carried);
    KeyboardGap.instance.raising.addListener(_raising);
    KeysCarry.took.addListener(_armed);
    didChangeMetrics();
  }

  void detach() {
    WidgetsBinding.instance.removeObserver(this);
    KeyboardGap.instance.covered.removeListener(_reach);
    KeyboardGap.instance.carried.removeListener(_carried);
    KeyboardGap.instance.raising.removeListener(_raising);
    KeysCarry.took.removeListener(_armed);
  }

  /// Android carrying the field on the keys, or handing it back.
  void _carried() =>
      _to._write('carry', {'on': KeyboardGap.instance.carried.value});

  /// The field drawn open with the keys asked for, until they come.
  void _raising() =>
      _to._write('raising', {'on': KeyboardGap.instance.raising.value});

  /// A picture of the field handed to Android, and what it took.
  void _armed() =>
      _to._write('arm', {'ms': Recording._one(KeysCarry.took.value)});

  /// What Android said of the keys, which the field rides: `viewInsets`
  /// alone leaves out what it was lifted by.
  void _reach() => _to._write('reach', {
    'keys': Recording._one(KeyboardGap.instance.covered.value),
    'sliding': KeyboardGap.instance.sliding,
    'how': KeyboardGap.instance.how,
  });

  @override
  void didChangeMetrics() {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final view = dispatcher.implicitView ?? dispatcher.views.first;
    final dpr = view.devicePixelRatio;
    double pt(double v) => Recording._one(v / dpr);
    _to._write('insets', {
      'keys': pt(view.viewInsets.bottom),
      'top': pt(view.padding.top),
      'bottom': pt(view.padding.bottom),
      'w': pt(view.physicalSize.width),
      'h': pt(view.physicalSize.height),
    });
  }
}

class _Routes extends NavigatorObserver {
  static String _name(Route<dynamic>? route) =>
      route == null ? '-' : route.settings.name ?? route.runtimeType.toString();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => Recording
      .instance
      ._write('route', {'push': _name(route), 'over': _name(previousRoute)});

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => Recording
      .instance
      ._write('route', {'pop': _name(route), 'back': _name(previousRoute)});

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      Recording.instance._write('route', {
        'replace': _name(oldRoute),
        'with': _name(newRoute),
      });
}
