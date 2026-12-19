import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Locale, ThemeMode, TimeOfDay;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/holidays.dart';
import '../db/database.dart';
import '../l10n/strings.dart';
import '../models/task_list.dart';
import '../services/desktop.dart';
import '../services/reminders.dart';
import '../services/today_widget.dart';
import '../theme/app_theme.dart';
import '../theme/look.dart';
import '../theme/look_preset.dart';
import '../utils/dates.dart';

/// The screens the menu leads to, Settings aside: it is always there, being
/// the way back to the others.
enum AppScreen { schedule, calendar, board, done, vault, agents }

/// Holds user-configurable settings: the screen the app opens on and which
/// screens are in the menu, its theme mode and accent, which day the
/// calendar week starts on, whether completed tasks stay visible, and when a
/// task is allowed to interrupt.
class SettingsProvider extends ChangeNotifier {
  static const _kStartScreen = 'start_screen';
  static const _kHiddenScreens = 'hidden_screens';
  static const _kThemeMode = 'theme_mode';
  static const _kAccent = 'accent_id';

  /// The ground's tint, before each surface had a colour of its own.
  /// Only removed.
  static const _kBackground = 'app_background';
  static const _kLook = 'app_look';
  static const _kLookPresets = 'look_presets';
  static const _kLookBase = 'look_preset_base';
  static const _kWeekStart = 'week_starts_monday';
  static const _kShowCompleted = 'show_completed';
  static const _kHolidayCountry = 'holiday_country';
  static const _kShowHolidays = 'show_holidays';

  /// The colour new tasks used to start in, which a setting chose before
  /// tasks had groups. Read once, to colour the default group.
  static const _kDefaultStyle = 'default_task_style';
  static const _kReminders = 'reminders_enabled';
  static const _kReminderAt = 'reminder_minutes';
  static const _kReminderLead = 'reminder_lead';
  static const _kFullScreen = 'full_screen_reminders';
  static const _kClock = 'use_24_hour';
  static const _kDeviceEvents = 'show_device_events';
  static const _kHiddenCalendars = 'hidden_calendars';
  static const _kLanguage = 'language';
  static const _kLastBackup = 'last_backup';
  static const _kAutoBackup = 'auto_backup_days';
  static const _kBackupFolder = 'auto_backup_folder';
  static const _kBackupFolderName = 'auto_backup_folder_name';
  static const _kLastAutoBackup = 'last_auto_backup';
  static const _kAutoBackupFailed = 'auto_backup_failed';
  static const _kDayAsHours = 'day_as_hours';
  static const _kCustomColours = 'custom_colours';

  /// The settings a backup carries. The phone's own calendars are left
  /// behind: their ids belong to the phone, and showing them needs a
  /// permission that a new phone has not been given. So is the automatic
  /// backup, for the same reason: its folder is one this phone was let
  /// write into.
  static const _portable = {
    _kStartScreen: String,
    _kHiddenScreens: List,
    _kThemeMode: String,
    _kAccent: String,
    _kLook: String,
    _kLookPresets: String,
    _kLookBase: String,
    _kWeekStart: bool,
    _kShowCompleted: bool,
    _kHolidayCountry: String,
    _kShowHolidays: bool,
    _kReminders: bool,
    _kReminderAt: int,
    _kReminderLead: int,
    _kFullScreen: bool,
    _kClock: bool,
    _kLanguage: String,
    _kDayAsHours: bool,
    _kCustomColours: List,
  };

  /// The screen the app opens on. Schedule out of the box: it is the one
  /// that answers "what now", which is what opening a to-do list is usually
  /// for.
  AppScreen _startScreen = AppScreen.schedule;

  /// The screens left out of the menu. Never all four: a menu of Settings
  /// alone would be an app with nothing in it.
  Set<AppScreen> _hiddenScreens = const {};

  /// The app defaults to dark mode.
  ThemeMode _themeMode = ThemeMode.dark;

