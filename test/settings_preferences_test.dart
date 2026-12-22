import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/models/app_screen.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/settings/settings_migrations.dart';
import 'package:caldo/settings/settings_preferences.dart';
import 'package:caldo/settings/settings_restore_journal.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = AppDatabase.instance;

  setUpAll(initTestDatabase);
  setUp(resetTestDatabase);
  tearDownAll(db.close);

  test(
    'navigation and appearance decode legacy preferences independently',
    () async {
      final preset = LookPreset.builtIn
          .singleWhere((preset) => preset.name == 'Indigo')
          .named('Saved');
      SharedPreferences.setMockInitialValues({
        'start_screen': 'unknown',
        'hidden_screens': ['calendar', 'unknown', 'calendar'],
        'theme_mode': 'system',
        'accent_id': preset.accent.id,
        'app_look': preset.look.toStorage(),
        'look_presets': LookPreset.toStorage([preset]),
        'look_preset_base': preset.name,
      });
      final prefs = await SharedPreferences.getInstance();
      final navigation = SettingsPreferences.navigation(prefs);
      expect(navigation.chosen, AppScreen.schedule);
      expect(navigation.hidden, {AppScreen.calendar});

      final before = Look.current;
      final appearance = SettingsPreferences.appearance(prefs);
      expect(appearance.theme, ThemeMode.system);
      expect(appearance.accent.id, preset.accent.id);
      expect(appearance.look, preset.look);
      expect(appearance.presets.single.name, preset.name);
      expect(appearance.baseName, preset.name);
      expect(Look.current, same(before));

      await SettingsPreferences.saveLook(prefs, Look.defaults);
      await SettingsPreferences.savePresets(prefs, []);
      expect(prefs.containsKey('app_look'), isFalse);
      expect(prefs.containsKey('look_presets'), isFalse);
    },
  );

  test(
    'portable preferences validate types and leave local choices in place',
    () async {
      SharedPreferences.setMockInitialValues({
        'theme_mode': 'dark',
        'hidden_calendars': ['camera-calendar'],
        'auto_backup_folder': 'device-folder',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(SettingsPreferences.exportPortable(prefs), {'theme_mode': 'dark'});
      expect(
        () => SettingsPreferences.checkPortable({
          'hidden_screens': ['calendar', true],
        }),
        throwsFormatException,
      );
      expect(
        () => SettingsPreferences.checkPortable({'reminder_minutes': '540'}),
        throwsFormatException,
      );

      final checked = SettingsPreferences.checkPortable({
        'hidden_screens': ['calendar'],
        'reminder_minutes': 480,
        'show_completed': false,
        'auto_backup_folder': 'from-another-device',
      });
      await SettingsPreferences.restorePortable(prefs, checked);

      expect(SettingsPreferences.exportPortable(prefs), {
        'hidden_screens': ['calendar'],
        'reminder_minutes': 480,
        'show_completed': false,
      });
      expect(prefs.getStringList('hidden_calendars'), ['camera-calendar']);
      expect(prefs.getString('auto_backup_folder'), 'device-folder');
    },
  );

  test(
    'legacy migrations retire settings after colouring the oldest group',
    () async {
      SharedPreferences.setMockInitialValues({
        'default_task_style': 'green',
        'app_background': ['teal', '40'],
      });
      final prefs = await SharedPreferences.getInstance();
      final defaultGroup = (await db.getLists()).single;
      final work = await db.insertList(
        TaskList(
          name: 'Work',
          styleId: 'blue',
          createdAt: defaultGroup.createdAt + 1,
        ),
      );

      await SettingsMigrations.taskColourToGroup(prefs);
      await SettingsMigrations.retireBackground(prefs);
      await db.close();
      await SettingsMigrations.taskColourToGroup(prefs);

      final groups = await db.getLists();
      expect(groups.singleWhere((g) => g.id != work.id).styleId, 'green');
      expect(groups.singleWhere((g) => g.id == work.id).styleId, 'blue');
      expect(prefs.getKeys(), isEmpty);
    },
  );

  test(
    'journal recovery follows a failed operation and replays after reopen',
    () async {
      SharedPreferences.setMockInitialValues({
        'language': 'en',
        'hidden_calendars': ['device-calendar'],
      });
      final prefs = await SharedPreferences.getInstance();
      final snapshot = await db.dump();
      final waiting = Completer<void>();
      final started = Completer<void>();
      final restore = SettingsRestoreJournal.serialize(() async {
        await db.replaceAll(
          snapshot,
          portableSettings: jsonEncode({'language': 'fr'}),
        );
        await db.close();
        started.complete();
        await waiting.future;
        throw StateError('interrupted restore');
      });
      final failed = expectLater(restore, throwsStateError);

      await started.future;
      final recover = SettingsRestoreJournal.recover();
      try {
        expect(prefs.getString('language'), 'en');
      } finally {
        waiting.complete();
      }

      await failed;
      await recover;
      expect(prefs.getString('language'), 'fr');
      expect(prefs.getStringList('hidden_calendars'), ['device-calendar']);
      expect(await db.pendingBackupSettings(), isNull);
    },
  );
}
