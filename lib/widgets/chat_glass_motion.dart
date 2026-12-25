import 'dart:async';

import 'package:flutter/widgets.dart';

import '../theme/effects.dart';
import '../theme/look.dart';

/// During phone chat motion draw floating controls in their colour over
/// Screens. Only their backgrounds change, so the list, composer and live
/// messages keep painting in place without backdrop copies.
class ChatGlassMotion extends StatefulWidget {
  final bool enabled;
  final Widget child;

  static const surfaces = {
    Surface.head,
    Surface.bar,
    Surface.islands,
    Surface.chatIslands,
    Surface.messageBar,
  };

  ChatGlassMotion({super.key, required bool enabled, required this.child})
    : enabled = enabled && surfaces.any(Look.current.glassOf);

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Moving>()?.value ?? false;

  @override
  State<ChatGlassMotion> createState() => _ChatGlassMotionState();
}

class _ChatGlassMotionState extends State<ChatGlassMotion> {
  Animation<double>? _transition;
  bool _scrolling = false;
  Timer? _settle;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation == _transition) return;
    _transition?.removeStatusListener(_changed);
    _transition = animation?..addStatusListener(_changed);
  }

  void _changed(AnimationStatus status) {
    if (widget.enabled) setState(() {});
  }

  @override
  void didUpdateWidget(ChatGlassMotion old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) {
      _settle?.cancel();
      _scrolling = false;
    }
  }

  bool _scroll(ScrollNotification n) {
    if (!widget.enabled || n.depth != 0 || n.metrics.axis != Axis.vertical) {
      return false;
    }
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _settle?.cancel();
      if (!_scrolling) setState(() => _scrolling = true);
    } else if (n is ScrollEndNotification && _scrolling) {
      // A fling can stop under the next finger just before a new drag.
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 150), () {
        setState(() => _scrolling = false);
      });
    }
    return false;
  }

  @override
  void dispose() {
    _settle?.cancel();
    _transition?.removeStatusListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    return _Moving(
      value:
          widget.enabled &&
          (_scrolling ||
              route?.isCurrent == false ||
              route?.offstage == true ||
              _transition?.isAnimating == true),
      child: NotificationListener<ScrollNotification>(
        onNotification: _scroll,
        child: widget.child,
      ),
    );
  }
}

class _Moving extends InheritedWidget {
  final bool value;
  const _Moving({required this.value, required super.child});

  @override
  bool updateShouldNotify(_Moving old) => value != old.value;
}
