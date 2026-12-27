import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show Brightness, Locale, ThemeMode, TimeOfDay;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/holidays.dart';
import '../l10n/strings.dart';
import '../models/app_screen.dart';
import '../models/task_list.dart';
import '../services/desktop.dart';
import '../services/reminders.dart';
import '../services/today_widget.dart';
import '../settings/settings_migrations.dart';
import '../settings/settings_preferences.dart';
import '../settings/settings_restore_journal.dart';
import '../theme/app_theme.dart';
import '../theme/effect_settings.dart' show Surface;
import '../theme/look.dart';
import '../theme/look_preset.dart';
import '../utils/dates.dart';

export '../models/app_screen.dart';

/// Holds user-configurable settings: the screen the app opens on and which
/// screens are in the menu, its theme mode and accent, which day the
/// calendar week starts on, whether completed tasks stay visible, and when a
/// task is allowed to interrupt.
class SettingsProvider extends ChangeNotifier {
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

  /// The preset last put in force or saved, including which list it came from.
  PresetBase? _base;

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

  LookPreset? get _namedBase {
    final base = _base;
    if (base == null) return null;
    final presets = switch (base.builtIn) {
      true => LookPreset.builtIn,
      false => _presets,
      null => _allPresets,
    };
    return presets.where((preset) => preset.name == base.name).firstOrNull;
  }

  /// Older settings may match a preset without recording its name.
  LookPreset? get _matchingPreset =>
      _allPresets.where(_matchesAppearance).firstOrNull;

  bool _matchesAppearance(LookPreset preset) =>
      preset.matches(_themeMode, _accent, _look);

  LookPreset? get presetInForce => switch (basePreset) {
    final preset? when _matchesAppearance(preset) => preset,
    _ => null,
  };

