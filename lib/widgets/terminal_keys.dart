import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'surface_box.dart';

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
    final backTab = ('⇧tab', null, () => onKey(TerminalKey.tab, shift: true));
    final left = (
      '←',
      Icons.keyboard_arrow_left_rounded,
      () => onKey(TerminalKey.arrowLeft),
    );
    final keys = <(String, IconData?, VoidCallback)>[
      if (shell != null && _symbols) ...[
        backTab,
        for (final symbol in const ['/', '-', '_', '~', '|', '&', r'$'])
          (
            symbol,
            null,
            () {
              if (input != null) {
                _edit(input, symbol);
              } else {
                HapticFeedback.selectionClick();
                shell.type(symbol);
              }
            },
          ),
        (labels.backButtonTooltip, Icons.keyboard_alt_outlined, _toggle),
      ] else ...[
        ('esc', null, () => onKey(TerminalKey.escape)),
        ('tab', null, () => onKey(TerminalKey.tab)),
        if (shell != null) left else backTab,
        (
          '↑',
          Icons.keyboard_arrow_up_rounded,
          () => onKey(TerminalKey.arrowUp),
        ),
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
        ('^C', null, () => onKey(TerminalKey.keyC, ctrl: true)),
        if (input == null)
          ('↵', Icons.keyboard_return_rounded, () => onKey(TerminalKey.enter))
        else
          (
            labels.keyboardKeyBackspace,
            Icons.backspace_outlined,
            () => _edit(input, ''),
          ),
        if (shell != null)
          (labels.moreButtonTooltip, Icons.code_rounded, _toggle),
      ],
      if (shell != null)
        input == null
            ? (Surface.messageBar.label(s), Icons.edit_outlined, shell.toggle)
            : (s.chatAsTerminal, Icons.terminal_rounded, shell.toggle),
    ];
    return TextFieldTapRegion(
      child: Align(
        alignment: Alignment.centerLeft,
        // On a desk the row would stretch into slabs.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: SizedBox(
              height: shell != null ? 40 : 34,
              child: Row(
                children: [
                  for (final (i, (label, icon, tap)) in keys.indexed) ...[
                    if (i > 0) SizedBox(width: shell != null ? 3 : 5),
                    Expanded(
                      child: Tooltip(
                        message: label,
                        excludeFromSemantics: true,
                        child: _TermKey(
                          label: label,
                          icon: icon,
                          onTap: tap,
                          floating: widget.floating,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TermKey extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback onTap;
  final bool floating;

  const _TermKey({
    required this.onTap,
    required this.floating,
    required this.label,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SurfaceBox(
      surface: Surface.actionBars,
      opaqueBackdrop: true,
      frostOnGround:
          !floating &&
          !EffectComposition.liquidGlass(
            Look.current.effectsOf(Surface.actionBars),
          ),
      radius: BorderRadius.circular(9),
      colour: p.panel,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: Center(
            child: icon != null
                ? Icon(icon, semanticLabel: label, size: 20, color: p.muted)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        color: p.muted,
                        fontSize: 12.5,
                        fontFamily: 'JetBrains Mono',
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