  /// The active accent colour (defaults to violet).
  AppAccent _accent = AppAccent.presets.first;
  Look _look = Look.defaults;

  /// The appearances kept under a name, in the order they were saved.
  List<LookPreset> _presets = const [];

  /// The name of the preset last put in force or saved, changed since or
  /// not.
  String? _baseName;

  /// Whether calendar weeks start on Monday (false = Sunday).
  bool _weekStartsMonday = true;

  /// Whether completed tasks stay listed under the open ones.
  bool _showCompleted = true;

  /// Whether public holidays are marked on the calendar.
  bool _showHolidays = true;

  /// The country whose holidays are shown, or null to follow the device.
  String? _holidayCountry;

  /// Whether events from the phone's own calendars are shown. Off until
  /// asked for, since it needs a permission and most of what a to-do list is
  /// for does not.
  bool _showDeviceEvents = false;

  /// The phone's calendars whose events are left out, by id. Left out rather
  /// than let in, so a calendar added later shows up without being asked.
  Set<String> _hiddenCalendars = const {};

  /// Whether a dated task puts up a notification when it comes due.
  bool _reminders = true;

  /// Minutes past midnight an all-day task is announced at. A timed task is
  /// announced at its own time; one with no time still has to be said at some
  /// point in the day, and nine in the morning is the least of the evils.
  int _reminderMinutes = 9 * 60;

  /// Minutes ahead of its time a timed task is announced, unless it says
  /// otherwise. At the time out of the box, which is what it always was.
  int _reminderLead = 0;

  /// Whether a reminder takes the whole screen while the phone is locked,
  /// the way an alarm does. On out of the box: it was asked for.
  bool _fullScreen = true;

  /// The leads offered, here and on the task form.
  static const leads = [0, 5, 10, 15, 30, 60];

  /// The leads of whole days the task form offers on top of [leads] — the
  /// only ones an all-day task can take. A birthday or a deadline wants
  /// warning days ahead, not the day before alone.
  static const dayLeads = [
    Duration.minutesPerDay,
    2 * Duration.minutesPerDay,
    3 * Duration.minutesPerDay,
    7 * Duration.minutesPerDay,
    14 * Duration.minutesPerDay,
  ];

  /// Whether times are written on a 24-hour clock, or null for as the phone
  /// does until a choice is made here.
  bool? _use24Hour;

  /// The language chosen here, or null for the phone's.
  String? _language;

  /// When a backup was last saved, or null if one never has been.
  DateTime? _lastBackup;

  /// Every how many days a backup is saved into [backupFolder] on its own,
  /// or 0 for never. Off out of the box: it needs a folder chosen first.
  int _autoBackup = 0;

  /// The folder the automatic backups go into, as Android names it, and as
  /// it is shown.
  String? _backupFolder;
  String? _backupFolderName;

  /// The last automatic backup could not be written — the folder was
  /// deleted, or Caldo's hold on it was taken away.
  bool _autoBackupFailed = false;

  /// Whether the calendar's day panel shows the day as hours rather than as
  /// a list. Kept, since which one is wanted is a habit, not a moment.
  bool _dayAsHours = false;

  /// The colours last made on the custom sheet, latest first, wherever it
  /// was opened from: offered beside the palette so one can be given to the
  /// next task as well, and on the sheet itself to start from.
  List<String> _customColours = const [];

  /// A row of swatches' worth: the selector's last row shows as many as
  /// fit beside the group's colour and the plus, the sheet all of them.
  static const _mostCustomColours = 8;

  /// Whether times are written on a 24-hour clock: the choice made here, or
  /// the phone's own until there is one.
  bool get use24Hour =>
      _use24Hour ?? PlatformDispatcher.instance.alwaysUse24HourFormat;

  String? get language => _language;

  /// The language to hand `MaterialApp`, or null to let it follow the phone.
  Locale? get locale => _language == null ? null : Locale(_language!);

  /// The language actually in force: the one chosen, or the phone's when
  /// there is a translation for it, or English.
  String get languageInForce => _language ?? phoneLanguage;

