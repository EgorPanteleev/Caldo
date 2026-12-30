import 'package:flutter/material.dart';

/// Line width in the navigation icons' 22 × 22 coordinate space.
const navigationStrokeWidth = 1.45;
const _halfStroke = navigationStrokeWidth / 2;

/// The two-line Calendar page shared by the tab and sidebar.
class CalendarGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const CalendarGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _CalendarPainter(selected, color),
  );
}

class _CalendarPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _CalendarPainter(this.selected, this.color);

  static const _pageBounds = Rect.fromLTRB(2.75, 3.65, 19.25, 20.15);
  static final _inside = _pageBounds.deflate(navigationStrokeWidth);
  static final _page = Path.combine(
    PathOperation.union,
    Path()..addRRect(RRect.fromRectXY(_pageBounds, 1.85, 1.85)),
    Path()
      ..addRect(const Rect.fromLTWH(5.7, 1.85, navigationStrokeWidth, 2.65))
      ..addRect(const Rect.fromLTWH(14.85, 1.85, navigationStrokeWidth, 2.65)),
  );

  static RRect _line(double x, double y, double width) => RRect.fromRectXY(
    Rect.fromLTWH(x, y - _halfStroke, width, navigationStrokeWidth),
    0.55,
    0.55,
  );

  static final _longLine = _line(7, 11.9, 8);
  static final _shortLine = _line(7, 15.55, 5.4);
  static final _divider = Rect.fromCenter(
    center: const Offset(11, 8.25),
    width: _inside.width,
    height: navigationStrokeWidth,
  );
  static final _outline = Path.from(_page)
    ..fillType = PathFillType.evenOdd
    ..addRect(Rect.fromPoints(_inside.topLeft, _divider.topRight))
    ..addRect(Rect.fromPoints(_divider.bottomLeft, _inside.bottomRight))
    ..addRRect(_longLine)
    ..addRRect(_shortLine);
  // The cutouts reveal the selected surface, including its glass effects.
  static final _filled = Path.from(_page)
    ..fillType = PathFillType.evenOdd
    ..addRRect(_line(4.95, 6.5, 12.1))
    ..addRRect(_longLine)
    ..addRRect(_shortLine);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.drawPath(selected ? _filled : _outline, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CalendarPainter old) =>
      old.selected != selected || old.color != color;
}

/// The rounded Vault padlock shared by the tab and sidebar.
class VaultGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const VaultGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _VaultPainter(selected, color),
  );
}

class _VaultPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _VaultPainter(this.selected, this.color);

  static const _body = RRect.fromLTRBXY(3.65, 8.5, 18.35, 19.9, 3.35, 3.35);
  static final _inside = _body.deflate(navigationStrokeWidth);
  static const _shackleCorner = Radius.circular(2.9);
  static final _shackle = Path()
    ..moveTo(7.075, 9.2)
    ..lineTo(7.075, 5.775)
    ..arcToPoint(const Offset(9.975, 2.875), radius: _shackleCorner)
    ..lineTo(12.025, 2.875)
    ..arcToPoint(const Offset(14.925, 5.775), radius: _shackleCorner)
    ..lineTo(14.925, 9.2);
  static final _keyhole = Path()
    ..addOval(Rect.fromCircle(center: const Offset(11, 13.32), radius: 1.32))
    ..addRRect(
      const RRect.fromLTRBXY(
        11 - _halfStroke,
        13.25,
        11 + _halfStroke,
        16.9,
        _halfStroke,
        _halfStroke,
      ),
    );
  // Let the selection surface show through the keyhole, including on glass.
  static final _filled = Path.combine(
    PathOperation.difference,
    Path()..addRRect(_body),
    _keyhole,
  );

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    final ink = Paint()..color = color;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.drawPath(
      _shackle,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = navigationStrokeWidth,
    );
    if (selected) {
      canvas.drawPath(_filled, ink);
    } else {
      canvas.drawDRRect(_body, _inside, ink);
      canvas.drawPath(_keyhole, ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VaultPainter old) =>
      old.selected != selected || old.color != color;
}

/// Two stacked cards shared by the Tasks tab and sidebar.
class TasksGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const TasksGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _TasksPainter(selected, color),
  );
}

class _TasksPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _TasksPainter(this.selected, this.color);

  static final _card = Path()
    ..moveTo(4.42, 10.31)
    ..quadraticBezierTo(2, 8.9, 4.42, 7.49)
    ..lineTo(8.58, 5.06)
    ..quadraticBezierTo(11, 3.65, 13.42, 5.06)
    ..lineTo(17.58, 7.49)
    ..quadraticBezierTo(20, 8.9, 17.58, 10.31)
    ..lineTo(13.42, 12.74)
    ..quadraticBezierTo(11, 14.15, 8.58, 12.74)
    ..close();

  // The rear card shows only its shorter, rounded lower edge.
  static final _lowerEdge = Path()
    ..moveTo(3.65, 13.98)
    ..lineTo(8.72, 16.96)
    ..quadraticBezierTo(11, 18.3, 13.28, 16.96)
    ..lineTo(18.35, 13.98);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = navigationStrokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    if (selected) canvas.drawPath(_card, Paint()..color = color);
    canvas.drawPath(_card, stroke);
    canvas.drawPath(_lowerEdge, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TasksPainter old) =>
      old.selected != selected || old.color != color;
}
