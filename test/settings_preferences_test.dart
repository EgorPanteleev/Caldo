import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/settings/settings_migrations.dart';
import 'package:caldo/settings/settings_preferences.dart';
import 'package:caldo/settings/settings_restore_journal.dart';
import 'package:caldo/theme/app_theme.dart';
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
      final ember = LookPreset.builtIn.singleWhere(
        (p) => p.name == 'Ember Glass',
      );
      final saved = LookPreset.builtIn
          .singleWhere((p) => p.name == 'Midnight Glass')
          .named(ember.name);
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

      await settings.applyPreset(ember);
      expect(settings.presetInForce, same(ember));
      expect(settings.baseLook, ember.look);
      await settings.update(look: ember.look.copyWith(corners: 21));

      final reopened = await reopen();
      expect(reopened.basePreset, same(ember));
      expect(reopened.presetInForce, isNull);
      expect(reopened.presets.single.look, saved.look);
      final backup = await SettingsProvider.exported();

      await reopened.renamePreset(reopened.presets.single, 'My Ember');
      expect(reopened.basePreset, same(ember));
      await reopened.deletePreset(reopened.presets.single);
      expect(reopened.basePreset, same(ember));

      SharedPreferences.setMockInitialValues({});
      final restored = await reopen();
      await restored.restore(SettingsProvider.checkBackupSettings(backup));
      expect(restored.basePreset, same(ember));
      await restored.update(look: restored.look.resetTo(restored.baseLook));
      expect(restored.presetInForce, same(ember));

      await restored.applyPreset(restored.presets.single);
      final reopenedSaved = await reopen();
      expect(reopenedSaved.presetInForce, same(reopenedSaved.presets.single));
      expect(reopenedSaved.baseLook, saved.look);
      await reopenedSaved.update(look: saved.look.copyWith(corners: 27));
      await reopenedSaved.deletePreset(reopenedSaved.presets.single);
      expect((await reopen()).basePreset, isNull);
    },
  );

  test('a retired start tab cannot leave all current screens hidden', () async {
    addTearDown(() => Look.current = Look.defaults);
    for (final (hidden, first) in [
      (['agents'], AppScreen.schedule),
      (['schedule', 'agents'], AppScreen.calendar),
      (['schedule', 'calendar', 'board', 'done', 'vault'], AppScreen.schedule),
    ]) {
      SharedPreferences.setMockInitialValues({
        'start_screen': 'agents',
        'hidden_screens': hidden,
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.startScreen, first);
      expect(settings.hiddenScreens, isNot(contains(first)));
      expect(
        AppScreen.values.map((tab) => tab.name),
        isNot(contains('agents')),
      );
    }
  });

  String previousLook(Look look, int version) =>
      jsonEncode({...jsonDecode(look.toStorage()) as Map, 'v': version});

  test('only untouched built-in Dark drops Frost on upgrade', () async {
    addTearDown(() => Look.current = Look.defaults);
    final dark = LookPreset.builtIn.singleWhere((p) => p.name == 'Dark');
    final frost = LookPreset.darkFrost;
    final old = LookPreset(
      name: 'Dark',
      themeMode: frost.themeMode,
      accent: frost.accent,
      look: frost.look,
    );
    final edited = old.look.copyWith(corners: 23);
    final custom = dark.look.withColour(
      Surface.islands,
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
        'app_look': previousLook(before, 11),
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.look, after);
      expect(settings.presets.single.look, old.look);
      final prefs = await SharedPreferences.getInstance();
      expect(SettingsPreferences.appearance(prefs).look, after);
    }
  });

  test(
    'only unchanged built-in Dark and Graphite follow the new palettes',
    () async {
      addTearDown(() => Look.current = Look.defaults);
      const oldDark = Look(
        showTabBarOutline: false,
        colours: {'dark.islands': 0x8C2C2C31},
      );
      for (final (name, old) in [
        ('Dark', oldDark),
        ('Graphite', SettingsMigrations.graphiteV12),
      ]) {
        final current = LookPreset.builtIn.singleWhere((p) => p.name == name);
        final saved = LookPreset(
          name: name,
          themeMode: ThemeMode.dark,
          accent: AppAccent.byId('violet'),
          look: old,
        );
        for (final (source, version, accent, look, upgrade) in [
          ('built-in', 12, 'violet', old, true),
          ('built-in', 12, 'violet', old.copyWith(corners: 23), false),
          ('built-in', 12, 'teal', old, false),
          ('built-in', 13, 'violet', old, false),
          ('saved', 12, 'violet', old, false),
        ]) {
          SharedPreferences.setMockInitialValues({
            'look_presets': LookPreset.toStorage([saved]),
            'look_preset_base_selection': [source, name],
            'theme_mode': 'dark',
            'accent_id': accent,
            'app_look': previousLook(look, version),
          });
          final settings = SettingsProvider();
          addTearDown(settings.dispose);
          await settings.load();
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          final stored = SettingsPreferences.appearance(prefs);
          expect(stored.look, upgrade ? current.look : look);
          expect(stored.accent.id, upgrade ? current.accent.id : accent);
          expect(stored.presets.single.look, old);
          expect(settings.look, stored.look);
          expect(settings.accent.id, stored.accent.id);
          expect(settings.presetInForce == current, upgrade);
        }
      }
    },
  );

  test('a retired preset keeps its appearance and any saved copy', () async {
    addTearDown(() => Look.current = Look.defaults);
    final frost = LookPreset.darkFrost;
    final saved = frost.named('My Frost');
    for (final keepCopy in [false, true]) {
      SharedPreferences.setMockInitialValues({
        'look_preset_base_selection': ['built-in', frost.name],
        'theme_mode': frost.themeMode.name,
        'accent_id': frost.accent.id,
        'app_look': previousLook(frost.look, 12),
        if (keepCopy) 'look_presets': LookPreset.toStorage([saved]),
      });
      final settings = SettingsProvider();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.look, frost.look);
      expect(settings.presetInForce?.name, keepCopy ? saved.name : null);
      expect(settings.presets.map((p) => p.name), [if (keepCopy) saved.name]);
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
