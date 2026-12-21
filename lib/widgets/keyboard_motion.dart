import 'dart:math' as math;

/// Samples the motion of the platform keyboard on the same vsync clock it uses.
class KeyboardMotion {
  _Keys? _keys;
  ({int at, double reach})? _last;
  final _curves = <int, List<double>>{};

  /// Starts or updates a slide and reports which timing data was available.
  String follow(
    Map<dynamic, dynamic> report, {
    required int at,
    required double reach,
  }) {
    final period = (report['period'] as num?)?.toDouble() ?? 16667;
    final sample = (at: at, reach: reach);
    final slide = _Slide.read(report, _curves, period);
    _keys = slide ?? _Trail(_last, sample, period);
    _last = sample;
    return slide != null ? 'clock' : 'carried';
  }

  /// A report can arrive after Flutter began the frame for that vsync.
  /// Use the current system timestamp, adjusted to match Android's frame.
  (double, bool)? at(
    int vsync, {
    required double leadOpen,
    required double leadClose,
  }) {
    final keys = _keys;
    if (keys == null) return null;
    final lead = keys.opening ? leadOpen : leadClose;
    return keys.at(vsync - keys.period.round() + (lead * 1000).round());
  }

  void rest({bool forgetCurves = false}) {
    _keys = null;
    _last = null;
    if (forgetCurves) _curves.clear();
  }

  /// During a slide Flutter's inset can describe the previous frame.
  static double covered({
    required double inset,
    required double reported,
    required bool sliding,
  }) => sliding ? reported : math.max(inset, reported);

  static double lift(double covered, double reserved) =>
      math.max(0.0, covered - reserved);
}

/// One slide of the keyboard as Android described it in a report: where it
/// was at which vsync, how long it runs and its curve (`MainActivity
/// .clockOf`). Read at the vsync of each frame Flutter draws, it says where
/// the keys are in the frame of Android's that reaches the screen with it.
///
/// The report itself is no good for that: made in Android's frame, it lands
/// after Flutter has begun its own for the same vsync, and a field drawn to
/// it is a frame behind the keys — the whole of what 2.11.28 showed — or,
/// read ahead by a fixed time (2.11.23–2.11.27), off by however late each
/// message happened to land.
abstract class _Keys {
  /// How long a frame of the display lasts, in microseconds.
  double get period;

  /// Whether the keys are coming up, for which lead to read them with.
  bool get opening;

  /// How far the keys reach into the window at [micros], and whether
  /// nothing more will change without another report.
  (double, bool) at(int micros);
}

class _Slide implements _Keys {
  final int id;

  @override
  final double period;

  /// The vsync the report was made at, in microseconds of the monotonic
  /// clock both sides keep.
  final int stamp;

  /// How far through the slide that was, in time.
  final double fraction;

  /// How long the whole slide runs, in microseconds.
  final double length;

  /// The IME inset it runs from and to, and how much of that is below the
  /// window, in logical pixels.
  final double from, to, below;
  final List<double> curve;

  _Slide._(
    this.id,
    this.period,
    this.stamp,
    this.fraction,
    this.length,
    this.from,
    this.to,
    this.below,
    this.curve,
  );

  @override
  bool get opening => to > from;

  /// The slide [report] describes, or null if it describes none.
  static _Slide? read(
    Map<dynamic, dynamic> report,
    Map<int, List<double>> curves,
    double period,
  ) {
    final id = report['slide'];
    if (id is! int) return null;
    final sent = report['curve'];
    if (sent is List) {
      curves[id] = [for (final y in sent) (y as num).toDouble()];
      // A few kept, for a report that lands after the next slide's first.
      curves.removeWhere((k, _) => k < id - 4);
    }
    final curve = curves[id];
    if (curve == null || curve.length < 2) return null;
    return _Slide._(
      id,
      period,
      (report['at'] as num).toInt(),
      (report['fraction'] as num).toDouble(),
      (report['length'] as num).toDouble() * 1000,
      (report['from'] as num).toDouble(),
      (report['to'] as num).toDouble(),
      (report['below'] as num).toDouble(),
      curve,
    );
  }

  @override
  (double, bool) at(int micros) {
    // Android reports a slide at no distance a frame before its animator
    // starts it: taken as its start, the 2.11.29 recording had the field
    // 57pt up while the keys were not yet 20, and held there until it
    // moved (2.11.30) the field was 15-20pt under them for a frame. Both
    // recordings fit a start one frame after that report.
    final f = fraction <= 0
        ? ((micros - stamp - period) / length).clamp(0.0, 1.0)
        : (fraction + (micros - stamp) / length).clamp(0.0, 1.0);
    final x = f * (curve.length - 1);
    final i = math.min(x.floor(), curve.length - 2);
    final y = curve[i] + (curve[i + 1] - curve[i]) * (x - i);
    final ime = from + (to - from) * y;
    return (math.max(0.0, ime - below), f >= 1);
  }
}

/// The keys in a slide that has no clock — Android 16's swipe back, driven
/// by a finger — carried on from its last two reports at the speed between
/// them. Followed as reported, the field was a frame behind the keys there
/// (2.11.28, 2.11.29), for the same reason as anywhere: a report lands after
/// Flutter's frame for its vsync has begun. Carried no further than a frame
/// and a half, so a finger that stops costs at most that.
class _Trail implements _Keys {
  final ({int at, double reach})? before;
  final ({int at, double reach}) last;

  @override
  final double period;

  _Trail(this.before, this.last, this.period);

  double get _speed {
    final b = before;
    if (b == null || last.at <= b.at) return 0;
    return (last.reach - b.reach) / (last.at - b.at);
  }

  @override
  bool get opening => _speed > 0;

  @override
  (double, bool) at(int micros) {
    final ahead = (micros - last.at).clamp(0, 1.5 * period);
    return (
      math.max(0.0, last.reach + _speed * ahead),
      micros - last.at > 3 * period,
    );
  }
}
