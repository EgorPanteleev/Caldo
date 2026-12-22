import 'package:flutter/material.dart';

/// Short motion for a change inside a screen.
Duration controlMotionOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 180);

/// Opens and closes a section in place. The closing controls stop taking
/// input immediately and are unmounted once their last frame has gone.
class ControlReveal extends StatelessWidget {
  final bool open;
  final bool enter;
  final Widget child;

  const ControlReveal({
    super.key,
    required this.open,
    this.enter = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final duration = controlMotionOf(context);
    final target = open ? 1.0 : 0.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(
        begin: enter && duration != Duration.zero ? 0 : target,
        end: target,
      ),
      duration: duration,
      curve: Curves.easeOutCubic,
      child: IgnorePointer(
        ignoring: !open,
        child: ExcludeSemantics(
          excluding: !open,
          child: ExcludeFocus(excluding: !open, child: child),
        ),
      ),
      builder: (context, amount, child) {
        if (amount == 0 && !open) return const SizedBox.shrink();
        return ClipRect(
          clipBehavior: amount == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: amount,
            child: child,
          ),
        );
      },
    );
  }
}

/// Moves the current pane into place when its selection changes, without
/// keeping a copy of the previous pane for the transition.
class ControlSlide extends StatefulWidget {
  final int selection;
  final Widget child;

  const ControlSlide({super.key, required this.selection, required this.child});

  @override
  State<ControlSlide> createState() => _ControlSlideState();
}

class _ControlSlideState extends State<ControlSlide>
    with SingleTickerProviderStateMixin {
  late final _slide = AnimationController(vsync: this, value: 1);
  double _from = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slide.duration = controlMotionOf(context);
    if (_slide.duration == Duration.zero) {
      _slide.value = 1;
    }
  }

  @override
  void didUpdateWidget(ControlSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection == oldWidget.selection ||
        _slide.duration == Duration.zero) {
      return;
    }
    _from = widget.selection > oldWidget.selection ? 16 : -16;
    _slide.forward(from: 0);
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _slide,
    child: widget.child,
    builder: (context, child) {
      return ClipRect(
        clipBehavior: _slide.isCompleted ? Clip.none : Clip.hardEdge,
        child: Transform.translate(
          offset: Offset(
            _from * (1 - Curves.easeOutCubic.transform(_slide.value)),
            0,
          ),
          child: child,
        ),
      );
    },
  );
}
