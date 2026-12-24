import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'surface_box.dart';
import 'task_card.dart' show CheckMark;

/// One countdown and gesture for task offers and messenger notices.
/// The slot underneath a task offer follows the drag through [away].
class NoticeBar extends StatefulWidget {
  static const height = 52.0;
  static const radius = BorderRadius.all(Radius.circular(height / 2));

  final Widget content;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onUndo;
  final VoidCallback? onTap;
  final ValueChanged<SnackBarClosedReason> onGone;
  final ValueNotifier<double>? away;
  final Duration? duration;

  const NoticeBar({
    super.key,
    required this.content,
    required this.onGone,
    this.icon,
    this.trailing,
    this.onUndo,
    this.onTap,
    this.away,
    this.duration = const Duration(seconds: 4),
  });

  @override
  State<NoticeBar> createState() => _NoticeBarState();
}

class _NoticeBarState extends State<NoticeBar> with TickerProviderStateMixin {
  /// The offer left, from 1 down to 0.
  late final _left = AnimationController(
    vsync: this,
    duration: widget.duration,
    animationBehavior: AnimationBehavior.preserve,
    value: 1,
  )..addStatusListener(_onLeft);

  /// Carries the bar from where the finger left it, back home or away.
  late final AnimationController _fling;

  @override
  void initState() {
    super.initState();
    _fling = AnimationController(vsync: this)..addListener(_onFling);
  }

  var _drag = Offset.zero;
  var _from = Offset.zero;
  var _to = Offset.zero;
  var _gone = false;
  var _held = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  void _run() {
    // Keep an actionable offer open for a screen reader. A plain notice
    // must still make way for the next announcement.
    if (_gone ||
        _held ||
        widget.duration == null ||
        (widget.onUndo != null && MediaQuery.accessibleNavigationOf(context))) {
      _left.stop();
    } else if (!_left.isAnimating) {
      _left.reverse();
    }
  }