  static String get phoneLanguage {
    final phone = PlatformDispatcher.instance.locale.languageCode;
    return S.supports(phone) ? phone : 'en';
  }

  /// The screen the app opens on: the one chosen, unless it has been taken
  /// out of the menu since, and then the first one still in it. The choice
  /// is kept, so putting the screen back puts it back as the start too.
  AppScreen get startScreen => _opensOn(_startScreen, _hiddenScreens);
  Set<AppScreen> get hiddenScreens => _hiddenScreens;

  /// The screens in the menu, in its order.
  List<AppScreen> get shownScreens => [
    for (final screen in AppScreen.values)
      if (!_hiddenScreens.contains(screen)) screen,
  ];

  static AppScreen _opensOn(AppScreen chosen, Set<AppScreen> hidden) =>
      hidden.contains(chosen)
      ? AppScreen.values.firstWhere(
          (s) => !hidden.contains(s),
          orElse: () => chosen,
        )
      : chosen;
  ThemeMode get themeMode => _themeMode;
  AppAccent get accent => _accent;

  /// How each surface is coloured and drawn (Settings › Appearance ›
  /// Surfaces).
  Look get look => _look;

  /// The look being tried while a slider moves, else null.
  ///
  /// Only the Surfaces pages draw it — through [shownLook] — and nothing
  /// else hears of it: put in force for the whole app, every slider step
  /// built the app's theme and every screen under the page again, and the
  /// slider could hardly be dragged. It reaches the app when let go
  /// ([update]).
  final tried = ValueNotifier<Look?>(null);

  /// The look as the Surfaces pages draw it: the one tried, else the one
  /// kept.
  Look get shownLook => tried.value ?? _look;

  /// Puts [look] on the Surfaces pages without keeping it, while a slider
  /// is moved; [update] with it keeps it. Effects and glass colours are
  /// read from [Look.current] by what draws them, so the preview shows it.
  void tryLook(Look look) {
    if (look == shownLook) return;
    Look.current = look;
    tried.value = look;
  }

  List<LookPreset> get presets => _presets;

  /// The presets kept, then those the app comes with
  /// ([LookPreset.builtIn]): one kept under a built-in's name comes first.
  Iterable<LookPreset> get _allPresets =>
      _presets.followedBy(LookPreset.builtIn);

  /// The preset the app is drawn as, if any.
  LookPreset? get presetInForce => _allPresets
      .where((p) => p.matches(_themeMode, _accent, _look))
      .firstOrNull;

  /// The preset Appearance's ways back go back to: the one the app is
  /// drawn as, else the one last put in force or saved, however changed
  /// since. None goes back to as built.
  LookPreset? get basePreset =>
      presetInForce ??
      _allPresets.where((p) => p.name == _baseName).firstOrNull;

  /// The look a way back in Appearance puts back: [basePreset]'s, else as
  /// built.
  Look get baseLook => basePreset?.look ?? Look.defaults;

  /// Keeps the theme, accent and look in force as [name], in the place of
  /// a preset already of that name.
  Future<void> savePreset(String name) async {
    final preset = LookPreset(
      name: name.trim(),
      themeMode: _themeMode,
      accent: _accent,
      look: _look,
    );
    final at = _presets.indexWhere((p) => p.name == preset.name);
    await _keepBase(preset.name);
    await _keepPresets(
      at < 0 ? [..._presets, preset] : ([..._presets]..[at] = preset),
    );
  }

  /// Keeps [presets] handed on from elsewhere ([LookPreset.fromText]), each
  /// in the place of one already of its name.
  Future<void> addPresets(List<LookPreset> presets) async {
    final kept = [..._presets];
    for (final preset in presets) {
      final at = kept.indexWhere((p) => p.name == preset.name);
      if (at < 0) {
        kept.add(preset);
      } else {
        kept[at] = preset;
      }
    }
    await _keepPresets(kept);
  }

