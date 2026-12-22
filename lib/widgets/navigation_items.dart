import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/app_screen.dart';
import 'navigation_glyphs.dart';
import 'settings_glyph.dart';

/// Screens with a tab of their own between Tasks and Settings.
const standaloneTabs = [AppScreen.calendar, AppScreen.vault, AppScreen.agents];

/// What the tab bar and the desktop's sidebar draw for each screen, in the
/// order of [AppScreen] and Settings last. Settings draws its list of
/// screens from it too, so a screen looks the same everywhere.
final screenItems = [
  // A list, not a tick: the screen is a running order of days, and a tick
  // is what sits on each of the rows inside it.
  ScreenItem(Icons.list_alt_outlined, Icons.list_alt, (s) => s.schedule),
  ScreenItem(
    Icons.calendar_month_outlined,
    Icons.calendar_month,
    (s) => s.calendar,
    glyph: (selected, color) => CalendarGlyph(selected: selected, color: color),
  ),
  ScreenItem(Icons.view_kanban_outlined, Icons.view_kanban, (s) => s.board),
  ScreenItem(Icons.task_alt_outlined, Icons.task_alt, (s) => s.done),
  ScreenItem(
    Icons.lock_outline_rounded,
    Icons.lock_rounded,
    (s) => s.vault,
    glyph: (selected, color) => VaultGlyph(selected: selected, color: color),
  ),
  ScreenItem(
    Icons.terminal_rounded,
    Icons.terminal_rounded,
    (s) => s.agents,
    glyph: (selected, color) => AgentsGlyph(selected: selected, color: color),
  ),
  ScreenItem(
    Icons.settings_outlined,
    Icons.settings,
    (s) => s.settings,
    glyph: (selected, color) => SettingsGlyph(selected: selected, color: color),
  ),
];

/// The shared entry point for the three task views.
final tasksItem = ScreenItem(
  Icons.check_box_outlined,
  Icons.check_box,
  (s) => s.tasks,
  glyph: (selected, color) => TasksGlyph(selected: selected, color: color),
);

class ScreenItem {
  final IconData icon;
  final IconData activeIcon;
  final String Function(S) label;

  /// Draws the tab in place of [icon] where a font icon won't do.
  final Widget Function(bool selected, Color color)? glyph;

  const ScreenItem(this.icon, this.activeIcon, this.label, {this.glyph});
}
