import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'control_motion.dart';

Future<void> showPhotoRoute(
  BuildContext context, {
  required WidgetBuilder builder,
  bool rootNavigator = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: rootNavigator);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final duration = controlMotionOf(context);
  return navigator.push(
    PageRouteBuilder<void>(
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (context, _, _) => themes.wrap(builder(context)),
      transitionsBuilder: (_, animation, _, child) {
        return SlideTransition(
          position: animation.drive(
            Tween(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          ),
          child: child,
        );
      },
    ),
  );
}

/// One full-screen photo in the task photo pager.
class PhotoViewport extends StatefulWidget {
  final FutureOr<ImageProvider> Function() image;
  final ImageProvider? preview;
  final double? previewSide;
  final Widget? Function()? loading;
  final String name;
  final VoidCallback? onTap;

  const PhotoViewport({
    super.key,
    required this.image,
    this.preview,
    this.previewSide,
    this.loading,
    required this.name,
    this.onTap,
  });

  @override
  State<PhotoViewport> createState() => _PhotoViewportState();
}

class _PhotoViewportState extends State<PhotoViewport>
    with SingleTickerProviderStateMixin {
  late final _original = _resolve();
  final _transform = TransformationController();
  late final AnimationController _pull;
  int _pointers = 0;
  bool _multiTouch = false;
  Offset _contact = Offset.zero;
  Offset? _pullStart;
  bool _zoomed = false;
  bool _detail = false;
  bool _hasFrame = false;

  FutureOr<ImageProvider> _resolve() {
    try {
      return widget.image();
    } catch (error, stack) {
      return Future<ImageProvider>.error(error, stack);
    }
  }

  @override
  void initState() {
    super.initState();
    _pull = AnimationController.unbounded(vsync: this);
    _transform.addListener(_zoomChanged);
  }

  void _zoomChanged() {
    final scale = _transform.value.getMaxScaleOnAxis();
    final zoomed = scale > 1.001;
    final detail = _detail || scale >= 1.5;
    if (_zoomed == zoomed && _detail == detail) return;
    setState(() {
      _zoomed = zoomed;
      _detail = detail;
    });
  }

  void _returnToCenter() {
    _pullStart = null;
    if (_pull.value == 0) return;
    final duration = controlMotionOf(context);
    if (duration == Duration.zero) {
      _pull.value = 0;
    } else {
      _pull.animateTo(0, duration: duration, curve: Curves.easeOutCubic);
    }
  }

  void _start(ScaleStartDetails details) {
    if (!_zoomed &&
        !_multiTouch &&
        _pointers == 1 &&
        details.pointerCount == 1) {
      _pull.stop();
      _pullStart = _contact - Offset(0, _pull.value);
    }
  }

  void _update(ScaleUpdateDetails details) {
    final start = _pullStart;
    if (start == null) return;
    if (_zoomed || details.pointerCount != 1) {
      _returnToCenter();
      return;
    }
    final drag = details.focalPoint - start;
    if (_pull.value == 0 && (drag.dy < 0 || drag.dx.abs() > drag.dy)) {
      _pullStart = null;
      return;
    }
    final slop = MediaQuery.gestureSettingsOf(context).touchSlop ?? kTouchSlop;
    _pull.value = (drag.dy - slop).clamp(0, double.infinity);
  }

  void _end(ScaleEndDetails details) {
    final distance = _pull.value;
    final velocity = details.velocity.pixelsPerSecond;
    if (_pullStart != null &&
        (distance >= 100 ||
            (distance >= 24 &&
                velocity.dy >= 700 &&
                velocity.dy > velocity.dx.abs())) &&
        ModalRoute.of(context)?.isCurrent == true) {
      _pullStart = null;
      Navigator.of(context).pop();
      return;
    }
    _returnToCenter();
  }

  @override
  void dispose() {
    _transform.dispose();
    _pull.dispose();
    super.dispose();
  }

  Widget _placeholder({required bool failed}) {
    final preview = widget.preview;
    final side = widget.previewSide;
    return Stack(
      alignment: Alignment.center,
      children: [
        if (preview != null)
          Image(
            image: preview,
            width: side ?? double.infinity,
            height: side ?? double.infinity,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        if ((failed ? null : widget.loading?.call()) case final Widget overlay)
          Positioned.fill(child: overlay)
        else
          DecoratedBox(
            decoration: const BoxDecoration(
              color: Color(0xD929292B),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: failed
                  ? Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white70,
                      size: 22,
                      semanticLabel: S.of(context).attachmentReadFailed,
                    )
                  : const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(
                        color: Colors.white70,
                        strokeWidth: 2,
                      ),
                    ),
            ),
          ),
      ],
    );
  }

  Widget _picture(BoxConstraints bounds, double dpr) {
    final original = _original;
    return FutureBuilder<ImageProvider>(
      future: original is Future<ImageProvider> ? original : null,
      initialData: original is ImageProvider ? original : null,
      builder: (context, snapshot) {
        final source = snapshot.data;
        if (source == null) return _placeholder(failed: snapshot.hasError);
        // A camera's original often has many more pixels than the screen.
        // Keep the first frame while a real zoom asks for the original.
        final image = !_detail && (source is FileImage || source is MemoryImage)
            ? ResizeImage(
                source,
                width: (bounds.maxWidth * dpr).ceil().clamp(1, 8192),
                height: (bounds.maxHeight * dpr).ceil().clamp(1, 8192),
                policy: ResizeImagePolicy.fit,
              )
            : source;
        return Image(
          image: image,
          semanticLabel: widget.name,
          fit: BoxFit.contain,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, synchronous) {
            if (frame != null || synchronous) _hasFrame = true;
            return _hasFrame ? child : _placeholder(failed: false);
          },
          errorBuilder: (_, _, _) => _placeholder(failed: true),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Listener(
      onPointerDown: (event) {
        // A scale gesture can restart with one finger as the pinch ends.
        _multiTouch = _pointers++ > 0;
        if (_multiTouch) {
          _returnToCenter();
        } else {
          _contact = event.position;
        }
      },
      onPointerUp: (_) => _pointers--,
      onPointerCancel: (_) {
        _pointers--;
        _returnToCenter();
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: InteractiveViewer(
          transformationController: _transform,
          maxScale: 5,
          panEnabled: _zoomed,
          onInteractionStart: _start,
          onInteractionUpdate: _update,
          onInteractionEnd: _end,
          child: AnimatedBuilder(
            animation: _pull,
            child: RepaintBoundary(
              child: LayoutBuilder(
                builder: (context, bounds) =>
                    Center(child: _picture(bounds, dpr)),
              ),
            ),
            builder: (_, child) => Transform.translate(
              offset: Offset(0, reduceMotion ? 0 : _pull.value),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
