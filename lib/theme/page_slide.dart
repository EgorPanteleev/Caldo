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

  static final _in = Tween(begin: const Offset(1, 0), end: Offset.zero);
  static final _aside = Tween(begin: Offset.zero, end: const Offset(-0.25, 0));

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => SlideTransition(
    position: _in.animate(_eased(animation)),
    child: SlideTransition(
      position: _aside.animate(_eased(secondaryAnimation)),
      child: child,
    ),
  );

  /// Fast out and settling in, either way: going back plays the curve
  /// backwards, so it is flipped to settle at its end too.
  static Animation<double> _eased(Animation<double> parent) => CurvedAnimation(
    parent: parent,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeOutCubic.flipped,
  );

  /// For every platform.
  static final theme = PageTransitionsTheme(
    builders: {
      for (final platform in TargetPlatform.values) platform: PageSlide(),
    },
  );
}