  /// Puts [preset]'s theme, accent and look in force.
  Future<void> applyPreset(LookPreset preset) async {
    // After: [update] holds the one in force before it.
    await update(
      themeMode: preset.themeMode,
      accent: preset.accent,
      look: preset.look,
    );
    await _keepBase(preset.name);
  }

  /// Names [preset] [name]; one already of that name gives way to it.
  Future<void> renamePreset(LookPreset preset, String name) async {
    name = name.trim();
    if (name.isEmpty || name == preset.name) return;
    if (_baseName == preset.name) {
      await _keepBase(name);
    } else if (_baseName == name) {
      // The one of that name gives way, and with it the way back to it.
      await _keepBase(null);
    }
    await _keepPresets([
      for (final p in _presets)
        if (p.name == preset.name) p.named(name) else if (p.name != name) p,
    ]);
  }

  Future<void> deletePreset(LookPreset preset) async {
    if (_baseName == preset.name) await _keepBase(null);
    await _keepPresets([..._presets.where((p) => p.name != preset.name)]);
  }

  /// Takes the preset the app is drawn as for the one to go back to,
  /// before anything changes it: one put in force before this was kept
  /// ([_kLookBase]) is known only while it still matches.
  Future<void> _holdBase() async {
    if (presetInForce case final preset? when preset.name != _baseName) {
      await _keepBase(preset.name);
    }
  }

  Future<void> _keepBase(String? name) async {
    _baseName = name;
    final prefs = await SharedPreferences.getInstance();
    name == null
        ? await prefs.remove(_kLookBase)
        : await prefs.setString(_kLookBase, name);
  }

  Future<void> _keepPresets(List<LookPreset> presets) async {
    _presets = presets;
    final prefs = await SharedPreferences.getInstance();
    presets.isEmpty
        ? await prefs.remove(_kLookPresets)
        : await prefs.setString(_kLookPresets, LookPreset.toStorage(presets));
    notifyListeners();
  }

  bool get weekStartsMonday => _weekStartsMonday;
  bool get showCompleted => _showCompleted;
  bool get showHolidays => _showHolidays;
  String? get holidayCountry => _holidayCountry;
  bool get showDeviceEvents => _showDeviceEvents;
  Set<String> get hiddenCalendars => _hiddenCalendars;
  bool get reminders => _reminders;
  int get reminderMinutes => _reminderMinutes;
  int get reminderLead => _reminderLead;
  bool get fullScreenReminders => _fullScreen;
  DateTime? get lastBackup => _lastBackup;
  int get autoBackup => _autoBackup;
  String? get backupFolder => _backupFolder;
  String? get backupFolderName => _backupFolderName;
  bool get autoBackupFailed => _autoBackupFailed;
  bool get dayAsHours => _dayAsHours;
  List<String> get customColours => _customColours;

  /// Whether the stored settings have been read yet. Until they have, every
  /// one of them is its default, which is not what the user chose.
  bool get loaded => _loaded;
  bool _loaded = false;

  /// The hour all-day reminders land on, as the pickers want it.
  TimeOfDay get reminderTime =>
      TimeOfDay(hour: _reminderMinutes ~/ 60, minute: _reminderMinutes % 60);

  /// The country the calendar actually marks holidays for: the chosen one,
  /// the device's when none is chosen, and none at all when they are off.
  String? get effectiveHolidayCountry =>
      _showHolidays ? (_holidayCountry ?? Holidays.detectCountry()) : null;

  /// The stored choice on its own, read before the first frame.
  ///
  /// [load] cannot be waited for: it ends by asking Android about
  /// notifications, and on a first run that is a dialog the user has to
  /// answer — waiting for it would hold the app on a blank screen until they
  /// did. The screen to open on has to be known before anything is drawn,
  /// though, or the app shows Schedule for a frame or two and then swaps,
  /// which is worse than the setting not existing.
  static Future<AppScreen> storedStartScreen() async {
    final prefs = await SharedPreferences.getInstance();
    return _opensOn(
      _startScreenFromString(prefs.getString(_kStartScreen)),
      _screensFrom(prefs.getStringList(_kHiddenScreens)),
    );
  }

