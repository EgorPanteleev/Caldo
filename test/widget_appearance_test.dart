import 'dart:convert';

import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/services/today_widget.dart';
import 'package:caldo/services/widget_appearance.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'retired launches do not open a blank task, but widget Add does',
    () async {
      const channel = MethodChannel('caldo/widget');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        channel.setMethodCallHandler(null);
      });
      TodayWidget.enable();
      final actions = <Object?>[];
      for (final request in [
        {'chat': 'old'},
        {'task': null, 'day': '2026-12-28'},
        {'task': 42},
        {'tab': 'calendar'},
        {'invite': 'code'},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => request);
        await TodayWidget.listen(
          (id, day) => actions.add((id, day)),
          invited: actions.add,
          tab: actions.add,
        );
      }
      expect(actions, [(null, '2026-12-28'), (42, null), 'calendar', 'code']);
    },
  );

  test(
    'widgets follow the saved palettes and week start independently of app tabs',
    () async {
      TodayWidget.enable();
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      final prefs = await SharedPreferences.getInstance();

      await settings.update(
        themeMode: ThemeMode.light,
        look: Look.defaults
            .withColour(
              Surface.ground,
              Brightness.dark,
              const Color(0xFF20232A),
            )
            .withColour(Surface.bar, Brightness.light, const Color(0xFFDDEEFF)),
        hiddenScreens: {AppScreen.vault, AppScreen.schedule},
        weekStartsMonday: false,
      );

      Map read() => jsonDecode(prefs.getString(WidgetAppearance.key)!) as Map;
      final snapshot = read();
      expect(snapshot['mode'], 'light');
      expect(snapshot['monday'], isFalse);
      expect((snapshot['dark'] as Map)['ground'], 0xFF20232A);
      expect((snapshot['light'] as Map)['bar'], 0xFFDDEEFF);

      await settings.update(
        hiddenScreens: {
          AppScreen.schedule,
          AppScreen.board,
          AppScreen.done,
          AppScreen.calendar,
        },
      );
      expect(read(), snapshot);
    },
  );
}