  /// Edits can happen to match another preset. Only choosing or saving it
  /// changes the restore target.
  LookPreset? get basePreset => _namedBase ?? _matchingPreset;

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
    await _keepBase(preset);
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
    await _keepBase(preset);
    await update(
      themeMode: preset.themeMode,
      accent: preset.accent,
      look: preset.look,
    );
  }

  /// Names [preset] [name]; one already of that name gives way to it.
  Future<void> renamePreset(LookPreset preset, String name) async {
    name = name.trim();
    if (name.isEmpty || name == preset.name) return;
    final base = _namedBase;
    if (base != null && !base.isBuiltIn) {
      if (base.name == preset.name) {
        await _keepBase(preset.named(name));
      } else if (base.name == name) {
        // The one of that name gives way, and with it the way back to it.
        await _keepBase(null);
      }
    }
    await _keepPresets([
      for (final p in _presets)
        if (p.name == preset.name) p.named(name) else if (p.name != name) p,
    ]);
  }

  Future<void> deletePreset(LookPreset preset) async {
    final base = _namedBase;
    if (base != null && !base.isBuiltIn && base.name == preset.name) {
      await _keepBase(null);
    }
    await _keepPresets([..._presets.where((p) => p.name != preset.name)]);
  }

  /// Resolves older selections before anything changes the appearance.
  Future<void> _holdBase() async {
    final named = _namedBase;
    if (named != null && _base?.builtIn != null) return;
    if ((named ?? _matchingPreset) case final preset?) {
      await _keepBase(preset);
    }
  }

  Future<void> _keepBase(LookPreset? preset) async {
    _base = preset == null
        ? null
        : (name: preset.name, builtIn: preset.isBuiltIn);
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.savePresetBase(prefs, preset);
  }

  Future<void> _keepPresets(List<LookPreset> presets) async {
    _presets = presets;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.savePresets(prefs, presets);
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
    final (:chosen, :hidden) = SettingsPreferences.navigation(prefs);
    return _opensOn(chosen, hidden);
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
    await SettingsMigrations.taskColourToGroup(prefs);
    await SettingsMigrations.retireBackground(prefs);
    await _upgradeBuiltIn(prefs);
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

  // Only untouched built-ins follow palette changes. Older Dark also
  // shipped with the blur now kept as Dark Frost.
  Future<void> _upgradeBuiltIn(SharedPreferences prefs) async {
    final base = _namedBase;
    if (base == null || !base.isBuiltIn) return;
    final brightness = base.themeMode == ThemeMode.light
        ? Brightness.light
        : Brightness.dark;
    if (_look.colourSet(Surface.replyCircle, brightness)) return;
    bool matchesPrevious(LookPreset preset) => preset.matches(
      _themeMode,
      _accent,
      _look.withColourOf(preset.look, Surface.replyCircle, brightness),
    );
    if (!matchesPrevious(base) &&
        !(base.name == 'Dark' && matchesPrevious(LookPreset.darkFrost))) {
      return;
    }
    _look = Look.current = base.look;
    await SettingsPreferences.saveLook(prefs, _look);
  }

  void _read(SharedPreferences prefs) {
    final (:chosen, :hidden) = SettingsPreferences.navigation(prefs);
    _startScreen = chosen;
    _hiddenScreens = hidden;
    final appearance = SettingsPreferences.appearance(prefs);
    _themeMode = appearance.theme;
    _accent = appearance.accent;
    _look = Look.current = appearance.look;
    _presets = appearance.presets;
    _base = appearance.base;
    _weekStartsMonday =
        SettingsPreferences.weekStart.read(prefs) ?? _weekStartsMonday;
    _showCompleted =
        SettingsPreferences.showCompleted.read(prefs) ?? _showCompleted;
    _showHolidays =
        SettingsPreferences.showHolidays.read(prefs) ?? _showHolidays;
    _holidayCountry = SettingsPreferences.holidayCountry.read(prefs);
    _reminders = SettingsPreferences.reminders.read(prefs) ?? _reminders;
    _reminderMinutes =
        SettingsPreferences.reminderAt.read(prefs) ?? _reminderMinutes;
    _reminderLead =
        SettingsPreferences.reminderLead.read(prefs) ?? _reminderLead;
    _fullScreen = SettingsPreferences.fullScreen.read(prefs) ?? _fullScreen;
    _use24Hour = SettingsPreferences.clock.read(prefs);
    _language = SettingsPreferences.language.read(prefs);
    _showDeviceEvents =
        SettingsPreferences.deviceEvents.read(prefs) ?? _showDeviceEvents;
    _hiddenCalendars = {...?SettingsPreferences.hiddenCalendars.read(prefs)};
    _dayAsHours = SettingsPreferences.dayAsHours.read(prefs) ?? false;
    _customColours = [
      ...?SettingsPreferences.customColours
          .read(prefs)
          ?.where(ListStyle.isCustom)
          .take(_mostCustomColours),
    ];
    final backup = SettingsPreferences.lastBackup.read(prefs);
    _lastBackup = backup == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(backup);
    _autoBackup = SettingsPreferences.autoBackup.read(prefs) ?? 0;
    _backupFolder = SettingsPreferences.backupFolder.read(prefs);
    _backupFolderName = SettingsPreferences.backupFolderName.read(prefs);
    _autoBackupFailed =
        SettingsPreferences.autoBackupFailed.read(prefs) ?? false;
  }

  /// The automatic backup as stored, for deciding whether one is due
  /// without waiting for [load].
  static Future<({int every, String? folder, DateTime? last})>
  storedAutoBackup() async {
    final prefs = await SharedPreferences.getInstance();
    final last = SettingsPreferences.lastAutoBackup.read(prefs);
    return (
      every: SettingsPreferences.autoBackup.read(prefs) ?? 0,
      folder: SettingsPreferences.backupFolder.read(prefs),
      last: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
    );
  }

  /// The settings a backup carries, as stored. One that was never set is
  /// left out, and restoring puts it back to its default.
  static Future<Map<String, Object?>> exported() async {
    final prefs = await SharedPreferences.getInstance();
    return SettingsPreferences.exportPortable(prefs);
  }

  /// Puts back the settings [values] holds and every other one to its
  /// default, and puts them in force as [load] does — short of asking for
  /// permission, which was settled on this phone already.
  Future<void> restore(Map<String, Object?> values) async {
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.restorePortable(prefs, values);
    _read(prefs);
    await SettingsMigrations.retireBackground(prefs);
    await _upgradeBuiltIn(prefs);
    await _holdBase();
    S.use(languageInForce);
    Dates.use24Hour = use24Hour;
    await TodayWidget.publishAppearance(prefs, this);
    await _tellReminders();
    notifyListeners();
  }

  static Map<String, Object?> checkBackupSettings(
    Map<String, Object?> values,
  ) => SettingsPreferences.checkPortable(values);

  /// Keeps SQLite replacement, preference replay and journal cleanup in
  /// order across confirmed restores and startup recovery.
  static Future<void> serializeBackupRestore(Future<void> Function() restore) =>
      SettingsRestoreJournal.serialize(restore);

  /// Finishes a committed restore if the app stopped while writing preferences.
  static Future<void> recoverBackupSettings() =>
      SettingsRestoreJournal.recover();

  /// Whether the phone's events are shown, and which calendars are left
  /// out, as stored — for the widget's copy, which is also written from
  /// isolates that have no provider to ask.
  static ({bool on, List<String> hidden}) storedEvents(
    SharedPreferences prefs,
  ) => (
    on: SettingsPreferences.deviceEvents.read(prefs) ?? false,
    hidden: SettingsPreferences.hiddenCalendars.read(prefs) ?? const [],
  );

  /// Notes that a backup was saved at [when], for Settings to say so.
  Future<void> backedUp(DateTime when) async {
    _lastBackup = when;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.lastBackup.write(
      prefs,
      when.millisecondsSinceEpoch,
    );
    notifyListeners();
  }

  /// Notes that an automatic backup was saved at [when]. It is a backup
  /// like any other, so Settings says so where it says when the last one
  /// was saved.
  Future<void> autoBackedUp(DateTime when) async {
    _autoBackupFailed = false;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.lastAutoBackup.write(
      prefs,
      when.millisecondsSinceEpoch,
    );
    await SettingsPreferences.autoBackupFailed.write(prefs, null);
    await backedUp(when);
  }

  Future<void> autoBackupNotSaved() async {
    _autoBackupFailed = true;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.autoBackupFailed.write(prefs, true);
    notifyListeners();
  }

  /// Saves a backup every [days] days, or never for 0.
  Future<void> setAutoBackup(int days) async {
    _autoBackup = days;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.autoBackup.write(prefs, days);
    notifyListeners();
  }

  /// The folder the automatic backups go into from now on.
  Future<void> setBackupFolder(String uri, String name) async {
    _backupFolder = uri;
    _backupFolderName = name;
    final prefs = await SharedPreferences.getInstance();
    await SettingsPreferences.backupFolder.write(prefs, uri);
    await SettingsPreferences.backupFolderName.write(prefs, name);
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
    await SettingsPreferences.customColours.write(prefs, _customColours);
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
      await SettingsPreferences.startScreen.write(prefs, startScreen.name);
    }
    if (hiddenScreens != null &&
        hiddenScreens.length < AppScreen.values.length) {
      _hiddenScreens = hiddenScreens;
      await SettingsPreferences.hiddenScreens.write(prefs, [
        for (final screen in hiddenScreens) screen.name,
      ]);
    }
    if (themeMode != null) {
      _themeMode = themeMode;
      await SettingsPreferences.themeMode.write(prefs, themeMode.name);
    }
    if (accent != null) {
      _accent = accent;
      await SettingsPreferences.accent.write(prefs, accent.id);
    }
    if (look != null) {
      _look = Look.current = look;
      tried.value = null;
      await SettingsPreferences.saveLook(prefs, look);
    }
    if (weekStartsMonday != null) {
      _weekStartsMonday = weekStartsMonday;
      await SettingsPreferences.weekStart.write(prefs, weekStartsMonday);
    }
    if (showCompleted != null) {
      _showCompleted = showCompleted;
      await SettingsPreferences.showCompleted.write(prefs, showCompleted);
    }
    if (showHolidays != null) {
      _showHolidays = showHolidays;
      await SettingsPreferences.showHolidays.write(prefs, showHolidays);
    }
    if (clearHolidayCountry) {
      _holidayCountry = null;
      await SettingsPreferences.holidayCountry.write(prefs, null);
    } else if (holidayCountry != null) {
      _holidayCountry = holidayCountry;
      await SettingsPreferences.holidayCountry.write(prefs, holidayCountry);
    }
    if (use24Hour != null && use24Hour != this.use24Hour) {
      _use24Hour = use24Hour;
      await SettingsPreferences.clock.write(prefs, use24Hour);
      Dates.use24Hour = use24Hour;
      // A notification already set says its time in the words it was set
      // with; set again, it says it the new way.
      await Reminders.instance.refresh();
    }
    if (reminders != null) {
      _reminders = reminders;
      await SettingsPreferences.reminders.write(prefs, reminders);
    }
    if (reminderMinutes != null) {
      _reminderMinutes = reminderMinutes;
      await SettingsPreferences.reminderAt.write(prefs, reminderMinutes);
    }
    if (clearLanguage || (language != null && language != _language)) {
      _language = clearLanguage ? null : language;
      await SettingsPreferences.language.write(prefs, _language);
      // In force at once rather than when the app next draws its words: the
      // alarms are set again just below, and say what they say in it.
      S.use(languageInForce);
      await Reminders.instance.refresh();
      await TodayWidget.republish();
    }
    if (showDeviceEvents != null) {
      _showDeviceEvents = showDeviceEvents;
      await SettingsPreferences.deviceEvents.write(prefs, showDeviceEvents);
    }
    if (hiddenCalendars != null) {
      _hiddenCalendars = hiddenCalendars;
      await SettingsPreferences.hiddenCalendars.write(prefs, [
        ...hiddenCalendars,
      ]);
    }
    // The widget reads the phone's events itself, as it is drawn, but which
    // of them are wanted comes on its copy.
    if (showDeviceEvents != null || hiddenCalendars != null) {
      await TodayWidget.republish();
    }
    if (dayAsHours != null) {
      _dayAsHours = dayAsHours;
      await SettingsPreferences.dayAsHours.write(prefs, dayAsHours);
    }
    if (reminderLead != null) {
      _reminderLead = reminderLead;
      await SettingsPreferences.reminderLead.write(prefs, reminderLead);
    }
    if (fullScreenReminders != null) {
      _fullScreen = fullScreenReminders;
      await SettingsPreferences.fullScreen.write(prefs, fullScreenReminders);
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
}
