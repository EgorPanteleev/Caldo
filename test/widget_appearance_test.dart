import 'dart:convert';

import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/services/today_widget.dart';
import 'package:caldo/services/widget_appearance.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'widget appearance follows the saved tabs and both app palettes',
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
      expect(snapshot['visible'], ['tasks', 'calendar', 'agents', 'settings']);
      expect(snapshot['schedule'], isFalse);
      expect(snapshot['monday'], isFalse);
      expect((snapshot['dark'] as Map)['ground'], 0xFF20232A);
      expect((snapshot['light'] as Map)['bar'], 0xFFDDEEFF);

      await settings.update(
        hiddenScreens: {AppScreen.schedule, AppScreen.board, AppScreen.done},
      );
      expect(read()['visible'], ['calendar', 'vault', 'agents', 'settings']);
    },
  );

  test(
    'widget chat copy only publishes an active account’s display rows',
    () async {
      TodayWidget.enable();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('sync_server', 'https://caldo.example');
      await prefs.setString(
        'sync_session',
        jsonEncode({
          'user': {'id': 'actual-user'},
          'access_token': 'ignored',
        }),
      );
      final chats = [(id: 'chat', title: 'Release notes')];
      await TodayWidget.publishChats(
        user: 'other-user',
        current: () => true,
        chats: chats,
      );
      await TodayWidget.publishChats(
        user: 'actual-user',
        current: () => false,
        chats: chats,
      );
      expect(prefs.getString(TodayWidget.chatsKey), isNull);

      await TodayWidget.publishChats(
        user: 'actual-user',
        current: () => true,
        chats: chats,
      );
      expect(jsonDecode(prefs.getString(TodayWidget.chatsKey)!), {
        'user': 'actual-user',
        'server': 'https://caldo.example',
        'chats': [
          {'id': 'chat', 'title': 'Release notes'},
        ],
      });
    },
  );
}
