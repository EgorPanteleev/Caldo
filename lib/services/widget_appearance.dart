import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/task_views.dart';

/// The launcher draws Caldo's colours and words through Android RemoteViews.
/// Keep both palettes so system theme changes work with Caldo closed.
class WidgetAppearance {
  static const key = 'widget_appearance';

  static Future<void> save(
    SharedPreferences prefs,
    SettingsProvider settings,
  ) async {
    final look = settings.look;
    Map<String, int> palette(Brightness brightness) {
      final p = AppTheme.paletteFor(brightness, look);
      Color fill(Surface surface, Color base) {
        final colour = look.colourIn(surface, p, brightness);
        final effects = look.effectsOf(surface);
        return Color.alphaBlend(
          look.glassOf(surface)
              ? colour
              : Effects.fillOf(effects, colour) ?? colour,
          base,
        );
      }

      final ground = fill(Surface.ground, p.bg.withValues(alpha: 1));
      final calendar = look.calendarUsesGround(brightness)
          ? ground
          : fill(Surface.calendar, ground);
      final bar = fill(Surface.bar, ground);
      final calendarBar = fill(Surface.bar, calendar);
      return {
        for (final (name, colour) in [
          ('ground', ground),
          ('calendar', calendar),
          ('bar', bar),
          ('calendarBar', calendarBar),
          ('selection', fill(Surface.selection, bar)),
          ('calendarSelection', fill(Surface.selection, calendarBar)),
          ('rim', p.rim),
          ('dayBadge', look.colourOf(Surface.pills, brightness) ?? p.text),
          ('text', p.text),
          ('muted', p.muted),
          ('overdue', AppColors.overdue),
          ('weekend', AppColors.weekend),
        ])
          name: colour.toARGB32(),
      };
    }

    final s = S.current;
    final hidden = settings.hiddenScreens;
    await prefs.setString(
      key,
      jsonEncode({
        'visible': [
          if (taskViews.any((screen) => !hidden.contains(screen))) 'tasks',
          for (final screen in [
            AppScreen.calendar,
            AppScreen.vault,
            AppScreen.agents,
          ])
            if (!hidden.contains(screen)) screen.name,
          'settings',
        ],
        'schedule': !hidden.contains(AppScreen.schedule),
        'mode': settings.themeMode.name,
        'monday': settings.weekStartsMonday,
        'lang': s.code,
        'labels': {
          'tasks': s.tasks,
          'calendar': s.calendar,
          'vault': s.vault,
          'agents': s.agents,
          'settings': s.settings,
          'schedule': s.schedule,
          'emptyDay': s.nothingOnDay,
          'vaultLocked': s.vaultLocked,
          'noChats': s.noChats,
          'agentsSignIn': s.agentsSignIn,
        },
        for (final brightness in Brightness.values)
          brightness.name: palette(brightness),
      }),
    );
  }
}
