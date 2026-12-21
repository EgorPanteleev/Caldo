import 'dart:math' as math;

import 'package:flutter/gestures.dart' show Drag;
import 'package:flutter/widgets.dart';

import 'gallery_sheet_motion.dart';

const galleryTopSlop = 8.0;

typedef _FinishGalleryDrag = bool Function(double velocity, {bool cancelled});

class GalleryScrollController extends ScrollController {
  final VoidCallback beginPull;
  final VoidCallback stopHeight;
  final void Function(double, {required bool dismissible}) pullDown;
  final double Function(double) scrollUp;
  final double Function() openingTravel;
  final bool Function(double, {bool cancelled, bool dismissible}) endPull;
  final double Function() beginReturn;
  final ValueChanged<double> setReturnHeight;
  final bool Function() reduceMotion;

  GalleryScrollController({
    required this.beginPull,
    required this.stopHeight,
    required this.pullDown,
    required this.scrollUp,
    required this.openingTravel,
    required this.endPull,
    required this.beginReturn,
    required this.setReturnHeight,
    required this.reduceMotion,
  });

  Drag? dragHandle(DragStartDetails details, VoidCallback didCancel) =>
      hasClients ? position.drag(details, didCancel) : null;

  void returnToCompact() {
    if (hasClients) (position as _GalleryScrollPosition).returnToCompact();
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _GalleryScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    controller: this,
  );
}

class _GalleryScrollPosition extends ScrollPositionWithSingleContext {
  final GalleryScrollController controller;
  bool _startedAtTop = false;
  bool _returnOnRelease = false;
  double? _returnHeight;
  double? _openingSample;

  _GalleryScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required this.controller,
  });

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    controller.stopHeight();
    return super.hold(holdCancelCallback);
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    _startedAtTop = pixels - minScrollExtent <= galleryTopSlop;
    _returnOnRelease = false;
    controller.beginPull();
    return _GalleryDrag(super.drag(details, dragCancelCallback), (
      velocity, {
      cancelled = false,
    }) {
      final consumed = controller.endPull(
        velocity,
        cancelled: cancelled,
        dismissible: _startedAtTop,
      );
      _returnOnRelease =
          !consumed && !cancelled && !_startedAtTop && velocity <= 0;
      return consumed;
    });
  }

  void returnToCompact() {
    final top = minScrollExtent;
    final height = controller.beginReturn();
    if (pixels - top > viewportDimension * 2 && !controller.reduceMotion()) {
      jumpTo(top + viewportDimension);
    }
    _glideToCompact(height);
  }

  void _glideToCompact(double height, {double velocity = 0}) {
    final top = minScrollExtent;
    final distance = pixels - top + height;
    if (controller.reduceMotion() || distance <= 0.5) {
      jumpTo(top);
      controller.setReturnHeight(0);
      return;
    }
    final (duration: duration, :initialSlope) = GallerySheetMotion.returnTiming(
      distance,
      velocity,
    );
    final curve = initialSlope == null
        ? Curves.easeOutCubic
        : _GalleryFlingCurve(initialSlope);
    beginActivity(
      DrivenScrollActivity(
        this,
        from: pixels,
        to: top - height,
        duration: duration,
        curve: curve,
        vsync: context.vsync,
      ),
    );
    _returnHeight = height;
  }

  @override
  void beginActivity(ScrollActivity? newActivity) {
    _returnHeight = null;
    _openingSample = null;
    super.beginActivity(newActivity);
  }

  bool _flingOpen(double velocity) {
    final travel = controller.openingTravel();
    if (travel <= 0) return false;
    if (controller.reduceMotion()) {
      super.goBallistic(0);
      return true;
    }

    // The available scroll includes room to expand even when the gallery
    // has too few photos to scroll on their own.
    final metrics = copyWith(
      maxScrollExtent: math.max(maxScrollExtent, pixels + travel),
    );
    final simulation = physics.createBallisticSimulation(metrics, velocity);
    if (simulation == null) return false;
    // Keep the release trajectory through the change in viewport height.
    beginActivity(
      DrivenScrollActivity.simulation(this, simulation, vsync: context.vsync),
    );
    _openingSample = pixels;
    return true;
  }

  @override
  void goBallistic(double velocity) {
    if (_returnHeight != null || _openingSample != null) {
      goIdle();
      return;
    }
    if (!_returnOnRelease) {
      if (velocity > 0 &&
          activity is DragScrollActivity &&
          _flingOpen(velocity)) {
        return;
      }
      super.goBallistic(velocity);
      return;
    }
    _returnOnRelease = false;

    final top = minScrollExtent;
    final natural = physics.createBallisticSimulation(this, velocity);
    final destination = natural?.x(10) ?? pixels;
    if (pixels > top && destination > top) {
      super.goBallistic(velocity);
      return;
    }

    final height = controller.beginReturn();
    if (controller.reduceMotion() || velocity >= 0) {
      _glideToCompact(height);
      return;
    }
    if (height == 0) {
      super.goBallistic(velocity);
      return;
    }

    _glideToCompact(height, velocity: velocity);
  }

  @override
  double setPixels(double newPixels) {
    final opening = _openingSample;
    if (opening != null) {
      _openingSample = newPixels;
      final delta = opening - newPixels;
      final remainder = delta < 0 ? controller.scrollUp(delta) : delta;
      return remainder == 0 ? 0 : super.setPixels(pixels - remainder);
    }
    final height = _returnHeight;
    if (height == null) return super.setPixels(newPixels);
    final top = minScrollExtent;
    if (newPixels >= top) return super.setPixels(newPixels);
    // The part of the scroll past the first row moves the sheet itself.
    // The grid's real offset stays at its bound, without overscroll.
    final overscroll = super.setPixels(top);
    final remaining = height + newPixels - top;
    controller.setReturnHeight(math.max(0, remaining));
    return overscroll + math.min(0, remaining);
  }

  @override
  void applyUserOffset(double delta) {
    if (delta < 0) {
      final remainder = controller.scrollUp(delta);
      if (remainder < 0) super.applyUserOffset(remainder);
      return;
    }

    final toTop = math.max(0.0, pixels - minScrollExtent);
    if (toTop > 0) super.applyUserOffset(math.min(toTop, delta));
    // A return through the photos can fold the sheet down to compact.
    // Only a gesture that began at the top can pull below that height.
    if (delta > toTop) {
      controller.pullDown(delta - toTop, dismissible: _startedAtTop);
    }
  }
}

class _GalleryFlingCurve extends Curve {
  final double initialSlope;

  const _GalleryFlingCurve(this.initialSlope);

  @override
  double transformInternal(double t) =>
      GallerySheetMotion.flingProgress(t, initialSlope);
}

class _GalleryDrag extends Drag {
  final Drag scroll;
  final _FinishGalleryDrag finish;

  _GalleryDrag(this.scroll, this.finish);

  @override
  void update(DragUpdateDetails details) => scroll.update(details);

  @override
  void end(DragEndDetails details) {
    if (finish(-details.primaryVelocity!)) {
      scroll.cancel();
    } else {
      scroll.end(details);
    }
  }

  @override
  void cancel() {
    finish(0, cancelled: true);
    scroll.cancel();
  }
}

/// Defer new thumbnails during fast flings on high-DPI phones. The grid
/// warms nearby rows below this speed, with visible tiles read first.
class GalleryScrollPhysics extends AlwaysScrollableScrollPhysics {
  const GalleryScrollPhysics({super.parent});

  @override
  GalleryScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      GalleryScrollPhysics(parent: buildParent(ancestor));

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) => velocity.abs() > 900;
}
