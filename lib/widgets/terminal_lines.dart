import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
// xterm exports the view but keeps its cell painter internal. Reuse its
// handling of wide characters, attributes, colours and font fallbacks.
// ignore: implementation_imports
import 'package:xterm/src/ui/painter.dart';
import 'package:xterm/xterm.dart';

/// On the phone xterm is read-only. Keep its actual view for layout,
/// input, hit testing and selection. Reuse rasterized scrollback while
/// only the viewport moves.
class TerminalLines extends SingleChildRenderObjectWidget {
  final TerminalView view;
  const TerminalLines({super.key, required this.view}) : super(child: view);

  @override
  RenderObject createRenderObject(BuildContext context) => _Lines(
    view,
    MediaQuery.devicePixelRatioOf(context),
    view.textScaler ?? MediaQuery.textScalerOf(context),
    MediaQuery.paddingOf(context).top,
  );
  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final lines = renderObject as _Lines;
    lines.update(
      view,
      MediaQuery.devicePixelRatioOf(context),
      view.textScaler ?? MediaQuery.textScalerOf(context),
      MediaQuery.paddingOf(context).top,
    );
  }
}

class _Lines extends RenderProxyBox {
  TerminalView view;
  double ratio;
  TextScaler scaler;
  double inset;
  _Lines(this.view, this.ratio, this.scaler, this.inset);
  final _images = <int, ui.Image>{};
  static const _count = 8;
  TerminalPainter? _painter;
  double? _width;

  void update(
    TerminalView next,
    double dpr,
    TextScaler textScaler,
    double top,
  ) {
    if (identical(view, next) &&
        ratio == dpr &&
        scaler == textScaler &&
        inset == top) {
      return;
    }
    inset = top;
    if (attached) _unlisten();
    if (next.terminal != view.terminal ||
        next.textStyle != view.textStyle ||
        next.theme != view.theme ||
        ratio != dpr ||
        scaler != textScaler) {
      _painter = null;
      _clear();
    }
    view = next;
    ratio = dpr;
    scaler = textScaler;
    if (attached) _listen();
    markNeedsPaint();
  }

  void _listen() {
    view.terminal.addListener(_changed);
    view.scrollController!.addListener(markNeedsPaint);
    view.controller!.addListener(markNeedsPaint);
    view.focusNode!.addListener(markNeedsPaint);
    PaintingBinding.instance.systemFonts.addListener(_fonts);
  }

  void _unlisten() {
    view.terminal.removeListener(_changed);
    view.scrollController!.removeListener(markNeedsPaint);
    view.controller!.removeListener(markNeedsPaint);
    view.focusNode!.removeListener(markNeedsPaint);
    PaintingBinding.instance.systemFonts.removeListener(_fonts);
  }

  void _fonts() {
    _painter = null;
    _changed();
  }

  void _changed() {
    _clear();
    markNeedsPaint();
  }

  void _clear() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listen();
  }

  @override
  void detach() {
    _unlisten();
    _clear();
    super.detach();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final terminal = view.terminal;
    final scroll = view.scrollController!;
    final controller = view.controller!;
    if (!view.readOnly ||
        terminal.isUsingAltBuffer ||
        !scroll.hasClients ||
        !scroll.position.hasContentDimensions ||
        scroll.position.extentAfter == 0 ||
        controller.selection != null ||
        controller.highlights.isNotEmpty) {
      super.paint(context, offset);
      return;
    }
    final painter = _painter ??= TerminalPainter(
      theme: view.theme,
      textStyle: view.textStyle,
      textScaler: scaler,
    );
    final padding = view.padding ?? EdgeInsets.zero;
    final h = painter.cellSize.height;
    final width = size.width - padding.horizontal;
    final height = size.height - padding.vertical;
    final lines = terminal.buffer.lines;
    if (h <= 0 ||
        width <= 0 ||
        height <= 0 ||
        width * ratio > 4096 ||
        h * _count * ratio > 4096 ||
        height * ratio > 4096 ||
        lines.length == 0) {
      super.paint(context, offset);
      return;
    }
    if (width != _width) {
      _clear();
      _width = width;
    }
    final y = scroll.offset - inset;
    final start = math.max(0, (y / h).floor() ~/ _count);
    final last = math.min(
      (lines.length - 1) ~/ _count,
      ((y + height) / h).floor() ~/ _count,
    );
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx + padding.left, offset.dy + padding.top);
    canvas.clipRect(Rect.fromLTWH(0, 0, width, height), doAntiAlias: false);
    final paint = Paint()..filterQuality = FilterQuality.low;
    final pixels = Size(width, h * _count) * ratio;
    for (var i = start; i <= last; i++) {
      final image = _images.putIfAbsent(i, () {
        final rec = ui.PictureRecorder();
        final c = Canvas(rec)..scale(ratio);
        for (var j = 0; j < _count && i * _count + j < lines.length; j++) {
          painter.paintLine(c, Offset(0, j * h), lines[i * _count + j]);
        }
        final picture = rec.endRecording();
        final img = picture.toImageSync(
          pixels.width.ceil(),
          pixels.height.ceil(),
        );
        picture.dispose();
        return img;
      });
      canvas.drawImageRect(
        image,
        Offset.zero & pixels,
        Rect.fromLTWH(0, i * _count * h - y, width, h * _count),
        paint,
      );
    }
    if (terminal.cursorVisibleMode || view.alwaysShowCursor) {
      painter.paintCursor(
        canvas,
        Offset(
          terminal.buffer.cursorX * painter.cellSize.width,
          terminal.buffer.absoluteCursorY * h - y,
        ),
        cursorType: view.cursorType,
        hasFocus: view.focusNode!.hasFocus,
      );
    }
    canvas.restore();
    _images.removeWhere((i, image) {
      if (i >= start - 1 && i <= last + 1) return false;
      image.dispose();
      return true;
    });
  }
}
