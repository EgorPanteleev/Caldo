import 'dart:math' as math;

import 'month_geometry.dart';

/// The phone grid and day panel divide the available height at each stage.
class CalendarHeights {
  final double available;
  final double handle;
  final int rows;

  CalendarHeights({
    required this.available,
    required this.handle,
    required this.rows,
  });

  late final double compact = (available * 0.52).clamp(240.0, 340.0);
  late final double week = compact / rows * MonthGeometry.weekScale;

  double get opened => available - handle;
  double get rangeUp => math.max(1.0, opened - compact);
  double get rangeDown => math.max(1.0, compact - week);
  double get _weekPanel => math.max(0.0, available - week - handle);
  double get _compactPanel => math.max(0.0, available - compact - handle);

  double gridAt(double value) =>
      value >= 0 ? compact + rangeUp * value : week + rangeDown * (1 + value);

  double panelVisibleAt(double value) =>
      (available - gridAt(value) - handle).clamp(0.0, available);

  // The day list keeps the week's layout height during the collapse.
  double panelLayoutAt(double value) =>
      value < 0 ? math.max(_compactPanel, _weekPanel) : _compactPanel;

  double panelHiddenAt(double value) =>
      value < 0 ? math.min(_weekPanel, gridAt(value) - week) : 0;
}

/// The wide layout keeps its day pane beside the grid in all three modes.
enum CalendarViewMode {
  week,
  compact,
  expanded;

  double height(double available, {required int rows}) {
    final compactHeight = math.min(available, rows * 56.0);
    return switch (this) {
      week => compactHeight / rows * MonthGeometry.weekScale,
      compact => compactHeight,
      expanded => available,
    };
  }
}

/// The phone's expansion scale goes from week (-1) through compact (0)
/// to expanded (1). A drag can reach one neighbouring mode.
abstract final class CalendarMotion {
  static const snap = Duration(milliseconds: 460);

  static bool atWeek(double value) => value <= -1 + 1e-6;

  static double clamp(double value) => value.clamp(-1.0, 1.0);

  static double drag({
    required double value,
    required double from,
    required double delta,
    required double rangeUp,
    required double rangeDown,
  }) {
    // At the compact month the direction decides which height to use.
    final range = value > 0 || (value == 0 && delta > 0) ? rangeUp : rangeDown;
    return clamp((value + delta / range).clamp(from - 1, from + 1));
  }

  static ({double target, double velocity}) release({
    required double value,
    required double from,
    required double pixelsPerSecond,
    required double rangeUp,
    required double rangeDown,
  }) {
    final velocity = pixelsPerSecond / (value >= 0 ? rangeUp : rangeDown);
    final moved = value - from;

    var target = value.roundToDouble();
    if (velocity > 0.7) {
      target = math.max(target, from + 1);
    } else if (velocity < -0.7) {
      target = math.min(target, from - 1);
    } else if (target == from && moved.abs() > 0.2) {
      target = from + (moved > 0 ? 1 : -1);
    }
    return (target: clamp(target), velocity: velocity);
  }

  static ({double target, int direction}) tap(double value, int direction) {
    final state = value.round();
    if (state >= 1) direction = -1;
    if (state <= -1) direction = 1;
    return (target: (state + direction).toDouble(), direction: direction);
  }
}

/// A cubic snap with a stop at the end. Keeping the starting speed between
/// one and three times the average avoids hesitation and overshoot.
class CalendarGlide {
  final double from;
  final double to;
  late final double seconds;
  late final double _slope;

  CalendarGlide({
    required this.from,
    required this.to,
    required double velocity,
  }) {
    final distance = (to - from).abs();
    final towards = velocity * (to - from).sign;
    seconds =
        CalendarMotion.snap.inMicroseconds /
        Duration.microsecondsPerSecond *
        (0.5 + 0.5 * math.min(1.0, distance));
    _slope = (towards * seconds / distance).clamp(1.0, 3.0);
  }

  double _progress(double time) => (time / seconds).clamp(0.0, 1.0);

  double positionAt(double time) {
    final s = _progress(time);
    final eased =
        _slope * (s * s * s - 2 * s * s + s) + (3 * s * s - 2 * s * s * s);
    return from + (to - from) * eased;
  }

  double velocityAt(double time) {
    final s = _progress(time);
    final slope = _slope * (3 * s * s - 4 * s + 1) + (6 * s - 6 * s * s);
    return (to - from) * slope / seconds;
  }
}
