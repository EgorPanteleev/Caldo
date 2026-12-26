import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import '../utils/platform.dart';

/// Keep pasted control characters out of the shell. xterm receives mobile
/// keyboard pastes as text and desktop clipboard shortcuts through paste().
/// Real terminal keys (including Ctrl+C) use keyInput instead.
class ShellTerminal extends Terminal {
  final VoidCallback onBlockedPaste;

  ShellTerminal({required this.onBlockedPaste}) : super(maxLines: 10000);

  static final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');
  static bool plain(String text) => !_control.hasMatch(text);

  @override
  void textInput(String text) {
    if (text == '\n' || text == '\r') {
      keyInput(TerminalKey.enter);
    } else if (plain(text)) {
      super.textInput(text);
    } else {
      onBlockedPaste();
    }
  }

  @override
  void paste(String text) {
    if (plain(text)) {
      super.paste(text);
    } else {
      onBlockedPaste();
    }
  }
}

/// How big the terminal's text is, kept per device: the phone and the desk
/// want different sizes.
class TerminalFont {
  static const _key = 'terminal_font';
  static double get standard => onDesktop ? 13 : 11;

  static Future<double> read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getDouble(_key) ?? standard;
    } catch (_) {
      return standard;
    }
  }

  static Future<void> write(double size) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_key, size);
  }

  /// Room either side of the text.
  static const side = 10.0;

  /// JetBrains Mono, bundled: Android's own monospace is wide-set and thin.
  /// What it hasn't got comes from Term Symbols (Claude's ⏵ and ⎿ are in
  /// no font Android has), then the system's.
  ///
  /// The same one while the size is: xterm tells styles apart by identity,
  /// and a new one throws away every letter it has laid out.
  static TerminalStyle style(double size) => _style?.fontSize == size
      ? _style!
      : _style = TerminalStyle(
          fontSize: size,
          fontFamily: 'JetBrains Mono',
          fontFamilyFallback: _fallback,
        );

  static TerminalStyle? _style;

  static final _fallback = [
    'Term Symbols',
    ...const TerminalStyle().fontFamilyFallback,
  ];

  /// About how many columns and rows a terminal of [size] gets on [screen],
  /// for a chat started before its terminal has been laid out.
  static (int, int) fit(Size screen, double size) => (
    ((screen.width - 2 * side) / (size * 0.6)).floor(),
    ((screen.height - 220) / (size * 1.2)).floor(),
  );
}

/// A finger's swipe over a program that draws its own screen — Claude,
/// Codex, anything in the alternate screen — sent to it as the mouse's
/// wheel, a notch a line, as a terminal on a computer would: xterm.dart
/// drops a swipe there, so the user could not scroll the chat at all. A
/// program that has not asked for the mouse gets the arrow keys instead.
///
/// It only listens, taking no part in the gestures, so xterm's own
/// scrolling of the ordinary screen's history and a mouse's selection on
/// a desk are left as they are.
class TermSwipe extends StatefulWidget {
  final Terminal terminal;
  final double lineHeight;
  final double cellWidth;

  /// Where the terminal's first cell starts inside [child].
  final Offset padding;
  final bool enabled;
  final Widget child;

  const TermSwipe({
    super.key,
    required this.terminal,
    required this.lineHeight,
    required this.cellWidth,
    required this.padding,
    required this.enabled,
    required this.child,
  });

  /// [data] with xterm.dart's wheel set right: it numbers the wheel's
  /// buttons 68–71 where terminals use 64–67, which reads as the wheel
  /// with Shift held, and Claude does not scroll for that.
  static String wheelFixed(String data) => data
      .replaceAllMapped(
        RegExp(r'\x1b\[<(6[89]|7[01]);'),
        (m) => '\x1b[<${int.parse(m[1]!) - 4};',
      )
      .replaceAllMapped(
        RegExp('\x1b\\[M([\x64-\x67])'),
        (m) => '\x1b[M${String.fromCharCode(m[1]!.codeUnitAt(0) - 4)}',
      );

  @override
  State<TermSwipe> createState() => _TermSwipeState();
}

class _TermSwipeState extends State<TermSwipe> {
  int? _finger;
  double _moved = 0;

  void _down(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch &&
        e.kind != PointerDeviceKind.stylus) {
      return;
    }
    _finger = e.pointer;
    _moved = 0;
  }

  void _move(PointerMoveEvent e) {
    final t = widget.terminal;
    if (e.pointer != _finger || !widget.enabled || !t.isUsingAltBuffer) return;
    _moved += e.delta.dy;
    final cell = CellOffset(
      ((e.localPosition.dx - widget.padding.dx) / widget.cellWidth)
          .floor()
          .clamp(0, t.viewWidth - 1),
      ((e.localPosition.dy - widget.padding.dy) / widget.lineHeight)
          .floor()
          .clamp(0, t.viewHeight - 1),
    );
    while (_moved.abs() >= widget.lineHeight) {
      // A finger drawn down brings what is above into view: the wheel up.
      final up = _moved > 0;
      _moved -= up ? widget.lineHeight : -widget.lineHeight;
      if (t.mouseMode.reportScroll) {
        t.mouseInput(
          up ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
          TerminalMouseButtonState.down,
          cell,
        );
      } else {
        t.keyInput(up ? TerminalKey.arrowUp : TerminalKey.arrowDown);
      }
    }
  }

  void _up(PointerEvent e) {
    if (e.pointer == _finger) _finger = null;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: widget.child,
  );
}

/// What the agent wrote, less what xterm.dart would read wrongly: requests
/// with a private prefix (`ESC [ > 4 ; 2 m`, Claude asking for a keyboard
/// mode) reach its SGR as if plain, and underlined everything after.
/// A sequence cut across two pieces is held until the rest comes.
class TermCleaner {
  /// Whether leaving the alternate screen is dropped.
  final bool Function() keepAlternate;

  TermCleaner({bool Function()? keepAlternate})
    : keepAlternate = keepAlternate ?? (() => false);

  String _held = '';

  static final _private = RegExp(r'\x1b\[[<>=][0-9;:]*[@-~]');
  static final _leaveAlternate = RegExp(r'\x1b\[\?(?:1049|1047|47)l');

  /// An escape sequence not yet ended at the end of a piece.
  static final _open = RegExp(r'\x1b(\[[0-9;:<>=?]*)?$');

  String add(String data) {
    var text = _held + data;
    _held = '';
    final open = _open.firstMatch(text);
    if (open != null) {
      _held = text.substring(open.start);
      text = text.substring(0, open.start);
    }
    text = text.replaceAll(_private, '');
    return keepAlternate() ? text.replaceAll(_leaveAlternate, '') : text;
  }
}
