import 'package:flutter/material.dart';

/// How every page comes in: slid over from the right in a fifth of a
/// second, the page under it drawn a quarter of the way aside, and back the
/// same way. Only moved, never faded: Android's own fade-forwards, nearly
/// half a second long, faded both pages whole — each a layer drawn aside
/// and laid back on every frame — and was the slow popup it was asked off
/// for being.
class PageSlide extends PageTransitionsBuilder {
  const PageSlide();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 180);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final dragging = route.navigator != null && route.popGestureInProgress;
    return _Slide(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      linear: dragging,
      child: IgnorePointer(ignoring: dragging, child: child),
    );
  }

  /// For every platform.
  static final theme = PageTransitionsTheme(
    builders: {
      for (final platform in TargetPlatform.values) platform: const PageSlide(),
    },
  );
}

/// The slide itself. Stateful for its eased animations: each listens to
/// the route's, and made afresh at every build of the route — the home
/// page's is built again and again — they were never let go of.
class _Slide extends StatefulWidget {
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final bool linear;
  final Widget child;

  const _Slide({
    required this.animation,
    required this.secondaryAnimation,
    required this.linear,
    required this.child,
  });

  @override
  State<_Slide> createState() => _SlideState();
}

class _SlideState extends State<_Slide> {
  static final _in = Tween(begin: const Offset(1, 0), end: Offset.zero);
  static final _aside = Tween(begin: Offset.zero, end: const Offset(-0.25, 0));

  late CurvedAnimation _coming;
  late CurvedAnimation _covered;

  /// Fast out and settling in, either way: going back plays the curve
  /// backwards, so it is flipped to settle at its end too.
  static CurvedAnimation _eased(Animation<double> parent) => CurvedAnimation(
    parent: parent,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeOutCubic.flipped,
  );

  @override
  void initState() {
    super.initState();
    _coming = _eased(widget.animation);
    _covered = _eased(widget.secondaryAnimation);
  }

  @override
  void didUpdateWidget(_Slide old) {
    super.didUpdateWidget(old);
    if (widget.animation != old.animation) {
      _coming.dispose();
      _coming = _eased(widget.animation);
    }
    if (widget.secondaryAnimation != old.secondaryAnimation) {
      _covered.dispose();
      _covered = _eased(widget.secondaryAnimation);
    }
  }

  @override
  void dispose() {
    _coming.dispose();
    _covered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SlideTransition(
    position: _in.animate(widget.linear ? widget.animation : _coming),
    child: SlideTransition(
      position: _aside.animate(
        widget.linear ? widget.secondaryAnimation : _covered,
      ),
      child: widget.child,
    ),
  );
}