  void _onLeft(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      _leave(SnackBarClosedReason.timeout);
    }
  }

  void _leave(SnackBarClosedReason reason) {
    if (_gone) return;
    _gone = true;
    _left.stop();
    widget.onGone(reason);
  }

  void _undo() {
    if (_gone) return;
    widget.onUndo!();
    _leave(SnackBarClosedReason.action);
  }

  void _tap() {
    if (_gone) return;
    _gone = true;
    _left.stop();
    widget.onTap!();
  }

  void _onFling() {
    setState(() {
      _drag = Offset.lerp(
        _from,
        _to,
        Curves.easeOutCubic.transform(_fling.value),
      )!;
    });
    _report();
  }

  /// Tells the row how near the bar is to being thrown, measured against
  /// the same distances [_let] decides by.
  void _report() {
    final s = _shown;
    final away = math.max(s.dx.abs() / (_width * 0.25), s.dy / 36);
    widget.away?.value = away.clamp(0.0, 1.0);
  }

  // Measure at pickup. On desktop the bar can be confined to one pane.
  double _width = 1;

  // Upwards there is nowhere to throw it, so it only gives a little.
  Offset get _shown => Offset(_drag.dx, _drag.dy > 0 ? _drag.dy : _drag.dy / 4);

  // Solid for the first part of a pull: faded from the start, what is under
  // it showed through the words on the bar before it had gone anywhere.
  double get _opacity {
    final s = _shown;
    final away = math.max(
      (s.dx.abs() - _width * 0.15) / (_width * 0.45),
      (s.dy - 24) / 70,
    );
    return 1 - away.clamp(0.0, 1.0);
  }

  void _hold(DragDownDetails _) {
    if (_gone) return;
    _width = context.size!.width;
    _held = true;
    _left.stop();
    _fling.stop();
  }

  void _move(DragUpdateDetails details) {
    if (_gone) return;
    setState(() => _drag += details.delta);
    _report();
  }

  void _let(DragEndDetails details) {
    if (_gone) return;
    _held = false;
    final v = details.velocity.pixelsPerSecond;
    final s = _shown;
    final sideways = s.dx.abs() >= s.dy || v.dx.abs() > v.dy.abs();
    final thrown = sideways
        ? s.dx.abs() > _width * 0.25 ||
              (v.dx.abs() > 700 && v.dx.sign == s.dx.sign)
        : s.dy > 36 || v.dy > 700;
    if (!thrown) {
      _settle(const Duration(milliseconds: 240), Offset.zero);
      _run();
      return;
    }
    _gone = true;
    _left.stop();
    final to = sideways
        ? Offset(s.dx.sign * _width, _drag.dy)
        : Offset(_drag.dx, _drag.dy + 120);
    // Faded out by the time it gets there, so it goes at once rather than
    // fading a second time.
    _settle(const Duration(milliseconds: 180), to).whenComplete(() {
      if (mounted) widget.onGone(SnackBarClosedReason.swipe);
    });
  }

  void _cancel() {
    if (_gone) return;
    _held = false;
    _settle(const Duration(milliseconds: 240), Offset.zero);
    _run();
  }

  TickerFuture _settle(Duration duration, Offset to) {
    _from = _drag;
    _to = to;
    _fling.duration = duration;
    return _fling.forward(from: 0);
  }

  @override
  void dispose() {
    _left.dispose();
    _fling.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = AppTheme.accentOf(context).color;
    final content = Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: NoticeBar.height),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 18),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 20,
                child: widget.icon == null
                    ? CustomPaint(
                        painter: CheckMark(progress: 1, color: p.muted),
                      )
                    : Icon(widget.icon, size: 20, color: p.muted),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: widget.onUndo == null ? 10 : 0,
                  ),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      color: p.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                    child: widget.content,
                  ),
                ),
              ),
              if (widget.onUndo != null)
                SizedBox.square(
                  dimension: NoticeBar.height,
                  child: IconButton(
                    onPressed: _undo,
                    icon: Semantics(
                      label: S.of(context).undo,
                      child: UndoGlyph(
                        color: dark
                            ? Color.lerp(base, Colors.white, 0.3)!
                            : base,
                      ),
                    ),
                  ),
                )
              else
                widget.trailing ?? const SizedBox(width: 20),
            ],
          ),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap == null ? null : _tap,
      onPanDown: _hold,
      onPanUpdate: _move,
      onPanEnd: _let,
      onPanCancel: _cancel,
      child: Transform.translate(
        offset: _shown,
        child: Opacity(
          opacity: _opacity,
          // The action bars' surface, and the time left tinted over it.
          child: SurfaceBox(
            radius: NoticeBar.radius,
            surface: Surface.actionBars,
            child: CustomPaint(
              painter: widget.duration == null
                  ? null
                  : _Countdown(
                      left: _left,
                      tint: base.withValues(alpha: dark ? 0.26 : 0.2),
                    ),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// The tint recedes across the whole surface. Its soft edge starts beyond
/// the right end and finishes beyond the left, leaving no line on the glass.
class _Countdown extends CustomPainter {
  final Animation<double> left;
  final Color tint;

  _Countdown({required this.left, required this.tint}) : super(repaint: left);

  /// How much of the bar's width the soft edge takes.
  static const _soft = 0.4;

  @override
  void paint(Canvas canvas, Size size) {
    final pill = NoticeBar.radius.toRRect(Offset.zero & size);
    // Solid up to [from], the field's grey from [to]: whole at the start,
    // with the ramp past the far end, and gone by the end, with the ramp
    // before the near one.
    final reach = left.value * (1 + _soft);
    final from = (reach - _soft) * size.width;
    final to = reach * size.width;
    canvas.drawRRect(
      pill,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(from, 0),
          Offset(math.max(to, from + 1), 0),
          [tint, tint.withValues(alpha: 0)],
        ),
    );
  }

  @override
  bool shouldRepaint(_Countdown old) => old.left != left || old.tint != tint;
}

class UndoGlyph extends StatelessWidget {
  final Color color;
  const UndoGlyph({super.key, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _UndoArrow(color: color),
  );
}

/// The Undo arrow, drawn in the same round-ended stroke as the tick on
/// the other end of the bar: a head pointing back, and a line that runs out
/// and curls round under it. The stock icon was a filled hook of a different
/// weight from everything else on the bar.
class _UndoArrow extends CustomPainter {
  final Color color;

  const _UndoArrow({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    // Laid out on a 24-point square and scaled to whatever it is given.
    final k = size.width / 24;
    Offset at(double x, double y) => Offset(x * k, y * k);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final head = Path()
      ..moveTo(at(9, 14).dx, at(9, 14).dy)
      ..lineTo(at(4, 9).dx, at(4, 9).dy)
      ..lineTo(at(9, 4).dx, at(9, 4).dy);
    final radius = Radius.circular(5.5 * k);
    final tail = Path()
      ..moveTo(at(4, 9).dx, at(4, 9).dy)
      ..lineTo(at(14.5, 9).dx, at(14.5, 9).dy)
      ..arcToPoint(at(14.5, 20), radius: radius)
      ..lineTo(at(11, 20).dx, at(11, 20).dy);
    canvas
      ..drawPath(head, paint)
      ..drawPath(tail, paint);
  }

  @override
  bool shouldRepaint(_UndoArrow old) => old.color != color;
}
