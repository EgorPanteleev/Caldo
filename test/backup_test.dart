import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/services/backup.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:flutter/material.dart' show Brightness, Color, ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });
  tearDown(() => S.use('en'));

  Matcher problem(BackupProblem p) =>
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', p));

  test('a backup restores every group, task and tick as it was', () async {
    final provider = await seedProvider();
    await provider.toggleDone(await taskNamed('Ship'));
    final before = await AppDatabase.instance.dump();
    final text = (await Backup.take()).encode();

    // Everything changes after the backup was taken.
    await provider.remove((await taskNamed('Water')).id!);
    await provider.addList(provider.lists.first.copyWith(name: 'Stray'));

    final backup = Backup.decode(text);
    expect(backup.taskCount, 3);
    expect(backup.groupCount, 2);
    await backup.restore(SettingsProvider(), provider);

    expect(await AppDatabase.instance.dump(), before);
    expect((await AppDatabase.instance.getCompletions(0)).single.title, 'Ship');
    expect(provider.lists.map((l) => l.name).toSet(), {'Personal', 'Work'});
    expect(provider.undated.single.title, 'Someday idea');
  });

  test('the group on show is let go, since it may not exist', () async {
    final provider = await seedProvider();
    final text = (await Backup.take()).encode();
    final stray = await provider.addList(
      provider.lists.first.copyWith(name: 'Stray'),
    );
    provider.showGroup(stray.id);
    await Backup.decode(text).restore(SettingsProvider(), provider);
    expect(provider.group, isNull);
  });

  test('settings travel, the phone\'s calendars stay behind', () async {
    SharedPreferences.setMockInitialValues({
      'language': 'ru',
      'use_24_hour': true,
      'reminder_minutes': 480,
      'hidden_screens': ['board'],
      'hidden_calendars': ['7'],
      'show_device_events': true,
    });
    final settings = await SettingsProvider.exported();
    expect(settings, {
      'language': 'ru',
      'use_24_hour': true,
      'reminder_minutes': 480,
      'hidden_screens': ['board'],
    });

    // Restored onto a phone with settings of its own: what the backup has is
    // put back, and what it does not have goes back to its default.
    SharedPreferences.setMockInitialValues({
      'theme_mode': 'light',
      'hidden_calendars': ['3'],
    });
    final backup = Backup.decode(
      Backup(
        savedAt: DateTime(2026, 11, 8),
        schema: AppDatabase.backupSchema,
        tables: await AppDatabase.instance.dump(),
        settings: settings,
      ).encode(),
    );
    final provider = SettingsProvider();
    await backup.restore(provider, TaskProvider());
    expect(provider.languageInForce, 'ru');
    expect(S.current.code, 'ru');
    expect(provider.use24Hour, isTrue);
    expect(provider.reminderMinutes, 480);
    expect(provider.hiddenScreens, {AppScreen.board});
    expect(provider.themeMode, ThemeMode.dark);
    expect(provider.hiddenCalendars, {'3'});
  });

  test('surface colours survive reopening and backup', () async {
    addTearDown(() => Look.current = Look.defaults);
    final settings = SettingsProvider();
    await settings.load();
    const indigo = Color(0xFF26283A);
    final look = Look.defaults
        .withColour(Surface.ground, Brightness.dark, indigo)
        .withColour(Surface.bar, Brightness.light, const Color(0x80FFFFFF));
    await settings.update(look: look);
    await (await SharedPreferences.getInstance()).reload();
    final reopened = SettingsProvider();
    await reopened.load();
    expect(reopened.look, look);
    expect(reopened.look.colourOf(Surface.ground, Brightness.dark), indigo);
    expect(reopened.look.colourOf(Surface.ground, Brightness.light), isNull);
    // The ground's colour is the palette's, for its theme alone.
    expect(
      AppTheme.dark(
        AppAccent.presets.first,
        look: look,
      ).scaffoldBackgroundColor,
      indigo,
    );
    expect(
      AppTheme.light(
        AppAccent.presets.first,
        look: look,
      ).scaffoldBackgroundColor,
      AppPalette.light.bg,
    );

    final backup = Backup.decode((await Backup.take()).encode());
    SharedPreferences.setMockInitialValues({});
    final restored = SettingsProvider();
    await backup.restore(restored, TaskProvider());
    expect(restored.look, look);
  });

  test(
    'the preset to go back to survives upgrade, backup and restore',
    () async {
      addTearDown(() => Look.current = Look.defaults);
      final round = Look.defaults.copyWith(corners: 24);
      final preset = LookPreset(
        name: 'Round',
        themeMode: ThemeMode.dark,
        accent: AppAccent.presets.first,
        look: round,
      );
      // Drawn as Round by a version that kept no preset to go back to.
      SharedPreferences.setMockInitialValues({
        'app_look': round.toStorage(),
        'look_presets': LookPreset.toStorage([preset]),
      });
      final settings = SettingsProvider();
      await settings.load();
      expect(settings.presetInForce?.name, 'Round');
      // Changed without Round put in force again, it is still the one.
      await settings.update(look: round.copyWith(corners: 6));
      expect(settings.presetInForce, isNull);
      expect(settings.baseLook, round);
      await (await SharedPreferences.getInstance()).reload();
      final reopened = SettingsProvider();
      await reopened.load();
      expect(reopened.basePreset?.name, 'Round');
      // Another setting changed leaves it be.
      await reopened.update(weekStartsMonday: false);
      expect(reopened.basePreset?.name, 'Round');

      // Carried by a backup to a phone that never had it.
      final backup = Backup.decode((await Backup.take()).encode());
      SharedPreferences.setMockInitialValues({});
      final restored = SettingsProvider();
      await backup.restore(restored, TaskProvider());
      expect(restored.look.corners, 6);
      expect(restored.basePreset?.name, 'Round');
      await restored.update(look: restored.look.resetTo(restored.baseLook));
      expect(restored.look, round);

      // A backup without one takes away the one kept here.
      SharedPreferences.setMockInitialValues({
        'look_presets': LookPreset.toStorage([preset]),
        'look_preset_base': 'Round',
      });
      final other = SettingsProvider();
      await other.load();
      await other.restore({
        'look_presets': LookPreset.toStorage([preset]),
      });
      expect(other.basePreset, isNull);
      expect(
        (await SharedPreferences.getInstance()).containsKey('look_preset_base'),
        isFalse,
      );
    },
  );

  test('a background kept from before is let go, its grain with it', () async {
    addTearDown(() => Look.current = Look.defaults);
    SharedPreferences.setMockInitialValues({
      'app_background': ['teal', '40'],
    });
    final settings = SettingsProvider();
    await settings.load();
    expect(settings.look.effectsOf(Surface.ground), isEmpty);
    // The background is gone, its tint and grain with it.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('app_background'), isFalse);
    await settings.update(look: Look.defaults);
    final reopened = SettingsProvider();
    await reopened.load();
    expect(reopened.look, Look.defaults);
  });

  test('the look survives reopening and backup', () async {
    addTearDown(() => Look.current = Look.defaults);
    final settings = SettingsProvider();
    await settings.load();
    expect(settings.look, Look.defaults);

    final look = const Look(corners: 6, cardInk: 1.5).withEffects(Surface.bar, [
      Effect(EffectKind.luminosity, {'contrast': 1.4}),
      Effect(EffectKind.blur, {'radius': 4.0}),
    ]);
    await settings.update(look: look);
    expect(Look.current, look);
    await (await SharedPreferences.getInstance()).reload();
    Look.current = Look.defaults;
    final reopened = SettingsProvider();
    await reopened.load();
    expect(reopened.look, look);
    expect(Look.current, look);

    final backup = Backup.decode((await Backup.take()).encode());
    SharedPreferences.setMockInitialValues({});
    final restored = SettingsProvider();
    await backup.restore(restored, TaskProvider());
    expect(restored.look, look);

    await restored.restore({});
    expect(restored.look, Look.defaults);
    expect(Look.fromStorage('not json'), Look.defaults);
    // The one blur kept before each glass had its own effects.
    final old = Look.fromStorage('{"blur": 34}');
    expect(old.effectsOf(Surface.head).first.number('radius'), 34);
    expect(old.effectsOf(Surface.field).first.number('radius'), 24);
    final unblurred = Look.fromStorage('{"blur": 0}');
    // Still a glass, it reads what is under it unblurred.
    expect(unblurred.effectsOf(Surface.bar), [
      Effect(EffectKind.blur, {'radius': 0.0}),
    ]);
    expect(Effects.stages(unblurred.effectsOf(Surface.bar), ratio: 2), isEmpty);
    expect(unblurred.colourOf(Surface.bar, Brightness.dark), isNull);
  });

  test(
    'an older backup leaves the columns it lacks to their defaults',
    () async {
      final text = jsonEncode({
        'app': 'caldo',
        'format': 1,
        'schema': 5,
        'savedAt': DateTime(2026, 1, 1).millisecondsSinceEpoch,
        'tables': {
          'lists': [
            {'id': 1, 'name': 'Home', 'style_id': 'green', 'created_at': 1},
          ],
          'tasks': [
            // No completions table, no started_at, and a column nothing
            // knows any more.
            {'id': 4, 'list_id': 1, 'title': 'Old', 'created_at': 1, 'gone': 1},
          ],
        },
      });
      await Backup.decode(text).restore(SettingsProvider(), TaskProvider());
      final task = await taskNamed('Old');
      expect(task.id, 4);
      expect(task.startedAt, isNull);
      expect(task.subtasks, isEmpty);
      expect(await AppDatabase.instance.getCompletions(0), isEmpty);
    },
  );

  test('a restore that fails halfway leaves what was there', () async {
    final provider = await seedProvider();
    final backup = Backup(
      savedAt: DateTime.now(),
      schema: AppDatabase.backupSchema,
      tables: {
        'lists': [
          {'id': 1, 'name': 'Home', 'style_id': 'green', 'created_at': 1},
        ],
        'tasks': [
          {'id': 1, 'list_id': 1, 'created_at': 1}, // no title
        ],
      },
      settings: const {},
    );
    // Said as a file that is not a backup, not left to escape as the
    // database's own error.
    await expectLater(
      backup.restore(SettingsProvider(), provider),
      problem(BackupProblem.notCaldo),
    );
    expect((await allTasks()).map((t) => t.title).toSet(), {
      'Ship',
      'Water',
      'Someday idea',
    });
  });

  test('a file that is not a backup is turned down, and says why', () {
    expect(() => Backup.decode('not json'), problem(BackupProblem.notCaldo));
    expect(() => Backup.decode('[]'), problem(BackupProblem.notCaldo));
    expect(() => Backup.decode(''), problem(BackupProblem.notCaldo));
    final good = {
      'app': 'caldo',
      'format': 1,
      'schema': AppDatabase.backupSchema,
      'savedAt': 0,
      'tables': {
        'lists': [
          {'id': 1, 'name': 'Home', 'created_at': 1},
        ],
      },
    };
    expect(Backup.decode(jsonEncode(good)).groupCount, 1);
    expect(
      () => Backup.decode(jsonEncode({...good, 'app': 'dicty'})),
      problem(BackupProblem.notCaldo),
    );
    expect(
      () => Backup.decode(
        jsonEncode({
          ...good,
          'tables': {'lists': []},
        }),
      ),
      problem(BackupProblem.notCaldo),
    );
    expect(
      () => Backup.decode(
        jsonEncode({...good, 'schema': AppDatabase.backupSchema + 1}),
      ),
      problem(BackupProblem.newer),
    );
    // A settings or format of the wrong kind is a file not of ours, not a
    // crash.
    expect(
      () => Backup.decode(jsonEncode({...good, 'settings': []})),
      problem(BackupProblem.notCaldo),
    );
    expect(
      () => Backup.decode(jsonEncode({...good, 'format': '1'})),
      problem(BackupProblem.notCaldo),
    );
  });

  test('a daily backup is due on each new day, a weekly one a week on', () {
    final evening = DateTime(2026, 11, 13, 23, 50);
    expect(Backup.due(1, null, evening), isTrue);
    expect(Backup.due(0, null, evening), isFalse);
    // Ten minutes later is the next day: due, though not 24 hours on.
    expect(Backup.due(1, evening, DateTime(2026, 11, 14, 0, 0)), isTrue);
    expect(Backup.due(1, evening, DateTime(2026, 11, 13, 23, 59)), isFalse);
    expect(Backup.due(7, evening, DateTime(2026, 11, 19, 23, 59)), isFalse);
    expect(Backup.due(7, evening, DateTime(2026, 11, 20, 0, 1)), isTrue);
    // Across the clocks going back, a day is still a day.
    expect(
      Backup.due(1, DateTime(2026, 10, 24, 22), DateTime(2026, 10, 25, 0, 30)),
      isTrue,
    );
  });

  test('nothing is backed up on its own until a folder is chosen', () async {
    final settings = SettingsProvider();
    await settings.setAutoBackup(1);
    // With no folder there is nothing to write into, and the channel —
    // which nothing answers in a test — is never asked.
    await Backup.autoIfDue(settings, now: true);
    expect(settings.lastBackup, isNull);
    expect(settings.autoBackupFailed, isFalse);
  });

  test('the automatic backup stays with the phone, not the file', () async {
    final settings = SettingsProvider();
    await settings.setAutoBackup(7);
    await settings.setBackupFolder('content://tree/x', 'Caldo');
    final exported = await SettingsProvider.exported();
    expect(exported.keys.where((k) => k.contains('auto_backup')), isEmpty);
  });
}
