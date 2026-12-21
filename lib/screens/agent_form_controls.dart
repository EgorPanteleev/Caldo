import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/background_surface.dart';

class AgentFormSection extends StatelessWidget {
  final String text;

  const AgentFormSection(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: p.faint,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

class AgentFormChoices extends StatelessWidget {
  final List<Widget> children;

  const AgentFormChoices({super.key, required this.children});

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 6, runSpacing: 6, children: children);
}

/// One choice among a few: neutral, as the app's controls are — the one
/// chosen in the field's grey, the rest the ground with a hairline, as
/// the group chips are.
class AgentFormChoice extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;

  const AgentFormChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Material(
      color: selected ? p.field : p.bg,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? p.muted.withValues(alpha: 0.5) : p.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 15, color: selected ? p.text : p.muted),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? p.text : p.muted,
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AgentFormField extends StatelessWidget {
  final TextEditingController controller;
  final String? hint;
  final int lines;

  const AgentFormField({
    super.key,
    required this.controller,
    this.hint,
    this.lines = 1,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SurfaceBox(
      surface: Surface.field,
      radius: BorderRadius.circular(12),
      colour: p.field,
      child: TextField(
        controller: controller,
        minLines: lines == 1 ? 1 : 3,
        maxLines: lines,
        style: TextStyle(color: p.text, fontSize: 14.5),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          filled: false,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}
