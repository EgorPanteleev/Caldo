import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/settings/settings_migrations.dart';
import 'package:caldo/settings/settings_preferences.dart';
import 'package:caldo/settings/settings_restore_journal.dart';
import 'package:caldo/theme/effect_settings.dart' show Surface;
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:flutter/material.dart' show Brightness, Color, ThemeMode;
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
          .singleWhere((preset) => preset.name == 'Midnight Glass')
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
      expect(appearance.base, (name: preset.name, builtIn: null));
      expect(Look.current, same(before));

      await SettingsPreferences.saveLook(prefs, Look.defaults);
      await SettingsPreferences.savePresets(prefs, []);
      expect(prefs.containsKey('app_look'), isFalse);
      expect(prefs.containsKey('look_presets'), isFalse);
    },
  );

  test(
    'saved and built-in presets with the same name keep separate bases',
    () async {
      addTearDown(() => Look.current = Look.defaults);
      final forest = LookPreset.builtIn.singleWhere((p) => p.name == 'Forest');
      final saved = LookPreset.builtIn
          .singleWhere((p) => p.name == 'Midnight Glass')
          .named(forest.name);
      SharedPreferences.setMockInitialValues({
        'look_presets': LookPreset.toStorage([saved]),
        'look_preset_base': saved.name,
        'theme_mode': saved.themeMode.name,
        'accent_id': saved.accent.id,
        'app_look': saved.look.toStorage(),
      });

      Future<SettingsProvider> reopen() async {
        await (await SharedPreferences.getInstance()).reload();
        final settings = SettingsProvider();
        addTearDown(settings.dispose);
        await settings.load();
        return settings;
      }

      final settings = await reopen();
      expect(settings.presetInForce, same(settings.presets.single));
      expect(settings.baseLook, saved.look);

      await settings.applyPreset(forest);
      expect(settings.presetInForce, same(forest));
      expect(settings.baseLook, forest.look);
      await settings.update(look: forest.look.copyWith(corners: 21));

      final reopened = await reopen();
      expect(reopened.basePreset, same(forest));
      expect(reopened.presetInForce, isNull);
      expect(reopened.presets.single.look, saved.look);
      final backup = await SettingsProvider.exported();

      await reopened.renamePreset(reopened.presets.single, 'My Forest');
      expect(reopened.basePreset, same(forest));
      await reopened.deletePreset(reopened.presets.single);
      expect(reopened.basePreset, same(forest));

      SharedPreferences.setMockInitialValues({});
      final restored = await reopen();
      await restored.restore(SettingsProvider.checkBackupSettings(backup));
      expect(restored.basePreset, same(forest));
      await restored.update(look: restored.look.resetTo(restored.baseLook));
      expect(restored.presetInForce, same(forest));

      await restored.applyPreset(restored.presets.single);
      final reopenedSaved = await reopen();
      expect(reopenedSaved.presetInForce, same(reopenedSaved.presets.single));
      expect(reopenedSaved.baseLook, saved.look);
      await reopenedSaved.update(look: saved.look.copyWith(corners: 27));
      await reopenedSaved.deletePreset(reopenedSaved.presets.single);
      expect((await reopen()).basePreset, isNull);
    },
  );

  String previousLook(Look look) =>
      jsonEncode({...jsonDecode(look.toStorage()) as Map, 'v': 11});

  test('untouched built-ins pick up their reply circles on load', () async {
    addTearDown(() => Look.current = Look.defaults);
    for (final preset in LookPreset.builtIn) {
      final brightness = preset.themeMode == ThemeMode.light
          ? Brightness.light
          : Brightness.dark;
      final old = preset.look.withColour(Surface.replyCircle, brightness, null);
      SharedPreferences.setMockInitialValues({
        'look_preset_base_selection': ['built-in', preset.name],
        'theme_mode': preset.themeMode.name,
        'accent_id': preset.accent.id,
        'app_look': previousLook(old),
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.presetInForce, same(preset), reason: preset.name);
      final prefs = await SharedPreferences.getInstance();
      expect(SettingsPreferences.appearance(prefs).look, preset.look);
    }
  });

  test(
    'the original reply palette upgrades once and later picks stay',
    () async {
      addTearDown(() => Look.current = Look.defaults);
      const first = {
        'Dark': 0xFF655CD6,
        'Light': 0xFF7442AE,
        'Midnight Glass': 0xFFACDAFF,
        'Daylight Glass': 0xFF2A5FAE,
        'Graphite': 0xFFCDD1DB,
        'Forest': 0xFFA4E8BC,
        'Cocoa': 0xFFFFCF96,
        'Rose Paper': 0xFFB43A6D,
        'Dark Frost': 0xFFD6D9FF,
      };
      for (final entry in first.entries) {
        final preset = LookPreset.builtIn.singleWhere(
          (p) => p.name == entry.key,
        );
        final brightness = preset.themeMode == ThemeMode.light
            ? Brightness.light
            : Brightness.dark;
        final old = preset.look.withColour(
          Surface.replyCircle,
          brightness,
          Color(entry.value),
        );
        SharedPreferences.setMockInitialValues({
          'look_preset_base_selection': ['built-in', preset.name],
          'theme_mode': preset.themeMode.name,
          'accent_id': preset.accent.id,
          'app_look': previousLook(old),
        });
        final settings = SettingsProvider();
        addTearDown(settings.dispose);
        await settings.load();
        expect(settings.presetInForce, same(preset), reason: preset.name);
        expect(settings.look, isNot(old));
        await settings.update(look: old);
        await settings.load();
        expect(settings.look, old, reason: preset.name);
      }
    },
  );

  test('only untouched built-in Dark drops Frost on upgrade', () async {
    addTearDown(() => Look.current = Look.defaults);
    final dark = LookPreset.builtIn.singleWhere((p) => p.name == 'Dark');
    final frost = LookPreset.darkFrost;
    final old = LookPreset(
      name: 'Dark',
      themeMode: frost.themeMode,
      accent: frost.accent,
      look: frost.look.withColour(Surface.replyCircle, Brightness.dark, null),
    );
    final edited = old.look.copyWith(corners: 23);
    final custom = dark.look.withColour(
      Surface.replyCircle,
      Brightness.dark,
      const Color(0xFF123456),
    );
    for (final (source, before, after) in [
      ('built-in', old.look, dark.look),
      ('built-in', edited, edited),
      ('built-in', custom, custom),
      ('saved', old.look, old.look),
    ]) {
      SharedPreferences.setMockInitialValues({
        'look_presets': LookPreset.toStorage([old]),
        'look_preset_base_selection': [source, 'Dark'],
        'theme_mode': 'dark',
        'accent_id': old.accent.id,
        'app_look': previousLook(before),
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.look, after);
      expect(settings.presets.single.look, old.look);
      final prefs = await SharedPreferences.getInstance();
      expect(SettingsPreferences.appearance(prefs).look, after);
      await settings.applyPreset(LookPreset.darkFrost);
      await settings.load();
      expect(settings.presetInForce, same(LookPreset.darkFrost));
    }
  });

  test(
    'legacy built-in base stays selected when a saved name is imported',
    () async {
      addTearDown(() => Look.current = Look.defaults);
      final dark = LookPreset.builtIn.singleWhere((p) => p.name == 'Dark');
      final shadow = dark.named('Dark');
      SharedPreferences.setMockInitialValues({
        'look_preset_base': dark.name,
        'theme_mode': dark.themeMode.name,
        'accent_id': dark.accent.id,
        'app_look': dark.look.copyWith(corners: 23).toStorage(),
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.basePreset, same(dark));
      await settings.addPresets([shadow]);
      expect(settings.basePreset, same(dark));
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
