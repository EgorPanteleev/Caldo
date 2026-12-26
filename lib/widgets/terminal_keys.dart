import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'surface_box.dart';

typedef _Key = (String, IconData?, VoidCallback);

/// Shells can switch between the prompt and a local command draft.
/// Other terminals keep their program keys separate from the draft.
class TerminalKeys extends StatefulWidget {
  final void Function(TerminalKey key, {bool shift, bool ctrl}) onKey;
  final bool floating;
  final ({
    TextEditingController? draft,
    ValueChanged<String> type,
    VoidCallback toggle,
  })?
  shell;

  const TerminalKeys({
    super.key,
    required this.onKey,
    required this.floating,
    this.shell,
  });

  @override
  State<TerminalKeys> createState() => _TerminalKeysState();
}

class _TerminalKeysState extends State<TerminalKeys> {
  bool _symbols = false;

  void _toggle() {
    HapticFeedback.selectionClick();
    setState(() => _symbols = !_symbols);
  }

  void _edit(TextEditingController input, String text) {
    final value = input.value;
    final selection = value.selection;
    final end = selection.isValid ? selection.end : value.text.length;
    var start = selection.isValid ? selection.start : end;
    if (text.isEmpty && start == end) {
      if (value.text.isEmpty) {
        widget.onKey(TerminalKey.backspace);
        return;
      }
      if (end == 0) return;
      start -= value.text.substring(0, end).characters.last.length;
    }
    HapticFeedback.selectionClick();
    input.value = TextEditingValue(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final input = shell?.draft;
    final onKey = widget.onKey;
    final s = S.of(context);
    final labels = MaterialLocalizations.of(context);
    final esc = ('esc', null, () => onKey(TerminalKey.escape));
    final backTab = ('⇧tab', null, () => onKey(TerminalKey.tab, shift: true));
    final interrupt = (
      shell == null ? '^C' : 'Ctrl+C',
      null,
      () => onKey(TerminalKey.keyC, ctrl: true),
    );
    final left = (
      '←',
      Icons.keyboard_arrow_left_rounded,
      () => onKey(TerminalKey.arrowLeft),
    );
    final up = (
      '↑',
      Icons.keyboard_arrow_up_rounded,
      () => onKey(TerminalKey.arrowUp),
    );
    final down = (
      '↓',
      Icons.keyboard_arrow_down_rounded,
      () => onKey(TerminalKey.arrowDown),
    );
    final right = (
      '→',
      Icons.keyboard_arrow_right_rounded,
      () => onKey(TerminalKey.arrowRight),
    );
    final tab = ('tab', null, () => onKey(TerminalKey.tab));
    final enter = (
      '↵',
      Icons.keyboard_return_rounded,
      () => onKey(TerminalKey.enter),
    );

    final Widget keys;
    if (shell == null) {
      keys = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: _row([
          esc,
          tab,
          backTab,
          up,
          down,
          left,
          right,
          interrupt,
          enter,
        ]),
      );
    } else {
      _Key symbol(String text) => (
        text,
        null,
        () {
          if (input != null) {
            _edit(input, text);
          } else {
            HapticFeedback.selectionClick();
            shell.type(text);
          }
        },
      );

      keys = _shellRows(
        [
          if (_symbols) ...[
            backTab,
            symbol('_'),
            symbol('~'),
            symbol('|'),
          ] else ...[
            esc,
            interrupt,
            symbol('/'),
          ],
          up,
          if (_symbols) ...[
            symbol('&'),
            symbol(r'$'),
          ] else ...[
            symbol('-'),
            input == null
                ? (
                    Surface.messageBar.label(s),
                    Icons.edit_outlined,
                    shell.toggle,
                  )
                : (s.chatAsTerminal, Icons.terminal_rounded, shell.toggle),
          ],
        ],
        [
          tab,
          _symbols
              ? (labels.backButtonTooltip, Icons.keyboard_alt_outlined, _toggle)
              : (labels.moreButtonTooltip, Icons.code_rounded, _toggle),
          left,
          down,
          right,
          input == null
              ? enter
              : (
                  labels.keyboardKeyBackspace,
                  Icons.backspace_outlined,
                  () => _edit(input, ''),
                ),
        ],
      );
    }

    return TextFieldTapRegion(
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: shell == null ? 520 : 480),
          child: keys,
        ),
      ),
    );
  }

  Widget _shellRows(List<_Key> top, List<_Key> bottom) => LayoutBuilder(
    builder: (context, box) {
      // Anchor the inverted T from the right. Even on a 320pt phone
      // leave four 44pt symbols to the left of Up without moving Down.
      const symbols = 4 * 44.0;
      const minimum = symbols + 3 * kMinInteractiveDimension;
      final inset = ((box.maxWidth - minimum) / 2).clamp(0.0, 6.0);
      final width = box.maxWidth - inset * 2;
      final cell = min(
        width / 6,
        max(kMinInteractiveDimension, (width - symbols) / 3),
      );

      return Padding(
        padding: EdgeInsets.symmetric(horizontal: inset, vertical: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _row(top, trailing: 3, cell: cell),
            _row(bottom, trailing: 4, cell: cell),
          ],
        ),
      );
    },
  );

  Widget _row(List<_Key> keys, {int trailing = 0, double? cell}) {
    final shell = widget.shell != null;
    Widget button(_Key key) {
      final (label, icon, tap) = key;
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: _TermKey(
          label: label,
          icon: icon,
          onTap: tap,
          floating: widget.floating,
          shell: shell,
        ),
      );
    }

    return SizedBox(
      height: shell ? kMinInteractiveDimension : 34,
      child: Row(
        textDirection: shell ? TextDirection.ltr : null,
        children: [
          for (final (i, key) in keys.indexed) ...[
            if (!shell && i > 0) const SizedBox(width: 5),
            if (i < keys.length - trailing)
              Expanded(child: button(key))
            else
              SizedBox(width: cell, child: button(key)),
          ],
        ],
      ),
    );
  }
}

class _TermKey extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback onTap;
  final bool floating;
  final bool shell;

  const _TermKey({
    required this.onTap,
    required this.floating,
    required this.label,
    required this.shell,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final ink = shell ? p.text : p.muted;
    final radius = BorderRadius.circular(shell ? 12 : 9);
    // Inset the painted caps, keeping the whole cell tappable.
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: EdgeInsets.all(shell ? 2 : 0),
          child: SurfaceBox(
            surface: Surface.actionBars,
            opaqueBackdrop: true,
            frostOnGround:
                !floating &&
                !EffectComposition.liquidGlass(
                  Look.current.effectsOf(Surface.actionBars),
                ),
            radius: radius,
            colour: p.panel,
            child: const SizedBox.expand(),
          ),
        ),
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Center(child: _face(ink)),
          ),
        ),
      ],
    );
  }

  Widget _face(Color ink) {
    if (icon != null) {
      return Icon(
        icon,
        semanticLabel: label,
        size: shell ? 24 : 20,
        color: ink,
      );
    }
    final size = label.length == 1 ? 19.0 : 14.0;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: shell ? 6 : 0),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            color: ink,
            fontSize: shell ? size : 12.5,
            fontFamily: 'JetBrains Mono',
          ),
        ),
      ),
    );
  }
}
