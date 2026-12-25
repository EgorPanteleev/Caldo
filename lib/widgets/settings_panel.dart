import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'screen_header.dart';
import 'surface_box.dart';

/// Rounded panel for grouped settings or form rows, with optional text outside.
class SettingsPanel extends StatelessWidget {
  const SettingsPanel({
    super.key,
    this.label,
    this.footnote,
    this.stretch = false,
    this.surfaceRadius = BorderRadius.zero,
    required this.children,
  });

  final String? label;
  final String? footnote;
  final bool stretch;
  final BorderRadius surfaceRadius;
  final List<Widget> children;

  static const radius = BorderRadius.all(Radius.circular(16));

  static Widget note(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
    child: Text(
      text,
      style: TextStyle(
        color: AppTheme.of(context).faint,
        fontSize: 12.5,
        height: 1.4,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: stretch
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.start,
      children: [
        if (label case final label?)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: SectionLabel(label),
          ),
        ClipRRect(
          borderRadius: radius,
          child: SurfaceBox(
            surface: Surface.panel,
            colour: p.panel,
            radius: surfaceRadius,
            child: Material(
              type: MaterialType.transparency,
              child: Column(children: children),
            ),
          ),
        ),
        if (footnote case final footnote?) note(context, footnote),
      ],
    );
  }
}

/// An interactive setting or form choice with a title and optional detail.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.value,
    this.trailing,
    this.onTap,
    this.danger = false,
    this.warn = false,
    this.selected = false,
  }) : _compact = false;

  /// A choice row with a shorter minimum height and a two-line value.
  const SettingsRow.compact({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    this.trailing,
    this.onTap,
  }) : leading = null,
       danger = false,
       warn = false,
       selected = false,
       _compact = true;

  final IconData? icon;
  final Widget? leading;
  final String title;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;
  final bool warn;
  final bool selected;
  final bool _compact;

  /// Where the titles start, from the panel's edge.
  static const textStart = 16.0 + 24 + 16;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final colour = danger ? AppColors.overdue : null;
    final vertical = _compact ? 9.0 : 10.0;
    final leading =
        this.leading ??
        Icon(icon, size: _compact ? 22 : 21, color: colour ?? p.muted);
    final end =
        trailing ??
        (onTap == null || danger
            ? null
            : Icon(Icons.chevron_right, size: 20, color: p.faint));
    final row = Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        vertical,
        trailing == null ? 12 : 8,
        vertical,
      ),
      child: Row(
        children: [
          _compact ? leading : SizedBox(width: 24, child: leading),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: _compact ? MainAxisSize.min : MainAxisSize.max,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colour ?? p.text,
                    fontSize: 15,
                    fontWeight: _compact ? null : FontWeight.w500,
                  ),
                ),
                if (value case final value?
                    when !_compact || value.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: _compact ? 2 : null,
                    overflow: _compact ? TextOverflow.ellipsis : null,
                    style: TextStyle(
                      color: warn ? AppColors.overdue : p.muted,
                      fontSize: 13,
                      height: _compact ? null : 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (!_compact) const SizedBox(width: 8),
          ?end,
        ],
      ),
    );
    return InkWell(
      onTap: onTap,
      child: _compact
          ? ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 54),
              child: row,
            )
          : Container(
              color: selected ? p.field : null,
              constraints: const BoxConstraints(minHeight: 58),
              child: row,
            ),
    );
  }
}
