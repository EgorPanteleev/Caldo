import 'dart:math' as math;

/// Inset-aware geometry for carrying the first row with the sheet.
class GallerySheetMotion {
  const GallerySheetMotion({required this.maximum, required this.safeTop});

  final double maximum;
  final double safeTop;

  double topInset(double extent) {
    final expanded = maximum > 0 ? (extent / maximum).clamp(0, 1) : 0.0;
    return math.max(safeTop - (maximum - extent), safeTop * expanded);
  }

  double _contentRise(double extent) => extent - topInset(extent);

  double openingTravel(double extent) =>
      _contentRise(maximum) - _contentRise(extent);

  /// Returns the new sheet extent and the drag left for the grid at full height.
  ({double extent, double remainder}) rise(double extent, double delta) {
    if (extent >= maximum) return (extent: extent, remainder: delta);
    final rise = _contentRise(extent) - delta;
    final fullRise = maximum - safeTop;
    final next = rise >= fullRise
        ? maximum
        : rise <= 0
        ? rise
        : rise * maximum / fullRise;
    return (extent: next, remainder: next == maximum ? fullRise - rise : 0);
  }

  static Duration settleDuration(double distance) =>
      Duration(milliseconds: (220 + distance * 0.45).round().clamp(220, 320));

  static const _returnLimit = Duration(milliseconds: 520);

  static ({Duration duration, double? initialSlope}) returnTiming(
    double distance,
    double velocity,
  ) {
    if (velocity >= 0) {
      return (
        duration: Duration(
          milliseconds: math.min(
            _returnLimit.inMilliseconds,
            (220 + distance * 0.4).round(),
          ),
        ),
        initialSlope: null,
      );
    }
    // Match release speed and reach compact at rest. Shorten faster returns
    // so the cubic does not overshoot and cap slow flings too.
    final speed = -velocity;
    final duration = Duration(
      microseconds: math.min(
        _returnLimit.inMicroseconds,
        (3 * distance / speed * Duration.microsecondsPerSecond).floor(),
      ),
    );
    final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
    return (duration: duration, initialSlope: speed * seconds / distance);
  }

  static double flingProgress(double t, double initialSlope) {
    final rest = 1 - t;
    return t * t * (3 - 2 * t) + initialSlope * t * rest * rest;
  }
}

/// Tracks the portion of a drag that pulled the sheet down.
class GallerySheetPull {
  double _peak = 0;
  double _lowest = 0;
  bool _pulled = false;

  void begin() => _pulled = false;

  double lower(double extent, double delta, {required double floor}) {
    if (!_pulled) {
      _peak = _lowest = extent;
      _pulled = true;
    }
    final next = math.max(floor, extent - delta);
    _lowest = math.min(_lowest, next);
    return next;
  }

  void rose(double extent) {
    if (extent >= _peak) _pulled = false;
  }

  ({bool dismiss, double? restore}) release(
    double extent,
    double velocity, {
    required double minimum,
    required double maximum,
    required bool cancelled,
    required bool dismissible,
    required bool busy,
  }) {
    if (!_pulled) return (dismiss: false, restore: null);
    _pulled = false;
    final pull = _peak - extent;
    final turnedUp = velocity > 0 || (velocity >= 0 && extent - _lowest >= 12);
    if (!cancelled && !turnedUp && !busy) {
      if (!dismissible) return (dismiss: false, restore: null);
      if (pull >= 64 || (pull >= 24 && velocity < -650)) {
        return (dismiss: true, restore: null);
      }
    }
    return (dismiss: false, restore: _peak.clamp(minimum, maximum));
  }
}
