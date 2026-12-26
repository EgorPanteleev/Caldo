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
    final navigation = _row([
      if (shell == null) esc,
      ('tab', null, () => onKey(TerminalKey.tab)),
      if (shell == null) backTab else left,
      ('↑', Icons.keyboard_arrow_up_rounded, () => onKey(TerminalKey.arrowUp)),
      (
        '↓',
        Icons.keyboard_arrow_down_rounded,
        () => onKey(TerminalKey.arrowDown),
      ),
      if (shell == null) left,
      (
        '→',
        Icons.keyboard_arrow_right_rounded,
        () => onKey(TerminalKey.arrowRight),
      ),
      if (shell == null) interrupt,
      if (input == null)
        ('↵', Icons.keyboard_return_rounded, () => onKey(TerminalKey.enter))
      else
        (
          labels.keyboardKeyBackspace,
          Icons.backspace_outlined,
          () => _edit(input, ''),
        ),
    ]);

    Widget? shortcuts;
    if (shell != null) {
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

      shortcuts = _row([
        if (_symbols) ...[
          backTab,
          for (final text in const ['_', '~', '|', '&', r'$']) symbol(text),
          (labels.backButtonTooltip, Icons.keyboard_alt_outlined, _toggle),
        ] else ...[
          esc,
          interrupt,
          symbol('/'),
          symbol('-'),
          input == null
              ? (Surface.messageBar.label(s), Icons.edit_outlined, shell.toggle)
              : (s.chatAsTerminal, Icons.terminal_rounded, shell.toggle),
          (labels.moreButtonTooltip, Icons.code_rounded, _toggle),
        ],
      ]);
    }

    return TextFieldTapRegion(
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: shell == null ? 520 : 800),
          child: Padding(
            padding: shell == null
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
                : const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: shortcuts == null
                ? navigation
                : _shellRows(shortcuts, navigation),
          ),
        ),
      ),
    );
  }

  // Reserve room for the longer symbols row even when hidden. Switching
  // keys must not move the arrows or resize the running terminal.
  Widget _shellRows(Widget shortcuts, Widget navigation) => LayoutBuilder(
    builder: (context, box) => box.maxWidth >= 13 * kMinInteractiveDimension
        ? Row(
            children: [
              Expanded(flex: 7, child: shortcuts),
              Expanded(flex: 6, child: navigation),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [shortcuts, navigation],
          ),
  );

  Widget _row(List<_Key> keys) {
    final shell = widget.shell != null;
    return SizedBox(
      height: shell ? kMinInteractiveDimension : 34,
      child: Row(
        children: [
          for (final (i, (label, icon, tap)) in keys.indexed) ...[
            if (!shell && i > 0) const SizedBox(width: 5),
            Expanded(
              child: Tooltip(
                message: label,
                excludeFromSemantics: true,
                child: _TermKey(
                  label: label,
                  icon: icon,
                  onTap: tap,
                  floating: widget.floating,
                  shell: shell,
                ),
              ),
            ),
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