  /// Puts the stored settings where a background isolate needs them — the
  /// clock notifications are written on, and when the alarms go off —
  /// without the permission request [load] ends with, which nobody would be
  /// there to answer. Reloaded from disk each time: the isolate may have
  /// been running since before the setting was last changed.
  static Future<void> prime() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final settings = SettingsProvider().._read(prefs);
    S.use(settings.languageInForce);
    Dates.use24Hour = settings.use24Hour;
    await settings._tellReminders();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _read(prefs);
    if (Desktop.updateAcceptance case final accepted?) {
      await accepted;
      await recoverBackupSettings();
      _read(prefs);
    }
    await _taskColourToGroup(prefs);
    await _lookAsEffects(prefs);
    await _holdBase();
    S.use(languageInForce);
    Dates.use24Hour = use24Hour;
    await TodayWidget.publishAppearance(prefs, this);
    await _tellReminders();
    // Reminders are on out of the box, so the first run is where Android has
    // to be asked — nothing else in the app would ever ask, and a permission
    // that was never requested looks exactly like a feature that is broken.
    if (_reminders) await Reminders.instance.requestPermission();
    _loaded = true;
    notifyListeners();
  }

  /// A new task takes its group's colour now; a colour of its own on every
  /// task added would hide the group's. The setting it used to take one from
  /// is gone, and what it said is kept as the colour of the default group,
  /// where new tasks land when no group is chosen — so they come out in the
  /// colour they always have.
  static Future<void> _taskColourToGroup(SharedPreferences prefs) async {
    final colour = prefs.getString(_kDefaultStyle);
    if (colour == null) return;
    final db = AppDatabase.instance;
    final lists = await db.getLists();
    if (lists.isNotEmpty) {
      await db.updateList(TaskList.oldest(lists).copyWith(styleId: colour));
    }
    await prefs.remove(_kDefaultStyle);
  }

  /// Lets go of the background kept before each surface had a colour of
  /// its own: its grain, read into the look once, is gone too.
  Future<void> _lookAsEffects(SharedPreferences prefs) async {
    if (prefs.containsKey(_kBackground)) await prefs.remove(_kBackground);
  }

  void _read(SharedPreferences prefs) {
    _startScreen = _startScreenFromString(prefs.getString(_kStartScreen));
    _hiddenScreens = _screensFrom(prefs.getStringList(_kHiddenScreens));
    _themeMode = _themeModeFromString(prefs.getString(_kThemeMode));
    _accent = AppAccent.byId(prefs.getString(_kAccent));
    _look = Look.current = Look.fromStorage(prefs.get(_kLook));
    _presets = LookPreset.fromStorage(prefs.get(_kLookPresets));
    _baseName = prefs.getString(_kLookBase);
    _weekStartsMonday = prefs.getBool(_kWeekStart) ?? _weekStartsMonday;
    _showCompleted = prefs.getBool(_kShowCompleted) ?? _showCompleted;
    _showHolidays = prefs.getBool(_kShowHolidays) ?? _showHolidays;
    _holidayCountry = prefs.getString(_kHolidayCountry);
    _reminders = prefs.getBool(_kReminders) ?? _reminders;
    _reminderMinutes = prefs.getInt(_kReminderAt) ?? _reminderMinutes;
    _reminderLead = prefs.getInt(_kReminderLead) ?? _reminderLead;
    _fullScreen = prefs.getBool(_kFullScreen) ?? _fullScreen;
    _use24Hour = prefs.getBool(_kClock);
    _language = prefs.getString(_kLanguage);
    _showDeviceEvents = prefs.getBool(_kDeviceEvents) ?? _showDeviceEvents;
    _hiddenCalendars = {...?prefs.getStringList(_kHiddenCalendars)};
    _dayAsHours = prefs.getBool(_kDayAsHours) ?? false;
    _customColours = [
      ...?prefs
          .getStringList(_kCustomColours)
          ?.where(ListStyle.isCustom)
          .take(_mostCustomColours),
    ];
    final backup = prefs.getInt(_kLastBackup);
    _lastBackup = backup == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(backup);
    _autoBackup = prefs.getInt(_kAutoBackup) ?? 0;
    _backupFolder = prefs.getString(_kBackupFolder);
    _backupFolderName = prefs.getString(_kBackupFolderName);
    _autoBackupFailed = prefs.getBool(_kAutoBackupFailed) ?? false;
  }

  /// The automatic backup as stored, for deciding whether one is due
  /// without waiting for [load].
  static Future<({int every, String? folder, DateTime? last})>
  storedAutoBackup() async {
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_kLastAutoBackup);
    return (
      every: prefs.getInt(_kAutoBackup) ?? 0,
      folder: prefs.getString(_kBackupFolder),
      last: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
    );
  }

  /// The settings a backup carries, as stored. One that was never set is
  /// left out, and restoring puts it back to its default.
  static Future<Map<String, Object?>> exported() async {
    final prefs = await SharedPreferences.getInstance();
    return {for (final key in _portable.keys) key: ?prefs.get(key)};
  }

  /// Puts back the settings [values] holds and every other one to its
  /// default, and puts them in force as [load] does — short of asking for
  /// permission, which was settled on this phone already.
  Future<void> restore(Map<String, Object?> values) async {
    final prefs = await SharedPreferences.getInstance();
    await _storePortable(prefs, values);
    _read(prefs);
    await _lookAsEffects(prefs);
    await _holdBase();
    S.use(languageInForce);
    Dates.use24Hour = use24Hour;
    await TodayWidget.publishAppearance(prefs, this);
    await _tellReminders();
    notifyListeners();
  }

  static Map<String, Object?> checkBackupSettings(Map<String, Object?> values) {
    final portable = <String, Object?>{};
    for (final entry in _portable.entries) {
      final value = values[entry.key];
      if (value == null) continue;
      final valid = switch (value) {
        String() => entry.value == String,
        int() => entry.value == int,
        bool() => entry.value == bool,
        List<Object?>() =>
          entry.value == List && value.every((v) => v is String),
        _ => false,
      };
      if (!valid) throw const FormatException('backup setting type');
      portable[entry.key] = value;
    }
    return portable;
  }

  static Future<void> _storePortable(
    SharedPreferences prefs,
    Map<String, Object?> values,
  ) async {
    for (final key in _portable.keys) {
      final saved = await switch (values[key]) {
        final bool v => prefs.setBool(key, v),
        final int v => prefs.setInt(key, v),
        final String v => prefs.setString(key, v),
        final List<Object?> v => prefs.setStringList(key, [
          ...v.whereType<String>(),
        ]),
        _ => prefs.remove(key),
      };
      if (!saved) throw PlatformException(code: 'restore_settings');
    }
  }

  static Future<void> _backupRestores = Future<void>.value();

  /// Keeps SQLite replacement, preference replay and journal cleanup in
  /// order across confirmed restores and startup recovery. An operation's
  /// error goes to its own caller and does not hold back the next one.
  static Future<void> serializeBackupRestore(Future<void> Function() restore) {
    final result = _backupRestores.then((_) => restore());
    _backupRestores = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  /// Finishes a committed restore if the app stopped while writing its
  /// preferences. A transient storage failure leaves it queued for next time.
  static Future<void> recoverBackupSettings() =>
      serializeBackupRestore(_recoverBackupSettings);

  static Future<void> _recoverBackupSettings() async {
    final db = AppDatabase.instance;
    final pending = await db.pendingBackupSettings();
    if (pending == null) return;
    try {
      await _storePortable(
        await SharedPreferences.getInstance(),
        Map<String, Object?>.from(jsonDecode(pending) as Map),
      );
      await db.finishBackupSettings(pending);
    } on PlatformException {
      // The SQLite journal survives a preferences write failure.
    }
  }

  /// Whether the phone's events are shown, and which calendars are left
  /// out, as stored — for the widget's copy, which is also written from
  /// isolates that have no provider to ask.
  static ({bool on, List<String> hidden}) storedEvents(
    SharedPreferences prefs,
  ) => (
    on: prefs.getBool(_kDeviceEvents) ?? false,
    hidden: prefs.getStringList(_kHiddenCalendars) ?? const [],
  );

  /// Notes that a backup was saved at [when], for Settings to say so.
  Future<void> backedUp(DateTime when) async {
    _lastBackup = when;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLastBackup, when.millisecondsSinceEpoch);
    notifyListeners();
  }

  /// Notes that an automatic backup was saved at [when]. It is a backup
  /// like any other, so Settings says so where it says when the last one
  /// was saved.
  Future<void> autoBackedUp(DateTime when) async {
    _autoBackupFailed = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLastAutoBackup, when.millisecondsSinceEpoch);
    await prefs.remove(_kAutoBackupFailed);
    await backedUp(when);
  }

  Future<void> autoBackupNotSaved() async {
    _autoBackupFailed = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoBackupFailed, true);
    notifyListeners();
  }

  /// Saves a backup every [days] days, or never for 0.
  Future<void> setAutoBackup(int days) async {
    _autoBackup = days;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAutoBackup, days);
    notifyListeners();
  }

  /// The folder the automatic backups go into from now on.
  Future<void> setBackupFolder(String uri, String name) async {
    _backupFolder = uri;
    _backupFolderName = name;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBackupFolder, uri);
    await prefs.setString(_kBackupFolderName, name);
    notifyListeners();
  }

  /// Puts [id], a colour just made on the custom sheet, first among those
  /// offered again.
  Future<void> rememberColour(String id) async {
    _customColours = [
      id,
      ..._customColours.where((c) => c != id),
    ].take(_mostCustomColours).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kCustomColours, _customColours);
    notifyListeners();
  }

  Future<void> update({
    AppScreen? startScreen,
    Set<AppScreen>? hiddenScreens,
    ThemeMode? themeMode,
    AppAccent? accent,
    Look? look,
    bool? weekStartsMonday,
    bool? showCompleted,
    bool? showHolidays,
    String? holidayCountry,
    bool? reminders,
    int? reminderMinutes,
    int? reminderLead,
    bool? fullScreenReminders,
    bool? use24Hour,
    String? language,

    /// Go back to the phone's language.
    bool clearLanguage = false,
    bool? showDeviceEvents,
    Set<String>? hiddenCalendars,
    bool? dayAsHours,

    /// Go back to following the device's country.
    bool clearHolidayCountry = false,
  }) async {
    if (themeMode != null || accent != null || look != null) {
      await _holdBase();
    }
    final prefs = await SharedPreferences.getInstance();
    if (startScreen != null) {
      _startScreen = startScreen;
      await prefs.setString(_kStartScreen, startScreen.name);
    }
    if (hiddenScreens != null &&
        hiddenScreens.length < AppScreen.values.length) {
      _hiddenScreens = hiddenScreens;
      await prefs.setStringList(_kHiddenScreens, [
        for (final screen in hiddenScreens) screen.name,
      ]);
    }
    if (themeMode != null) {
      _themeMode = themeMode;
      await prefs.setString(_kThemeMode, themeMode.name);
    }
    if (accent != null) {
      _accent = accent;
      await prefs.setString(_kAccent, accent.id);
    }
    if (look != null) {
      _look = Look.current = look;
      tried.value = null;
      look.isDefault
          ? await prefs.remove(_kLook)
          : await prefs.setString(_kLook, look.toStorage());
    }
    if (weekStartsMonday != null) {
      _weekStartsMonday = weekStartsMonday;
      await prefs.setBool(_kWeekStart, weekStartsMonday);
    }
    if (showCompleted != null) {
      _showCompleted = showCompleted;
      await prefs.setBool(_kShowCompleted, showCompleted);
    }
    if (showHolidays != null) {
      _showHolidays = showHolidays;
      await prefs.setBool(_kShowHolidays, showHolidays);
    }
    if (clearHolidayCountry) {
      _holidayCountry = null;
      await prefs.remove(_kHolidayCountry);
    } else if (holidayCountry != null) {
      _holidayCountry = holidayCountry;
      await prefs.setString(_kHolidayCountry, holidayCountry);
    }
    if (use24Hour != null && use24Hour != this.use24Hour) {
      _use24Hour = use24Hour;
      await prefs.setBool(_kClock, use24Hour);
      Dates.use24Hour = use24Hour;
      // A notification already set says its time in the words it was set
      // with; set again, it says it the new way.
      await Reminders.instance.refresh();
    }
    if (reminders != null) {
      _reminders = reminders;
      await prefs.setBool(_kReminders, reminders);
    }
    if (reminderMinutes != null) {
      _reminderMinutes = reminderMinutes;
      await prefs.setInt(_kReminderAt, reminderMinutes);
    }
    if (clearLanguage || (language != null && language != _language)) {
      _language = clearLanguage ? null : language;
      if (_language == null) {
        await prefs.remove(_kLanguage);
      } else {
        await prefs.setString(_kLanguage, _language!);
      }
      // In force at once rather than when the app next draws its words: the
      // alarms are set again just below, and say what they say in it.
      S.use(languageInForce);
      await Reminders.instance.refresh();
      await TodayWidget.republish();
    }
    if (showDeviceEvents != null) {
      _showDeviceEvents = showDeviceEvents;
      await prefs.setBool(_kDeviceEvents, showDeviceEvents);
    }
    if (hiddenCalendars != null) {
      _hiddenCalendars = hiddenCalendars;
      await prefs.setStringList(_kHiddenCalendars, [...hiddenCalendars]);
    }
    // The widget reads the phone's events itself, as it is drawn, but which
    // of them are wanted comes on its copy.
    if (showDeviceEvents != null || hiddenCalendars != null) {
      await TodayWidget.republish();
    }
    if (dayAsHours != null) {
      _dayAsHours = dayAsHours;
      await prefs.setBool(_kDayAsHours, dayAsHours);
    }
    if (reminderLead != null) {
      _reminderLead = reminderLead;
      await prefs.setInt(_kReminderLead, reminderLead);
    }
    if (fullScreenReminders != null) {
      _fullScreen = fullScreenReminders;
      await prefs.setBool(_kFullScreen, fullScreenReminders);
    }
    if (hiddenScreens != null ||
        themeMode != null ||
        look != null ||
        weekStartsMonday != null ||
        clearLanguage ||
        language != null) {
      await TodayWidget.publishAppearance(prefs, this);
    }
    if (reminders != null ||
        reminderMinutes != null ||
        reminderLead != null ||
        fullScreenReminders != null) {
      await _tellReminders();
    }
    notifyListeners();
  }

  /// Hands the settings that matter to the scheduler, which holds them
  /// rather than reaching back here: it is called from a provider that may not
  /// be in scope, and from the database layer, which has no context at all.
  Future<void> _tellReminders() => Reminders.instance.configure(
    enabled: _reminders,
    allDayMinutes: _reminderMinutes,
    lead: _reminderLead,
    fullScreen: _fullScreen,
  );

  static AppScreen _startScreenFromString(String? value) =>
      AppScreen.values.asNameMap()[value] ?? AppScreen.schedule;

  static Set<AppScreen> _screensFrom(List<String>? names) {
    final byName = AppScreen.values.asNameMap();
    final screens = {
      for (final name in names ?? const <String>[])
        if (byName[name] != null) byName[name]!,
    };
    return screens.length < AppScreen.values.length ? screens : const {};
  }

  ThemeMode _themeModeFromString(String? value) {
    return switch (value) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
  }
}
