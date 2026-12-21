import '../widgets/popups.dart';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';

import '../db/database.dart' show BackupCopyResult;
import '../db/sync_store.dart' show SyncAccountMismatch;
import '../l10n/strings.dart';
import '../models/task_list.dart' show ListStyle;
import '../data/holidays.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../providers/vault_provider.dart';
import '../services/account.dart';
import '../services/attachments.dart';
import '../services/backup.dart';
import '../services/device_calendars.dart';
import '../services/recording.dart';
import '../services/reminders.dart';
import '../services/sync.dart';
import '../services/updates.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../theme/look_preset.dart';
import '../theme/pipeline.dart';
import '../theme/tweaks.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_send_surface.dart';
import '../widgets/choice_sheet.dart';
import '../widgets/colour_selector.dart';
import '../widgets/control_motion.dart';
import '../widgets/date_time_pickers.dart';
import '../widgets/desk.dart';
import '../widgets/gallery_placeholder.dart';
import '../widgets/islands.dart';
import '../widgets/glass.dart';
import '../widgets/perf_hud.dart';
import '../widgets/quick_add_bar.dart';
import '../widgets/screen_header.dart';
import '../widgets/sign_in_sheet.dart';
import '../widgets/special_days.dart';
import '../widgets/task_card.dart'
    show CardGlass, CardPane, CheckMark, InProgressBadge, TaskCard;
import '../widgets/theme_switcher.dart';
import 'home_screen.dart'
    show NavigationIcon, screenItems, standaloneTabs, tasksItem;
import 'send_recording.dart';
import '../widgets/surface_places.dart';

part 'settings_debug.dart';
part 'settings_presets.dart';
part 'settings_surfaces.dart';

/// Appearance, calendar and task preferences.
///
/// The screen itself is a short list of the kinds of thing that can be set,
/// each saying under its name how it stands, and each opens a page of its
/// own. All of them on one page ran to four screens of scrolling — "too
/// long".
///
/// On every page a section is one panel of rows, the way the phone's own
/// settings are drawn: a row says what it is and, under that, what it is
/// set to, and a tap either flips its switch or opens a sheet of the
/// choices. It was a stack of separately outlined boxes with a segmented
/// bar, a dropdown or a switch each — three ways of choosing on one screen,
/// and a box round every line of it.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// One of the pages: what it is called, how it stands, and what it draws.
typedef _Entry = ({
  IconData icon,
  String Function(S s) title,
  String? value,
  _Rows rows,
});

class _SettingsScreenState extends State<SettingsScreen> {
  /// The page open beside the list, in a desktop's wide window.
  int _page = 0;

  // The list says who is signed in, which is not a setting.
  @override
  void initState() {
    super.initState();
    Account.instance.email.addListener(_changed);
    Account.instance.admin.addListener(_changed);
    Tweaks.instance.addListener(_changed);
  }

  @override
  void dispose() {
    Account.instance.email.removeListener(_changed);
    Account.instance.admin.removeListener(_changed);
    Tweaks.instance.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  /// The pages, the settings first and the sync and backup last — on the
  /// list they are a panel of their own, being the things there that are
  /// not settings.
  List<_Entry> _entries(SettingsProvider settings, S s) => [
    (
      icon: Icons.menu_open_rounded,
      title: (s) => s.pageScreens,
      value: [
        for (final screen in settings.shownScreens)
          screenItems[screen.index].label(s),
      ].join(', '),
      rows: _screens,
    ),
    (
      icon: Icons.tune_rounded,
      title: (s) => s.pageGeneral,
      value:
          '${S.names[settings.languageInForce]} · '
          '${_timeFormats[settings.use24Hour]}',
      rows: _general,
    ),
    (
      icon: Icons.palette_outlined,
      title: (s) => s.pageAppearance,
      value: _themeNames(s)[settings.themeMode],
      rows: _appearance,
    ),
    (
      icon: Icons.calendar_month_outlined,
      title: (s) => s.calendar,
      value: settings.weekStartsMonday ? s.weeksMonSun : s.weeksSunSat,
      rows: _calendar,
    ),
    (
      icon: Icons.task_alt_rounded,
      title: (s) => s.pageTasks,
      value: settings.showCompleted ? s.completedShown : s.completedHidden,
      rows: _tasks,
    ),
    (
      icon: Icons.notifications_none,
      title: (s) => s.pageReminders,
      value: settings.reminders ? s.remindOn : s.remindOff,
      rows: _reminders,
    ),
    (
      icon: Icons.sync_rounded,
      title: (s) => s.pageSync,
      value: switch (Account.instance.email.value) {
        final login? => Account.nameIn(login),
        null => s.syncOff,
      },
      rows: _sync,
    ),
    (
      icon: Icons.backup_outlined,
      title: (s) => s.pageBackup,
      value: switch (settings.lastBackup) {
        final day? => s.backupLast(Dates.dayDate(day)),
        null => s.backupNever,
      },
      rows: _backup,
    ),
    // An admin's only, last; English only, as debugging is.
    if (Account.instance.admin.value)
      (
        icon: Icons.bug_report_outlined,
        title: (_) => 'Debug',
        value: _debugValue(),
        rows: _debug,
      ),
  ];

  void _open(_Entry entry) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _Page(title: entry.title, rows: entry.rows),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final s = S.of(context);
    final entries = _entries(settings, s);
    // In a desktop's wide window the list and the page it opens stand side
    // by side, the page in force lifted on the list: there is the width,
    // and a page pushed over a window that size was a column of rows in the
    // corner of an empty one.
    final wide = Desk.wideOf(context);

    Widget row(int i) => _Row(
      icon: entries[i].icon,
      title: entries[i].title(s),
      value: entries[i].value,
      selected: wide && i == _page,
      onTap: () => wide ? setState(() => _page = i) : _open(entries[i]),
    );

    final list = GlassTop.tall(
      head: // A long press on the title puts the keyboard's numbers on screen,
          // above the add field. Four attempts at one keyboard bug went by
          // on a phone that cannot be plugged into the machine the app is
          // built on; this is how the next one gets measured rather than
          // guessed at. Off by default and not stored.
          GestureDetector(
            onLongPress: () {
              final on = !KeyboardGap.showNumbers.value;
              KeyboardGap.showNumbers.value = on;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    on
                        ? 'Keyboard numbers on — they show above the add field'
                        : 'Keyboard numbers off',
                  ),
                  duration: const Duration(seconds: 2),
                ),
              );
            },
            child: ScreenHeader(title: s.settings),
          ),
      body: Builder(
        builder: (context) => ListView(
          // Room to scroll the last row clear of the tab bar it runs on under.
          padding: EdgeInsets.only(
            top: HeadRoom.of(context),
            bottom: 24 + BarRoom.of(context),
          ),
          children: [
            _Group(children: [for (var i = 0; i < 6; i++) row(i)]),
            _Group(children: [row(6), row(7)]),
            if (entries.length > 8) _Group(children: [row(8)]),
            ValueListenableBuilder<Update?>(
              valueListenable: Updates.instance.available,
              builder: (context, update, _) => _Group(
                label: s.sectionAbout,
                footnote: Account.instance.email.value == null
                    ? s.about
                    : s.aboutSynced,
                children: [
                  const _Version(),
                  _CheckUpdates(hasUpdate: update != null),
                  if (update != null) _UpdateRow(update: update),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!wide) return AppScaffold(body: list);

    // The page beside the list may have gone with the admin's rights.
    final page = entries[_page < entries.length ? _page : 0];
    return AppScaffold(
      body: Row(
        children: [
          SizedBox(width: _listWidth, child: list),
          VerticalDivider(width: 1, color: AppTheme.of(context).border),
          Expanded(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _pageWidth),
                child: ControlSlide(
                  selection: _page < entries.length ? _page : 0,
                  child: ListView(
                    // A page of its own for each, so one page's scroll is
                    // not another's.
                    key: ValueKey(_page),
                    padding: const EdgeInsets.only(bottom: 24),
                    children: [
                      ScreenHeader(title: page.title(s)),
                      ...page.rows(context, settings, s),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The list's width beside its page, and the widest a page's rows run:
  /// past that a row is a title at one end of a stripe and its switch at
  /// the other.
  static const _listWidth = 340.0;
  static const _pageWidth = 620.0;
}

/// What one page of settings draws, from the settings as they stand.
typedef _Rows =
    List<Widget> Function(BuildContext context, SettingsProvider settings, S s);

/// One kind of setting on a page of its own, pushed over the shell, with a
/// way back to the list.
class _Page extends StatelessWidget {
  /// Named in the language in force, which the page itself can change.
  final String Function(S s) title;
  final _Rows rows;
  final _SurfacesPreview? preview;
  final bool limitDesktopWidth;

  const _Page({
    required this.title,
    required this.rows,
    this.preview,
    this.limitDesktopWidth = false,
  });

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return AppScaffold(
      body: SafeArea(
        // A look being tried is drawn here alone (`tryLook`).
        child: ListenableBuilder(
          listenable: settings.tried,
          builder: (context, _) {
            final s = S.of(context);
            final pageRows = rows(context, settings, s);
            if (preview case final sample?) {
              return _AppearanceControls(
                title: title(s),
                preview: sample,
                children: pageRows,
              );
            }
            final list = ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                ScreenHeader(title: title(s), showBack: true),
                ...pageRows,
              ],
            );
            if (!limitDesktopWidth || !Desk.wideOf(context)) return list;
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: Desk.column),
                child: list,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Each choice of clock, written the way a time reads on it.
const _timeFormats = {false: '3:00 PM', true: '15:00'};

Map<ThemeMode, String> _themeNames(S s) => {
  ThemeMode.dark: s.themeDark,
  ThemeMode.light: s.themeLight,
  ThemeMode.system: s.themeSystem,
};

String _screenName(S s, AppScreen screen) => screenItems[screen.index].label(s);

/// Which screen the app opens on, and which are in the app at all.
List<Widget> _screens(BuildContext context, SettingsProvider settings, S s) {
  final shown = settings.shownScreens;
  return [
    _Group(
      children: [
        _Row(
          icon: Icons.login_rounded,
          title: s.startScreen,
          value: _screenName(s, settings.startScreen),
          onTap: () async {
            final screen = await choose(
              context,
              title: s.startScreen,
              selected: settings.startScreen,
              options: [
                for (final screen in shown)
                  Option(
                    screen,
                    _screenName(s, screen),
                    icon: screenItems[screen.index].icon,
                  ),
              ],
            );
            if (screen != null) settings.update(startScreen: screen);
          },
        ),
      ],
    ),
    _Group(
      label: s.sectionShown,
      footnote: s.shownHint,
      children: [
        for (final screen in AppScreen.values)
          _SwitchRow(
            icon: screenItems[screen.index].icon,
            title: _screenName(s, screen),
            value: shown.contains(screen),
            // The last screen left stays: a bar of Settings alone would be
            // an app with nothing in it.
            enabled: !(shown.length == 1 && shown.contains(screen)),
            onChanged: (on) {
              final hidden = {...settings.hiddenScreens};
              on ? hidden.remove(screen) : hidden.add(screen);
              settings.update(hiddenScreens: hidden);
            },
          ),
      ],
    ),
  ];
}

/// The language and the clock.
List<Widget> _general(BuildContext context, SettingsProvider settings, S s) {
  final phone = S.names[SettingsProvider.phoneLanguage]!;
  return [
    _Group(
      children: [
        _Row(
          icon: Icons.translate,
          title: s.language,
          value: settings.language == null
              ? s.followPhone(phone)
              : S.names[settings.language]!,
          onTap: () async {
            final code = await choose(
              context,
              title: s.language,
              selected: settings.language ?? '',
              // Each named in itself, so whichever language is on screen,
              // the way back to one's own can be read.
              options: [
                Option('', s.followPhone(phone)),
                for (final MapEntry(key: code, value: name) in S.names.entries)
                  Option(code, name),
              ],
            );
            if (code == null) return;
            settings.update(
              language: code.isEmpty ? null : code,
              clearLanguage: code.isEmpty,
            );
          },
        ),
        // One clock for every time in the app — the cards, the time picker
        // and its shortcuts, the notifications — which used to disagree: a
        // 12-hour picker set times the cards then wrote on a 24-hour clock.
        _Row(
          icon: Icons.schedule,
          title: s.timesWritten,
          value: _timeFormats[settings.use24Hour]!,
          onTap: () async {
            final h24 = await choose(
              context,
              title: s.timesWritten,
              selected: settings.use24Hour,
              options: [
                for (final MapEntry(key: h24, value: name)
                    in _timeFormats.entries)
                  Option(h24, name),
              ],
            );
            if (h24 != null) settings.update(use24Hour: h24);
          },
        ),
      ],
    ),
  ];
}

/// The theme and the accent.
List<Widget> _appearance(BuildContext context, SettingsProvider settings, S s) {
  final wide = Desk.wideOf(context);
  final presets = _Row(
    icon: Icons.bookmarks_outlined,
    title: s.presets,
    value: switch (settings.presetInForce) {
      final preset? when wide && preset.isBuiltIn => null,
      final preset? => _presetName(preset, s),
      null => s.presetsHint,
    },
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _Page(
          title: (s) => s.presets,
          rows: _presets,
          limitDesktopWidth: true,
        ),
      ),
    ),
  );
  return [
    if (wide) ...[
      _PresetGallery(
        title: s.presetsBuiltIn,
        presets: LookPreset.builtIn,
        active: settings.presetInForce,
        apply: (preset) => _applyPreset(context, settings, preset),
      ),
      _Group(children: [presets]),
    ],
    _Group(
      children: [
        _Row(
          icon: Icons.contrast,
          title: s.theme,
          value: _themeNames(s)[settings.themeMode]!,
          onTap: () async {
            final mode = await choose(
              context,
              title: s.theme,
              selected: settings.themeMode,
              options: [
                Option(
                  ThemeMode.dark,
                  s.themeDark,
                  icon: Icons.dark_mode_outlined,
                ),
                Option(
                  ThemeMode.light,
                  s.themeLight,
                  icon: Icons.light_mode_outlined,
                ),
                Option(
                  ThemeMode.system,
                  s.themeSystem,
                  icon: Icons.brightness_auto_outlined,
                ),
              ],
            );
            if (mode == null || !context.mounted) return;
            // Cross-faded rather than snapped from one to the other.
            void apply() => settings.update(themeMode: mode);
            final switcher = ThemeSwitcher.of(context);
            switcher == null ? apply() : switcher.change(apply);
          },
        ),
        _AccentPicker(
          title: s.accent,
          selected: settings.accent,
          onChanged: (accent) => settings.update(accent: accent),
        ),
        _Row(
          icon: Icons.blur_on_rounded,
          title: s.surfaces,
          value: s.surfacesHint,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _Page(
                title: (s) => s.surfaces,
                rows: _surfaces,
                preview: const _SurfacesPreview(),
              ),
            ),
          ),
        ),
        if (!wide) presets,
      ],
    ),
  ];
}

/// The week, the holidays and the phone's own calendars, a panel each.
List<Widget> _calendar(BuildContext context, SettingsProvider settings, S s) {
  final detected = Holidays.detectCountry();
  final followCountry = detected == null
      ? s.followDeviceUnsupported
      : s.followDevice(s.country(detected, Holidays.countries[detected]!));
  return [
    _Group(
      children: [
        _SwitchRow(
          icon: Icons.calendar_view_week_outlined,
          title: s.weekStartsMonday,
          hint: settings.weekStartsMonday ? s.weeksMonSun : s.weeksSunSat,
          value: settings.weekStartsMonday,
          onChanged: (v) => settings.update(weekStartsMonday: v),
        ),
      ],
    ),
    _Group(
      children: [
        _SwitchRow(
          icon: Icons.celebration_outlined,
          title: s.showHolidays,
          hint: settings.effectiveHolidayCountry == null
              ? s.holidaysOff
              : s.holidaysOn,
          value: settings.showHolidays,
          onChanged: (v) => settings.update(showHolidays: v),
        ),
        if (settings.showHolidays)
          _Row(
            icon: Icons.public,
            title: s.holidayCountry,
            value: settings.holidayCountry == null
                ? followCountry
                : s.country(
                    settings.holidayCountry!,
                    Holidays.countries[settings.holidayCountry]!,
                  ),
            onTap: () async {
              final code = await choose(
                context,
                title: s.holidayCountry,
                selected: settings.holidayCountry ?? '',
                options: [
                  Option('', followCountry),
                  for (final MapEntry(key: code, value: name)
                      in Holidays.countries.entries)
                    Option(code, s.country(code, name)),
                ],
              );
              if (code == null) return;
              settings.update(
                holidayCountry: code.isEmpty ? null : code,
                clearHolidayCountry: code.isEmpty,
              );
            },
          ),
      ],
    ),
    _Group(
      children: [
        Builder(
          builder: (context) {
            final count = context.select<TaskProvider, int>(
              (t) => t.specialDays.length,
            );
            return _Row(
              icon: Icons.cake_outlined,
              title: s.specialDays,
              value: count == 0 ? s.noneYet : s.specialDaysCount(count),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      _Page(title: (s) => s.specialDays, rows: _specialDays),
                ),
              ),
            );
          },
        ),
      ],
    ),
    // The phone's calendars are Android's to hand over; a desktop has no
    // one place its calendars are kept.
    if (!onDesktop)
      _Group(
        children: [
          _SwitchRow(
            icon: Icons.event_outlined,
            title: s.showEvents,
            hint: settings.showDeviceEvents ? s.eventsOn : s.eventsOff,
            value: settings.showDeviceEvents,
            onChanged: (on) async {
              // Asked of Android first: without the permission there is
              // nothing to show, and a switch that stayed on over nothing
              // would look broken.
              if (on && !await DeviceCalendars.ask()) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(s.calendarsRefused)));
                return;
              }
              settings.update(showDeviceEvents: on);
            },
          ),
          if (settings.showDeviceEvents)
            _CalendarPicker(
              hidden: settings.hiddenCalendars,
              onChanged: (hidden) => settings.update(hiddenCalendars: hidden),
            ),
        ],
      ),
  ];
}

/// The user's birthdays and other yearly days, the next first, and a row
/// that adds one.
List<Widget> _specialDays(
  BuildContext context,
  SettingsProvider settings,
  S s,
) {
  final today = dayOf(DateTime.now());
  final days = [...context.watch<TaskProvider>().specialDays]
    ..sort((a, b) => a.nextFrom(today).compareTo(b.nextFrom(today)));
  return [
    _Group(
      footnote: s.specialDaysNote,
      children: [
        for (final day in days)
          _Row(
            leading: Icon(day.icon, size: 21, color: day.color),
            title: day.name,
            value: () {
              final next = day.nextFrom(today);
              return '${Dates.shortDay(next)} · '
                  '${s.specialLine(day.kind, day.yearsIn(next.year))}';
            }(),
            onTap: () => showSpecialDaySheet(context, day: day),
          ),
        _Row(
          icon: Icons.add,
          title: s.addSpecialDay,
          onTap: () => showSpecialDaySheet(context),
        ),
      ],
    ),
  ];
}

/// Whether done tasks stay listed, and clearing them out. The clearing is a
/// panel of its own: it is the one thing in Settings that cannot be taken
/// back, and it should not sit in a row under a switch that can.
List<Widget> _tasks(BuildContext context, SettingsProvider settings, S s) => [
  _Group(
    children: [
      _SwitchRow(
        icon: Icons.visibility_outlined,
        title: s.showCompleted,
        hint: s.showCompletedHint,
        value: settings.showCompleted,
        onChanged: (v) {
          settings.update(showCompleted: v);
        },
      ),
    ],
  ),
  _Group(
    children: [
      // Red, and without a chevron: it is not a setting to open but a thing
      // done.
      _Row(
        icon: Icons.delete_sweep_outlined,
        title: s.clearCompleted,
        value: s.clearCompletedHint,
        danger: true,
        onTap: () => _clearCompleted(context),
      ),
    ],
  ),
];

Future<void> _clearCompleted(BuildContext context) async {
  final s = S.of(context);
  final ok = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.clearCompletedQuestion),
      content: Text(s.clearCompletedWarning),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(s.clear),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final removed = await context.read<TaskProvider>().clearCompleted();
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        removed == 0 ? s.nothingToClear : s.removedCompleted(removed),
      ),
    ),
  );
}

/// Saving everything to a file kept somewhere else, and reading it back.
/// A panel of its own on the list rather than a row among the settings:
/// it is the one thing on it that is not a setting, and the one that says
/// how long it has been left.
List<Widget> _sync(BuildContext context, SettingsProvider settings, S s) => [
  const _SyncRows(),
];

/// The account, how the last round went, and the server: what the page is
/// drawn from changes outside the settings, so it listens for itself.
class _SyncRows extends StatelessWidget {
  const _SyncRows();

  @override
  Widget build(BuildContext context) {
    final account = Account.instance;
    final sync = Sync.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        account.email,
        account.admin,
        account.server,
        sync.running,
        sync.lastSynced,
        sync.error,
      ]),
      builder: (context, _) {
        final s = S.of(context);
        final email = account.email.value;
        final server = account.server.value;
        final last = sync.lastSynced.value;
        final error = sync.error.value;
        final confirmOwner = error is SyncAccountMismatch && error.legacyOwner;
        final syncing = sync.running.value;
        final status = switch ((syncing, error, last)) {
          (true, _, _) => s.syncing,
          (_, SyncAccountMismatch(legacyOwner: true), _) => s.syncConfirmOwner,
          (_, SyncAccountMismatch(), _) => s.syncOtherAccount,
          (_, SyncPartial(:final rejected), _) => s.syncPartial(rejected),
          (_, Object(), _) => s.syncFailed,
          (_, _, final DateTime at) => s.syncLast(
            Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context)),
          ),
          _ => s.syncNever,
        };
        return Column(
          children: [
            _Group(
              footnote: s.syncNote,
              children: [
                if (email == null) ...[
                  _Row(
                    icon: Icons.person_outline_rounded,
                    title: s.syncSignIn,
                    value: server == null
                        ? s.syncServerFirst
                        : s.syncSignInHint,
                    onTap: server == null
                        ? () => showServerSheet(context)
                        : () => showSignInSheet(context),
                  ),
                  if (server != null)
                    _Row(
                      icon: Icons.person_add_alt_outlined,
                      title: s.syncJoin,
                      value: s.syncJoinHint,
                      onTap: () => showJoinSheet(context),
                    ),
                ] else ...[
                  _Row(
                    icon: Icons.person_outline_rounded,
                    title: Account.nameIn(email),
                    value: status,
                    warn: error != null && !syncing,
                  ),
                  _Row(
                    icon: Icons.sync_rounded,
                    title: s.syncNow,
                    onTap: confirmOwner
                        ? () => _confirmSyncOwner(context)
                        : () => sync.run(retryRejected: true),
                  ),
                  if (account.admin.value)
                    _Row(
                      icon: Icons.person_add_alt_outlined,
                      title: s.syncMakeInvite,
                      value: s.syncMakeInviteHint,
                      onTap: () => _makeInvite(context),
                    ),
                ],
              ],
            ),
            _Group(
              children: [
                _Row(
                  icon: Icons.dns_outlined,
                  title: s.syncServer,
                  value: server ?? s.syncServerNone,
                  onTap: () => showServerSheet(context),
                ),
              ],
            ),
            if (email != null)
              _Group(
                children: [
                  _Row(
                    icon: Icons.logout_rounded,
                    title: s.syncSignOut,
                    value: s.syncSignOutHint,
                    onTap: account.signOut,
                  ),
                  _Row(
                    icon: Icons.delete_outline,
                    title: s.syncDelete,
                    danger: true,
                    onTap: () => _deleteAccount(context),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

Future<void> _confirmSyncOwner(BuildContext context) async {
  final session = Sync.instance.server;
  final email = Account.instance.email.value;
  if (session == null || email == null) return;
  final s = S.of(context);
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.syncConfirmOwner),
      content: Text(
        '${s.syncConfirmOwnerNote}\n\n${Account.nameIn(email)}\n'
        '${session.address}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(s.syncNow),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  try {
    await Account.instance.confirmLegacySync(session);
  } catch (_) {
    if (context.mounted) _say(context, s.syncUnreachable);
  }
}

/// Makes an invite and shows its link, to be copied and sent.
Future<void> _makeInvite(BuildContext context) async {
  final s = S.of(context);
  final String link;
  try {
    link = await Account.instance.makeInvite();
  } catch (_) {
    if (context.mounted) _say(context, s.syncUnreachable);
    return;
  }
  if (!context.mounted) return;
  await showAppDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.syncMakeInvite),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            link,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          Text(s.syncInviteMade),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s.cancel)),
        FilledButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (ctx.mounted) Navigator.pop(ctx);
            if (context.mounted) _say(context, s.syncCopied);
          },
          child: Text(s.syncCopy),
        ),
      ],
    ),
  );
}

Future<void> _deleteAccount(BuildContext context) async {
  final s = S.of(context);
  final ok = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s.syncDeleteQuestion),
      content: Text(s.syncDeleteNote),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(s.delete),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await Account.instance.deleteAccount();
  } catch (_) {
    if (context.mounted) _say(context, s.syncUnreachable);
  }
}

List<Widget> _backup(BuildContext context, SettingsProvider settings, S s) => [
  _Group(
    footnote: s.backupNote,
    children: [
      _Row(
        icon: Icons.save_alt_rounded,
        title: s.backupSave,
        value: s.backupSaveHint,
        onTap: () => _saveBackup(context),
      ),
      _Row(
        icon: Icons.copy_all_outlined,
        title: s.backupImport,
        onTap: () => _importBackup(context),
      ),
      _Row(
        icon: Icons.settings_backup_restore_rounded,
        title: s.backupRestore,
        value: s.backupRestoreHint,
        onTap: () => _restoreBackup(context),
      ),
    ],
  ),
  _Group(
    footnote: settings.autoBackup > 0 ? s.backupAutoNote : null,
    children: [
      _Row(
        icon: Icons.update_rounded,
        title: s.backupAuto,
        value: _autoBackupNames(s)[settings.autoBackup],
        onTap: () => _chooseAutoBackup(context, settings),
      ),
      if (settings.autoBackup > 0)
        _Row(
          icon: Icons.folder_outlined,
          title: s.backupFolder,
          value: settings.autoBackupFailed
              ? s.backupAutoFailed
              : settings.backupFolderName,
          warn: settings.autoBackupFailed,
          onTap: () => _chooseBackupFolder(context, settings),
        ),
    ],
  ),
];

Map<int, String> _autoBackupNames(S s) => {
  0: s.backupAutoOff,
  1: s.backupDaily,
  7: s.backupWeekly,
};

/// Turning it on asks for the folder first, when there is none yet: with
/// nowhere to write, a switch left on would be a backup that never happens.
Future<void> _chooseAutoBackup(
  BuildContext context,
  SettingsProvider settings,
) async {
  final s = S.of(context);
  final days = await choose(
    context,
    title: s.backupAuto,
    selected: settings.autoBackup,
    options: [
      for (final MapEntry(key: days, value: name) in _autoBackupNames(
        s,
      ).entries)
        Option(days, name),
    ],
  );
  if (days == null || days == settings.autoBackup || !context.mounted) return;
  final first = settings.autoBackup == 0 && days > 0;
  if (first && settings.backupFolder == null) {
    if (!await _pickBackupFolder(context, settings)) return;
  }
  await settings.setAutoBackup(days);
  // One now, so the folder is seen to fill.
  if (first) await Backup.autoIfDue(settings, now: true);
}

Future<void> _chooseBackupFolder(
  BuildContext context,
  SettingsProvider settings,
) async {
  if (await _pickBackupFolder(context, settings)) {
    await Backup.autoIfDue(settings, now: true);
  }
}

/// False if no folder was chosen.
Future<bool> _pickBackupFolder(
  BuildContext context,
  SettingsProvider settings,
) async {
  final s = S.of(context);
  final ({String uri, String name})? folder;
  try {
    folder = await Backup.chooseFolder();
  } on BackupException {
    if (context.mounted) _say(context, s.backupNotSaved);
    return false;
  }
  if (folder == null) return false;
  await settings.setBackupFolder(folder.uri, folder.name);
  return true;
}

String _backupProblem(S s, BackupProblem problem) => switch (problem) {
  BackupProblem.notCaldo => s.backupNotCaldo,
  BackupProblem.newer => s.backupNewer,
  BackupProblem.unreadable => s.backupUnreadable,
};

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<void> _saveBackup(BuildContext context) async {
  final s = S.of(context);
  final bool saved;
  try {
    saved = await Backup.save(context.read<SettingsProvider>());
  } on BackupException {
    if (context.mounted) _say(context, s.backupNotSaved);
    return;
  }
  if (saved && context.mounted) _say(context, s.backupSaved);
}

/// Reads the file first and says what is in it before anything is
/// replaced: a restore cannot be taken back, and the date and the count are
/// how a wrong file is caught.
Future<void> _restoreBackup(BuildContext context) async {
  final s = S.of(context);
  final Backup? backup;
  try {
    backup = await Backup.open();
  } on BackupException catch (e) {
    if (context.mounted) _say(context, _backupProblem(s, e.problem));
    return;
  }
  final opened = backup;
  if (opened == null) return;
  try {
    if (!context.mounted) return;
    final files = opened.attachmentPreview();
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.restoreQuestion),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.restoreWarning(
                day: Dates.dayDate(opened.savedAt),
                tasks: opened.taskCount,
                groups: opened.groupCount,
              ),
            ),
            if (files.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final (name: name, state: state) in files)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    s.backupFile(name, switch (state) {
                      BackupFileState.bundled => s.backupFileBundled,
                      BackupFileState.onDevice => s.backupFileLocal,
                      BackupFileState.missing => s.backupFileMissing,
                    }),
                  ),
                ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.restore),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final vault = context.read<VaultProvider>();
    await opened.restore(
      context.read<SettingsProvider>(),
      context.read<TaskProvider>(),
    );
    await vault.reload();
    // In the restored language, which may not be the one the tap was made in.
    if (context.mounted) _say(context, S.current.restored(opened.taskCount));
  } on BackupException catch (e) {
    if (context.mounted) _say(context, _backupProblem(s, e.problem));
  } finally {
    await opened.close();
  }
}

Future<void> _importBackup(BuildContext context) async {
  final s = S.of(context);
  final account = Account.instance;
  final destination = account.backupDestination;
  if (destination == null) {
    _say(context, s.backupImportAccount);
    return;
  }
  Backup? opened;
  try {
    opened = await Backup.open();
    if (opened == null || !context.mounted) return;
    final copy = opened.prepareImport();
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.backupImport),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              s.backupImportDestination(destination.login, destination.server),
            ),
            const SizedBox(height: 12),
            Text(
              s.backupImportCounts(
                copy.tasks,
                copy.groups,
                Dates.dayDate(opened!.savedAt),
              ),
            ),
            Text(s.backupImportFiles(copy.files, copy.skippedFiles)),
            const SizedBox(height: 12),
            Text(s.backupImportScope),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.backupImport),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final tasks = context.read<TaskProvider>();
    final result = await account.importBackup(copy, destination);
    if (result == BackupCopyResult.copied) await tasks.reloadImported();
    if (context.mounted) {
      _say(context, switch (result) {
        BackupCopyResult.copied => s.backupImportDone,
        BackupCopyResult.alreadyCopied => s.backupImportAlready,
        BackupCopyResult.wrongAccount => s.backupImportAccount,
      });
    }
  } on BackupException catch (e) {
    if (context.mounted) _say(context, _backupProblem(s, e.problem));
  } on StateError {
    if (context.mounted) _say(context, s.backupImportAccount);
  } finally {
    await opened?.close();
  }
}

/// Whether tasks are announced, and when.
List<Widget> _reminders(
  BuildContext context,
  SettingsProvider settings,
  S s,
) => [
  _Group(
    children: [
      _SwitchRow(
        icon: Icons.notifications_none,
        title: s.remindWhenDue,
        hint: settings.reminders ? s.remindOn : s.remindOff,
        value: settings.reminders,
        onChanged: (on) async {
          // Permission is asked for the first time they are turned on — a
          // notification nobody has agreed to is dropped, and silently,
          // which looks exactly like a broken reminder. Saving is all that
          // is needed after that: the scheduler re-sets what is standing
          // against the settings it is handed.
          if (on) await Reminders.instance.requestPermission();
          await settings.update(reminders: on);
        },
      ),
    ],
  ),
  if (settings.reminders)
    _Group(
      children: [
        // How far ahead a timed task is announced when it does not say for
        // itself; a task can still choose its own.
        _Row(
          icon: Icons.alarm,
          title: s.timedTasks,
          value: _capital(Dates.lead(settings.reminderLead)),
          onTap: () async {
            const leads = SettingsProvider.leads;
            final lead = await choose(
              context,
              title: s.timedTasks,
              selected: leads.contains(settings.reminderLead)
                  ? settings.reminderLead
                  : leads.first,
              options: [
                for (final lead in leads)
                  Option(lead, _capital(Dates.lead(lead))),
              ],
            );
            if (lead != null) settings.update(reminderLead: lead);
          },
        ),
        _Row(
          icon: Icons.wb_sunny_outlined,
          title: s.allDayTasks,
          value: Dates.clock(settings.reminderTime, h24: settings.use24Hour),
          onTap: () async {
            final picked = await showAppTimePicker(
              context: context,
              initial: settings.reminderTime,
            );
            if (picked == null) return;
            await settings.update(
              reminderMinutes: picked.hour * 60 + picked.minute,
            );
          },
        ),
      ],
    ),
  // Taking the whole screen is for a locked phone.
  if (settings.reminders && !onDesktop)
    _Group(
      children: [
        _SwitchRow(
          icon: Icons.fullscreen_rounded,
          title: s.fullScreenReminders,
          hint: settings.fullScreenReminders ? s.fullScreenOn : s.fullScreenOff,
          value: settings.fullScreenReminders,
          onChanged: (on) async {
            if (on) await Reminders.instance.requestFullScreen();
            await settings.update(fullScreenReminders: on);
          },
        ),
      ],
    ),
];

/// [text] with a capital first letter, for a phrase made to run on in a
/// sentence ("at the time") standing on a line of its own.
String _capital(String text) => text.isEmpty
    ? text
    : Characters(text).first.toUpperCase() + Characters(text).skip(1).string;

/// A section with its rows on one panel and an optional label and footnote.
class _Group extends StatelessWidget {
  final String? label;
  final List<Widget> children;
  final String? footnote;

  const _Group({this.label, required this.children, this.footnote});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, label == null ? 10 : 18, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label != null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: SectionLabel(label!),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SurfaceBox(
              colour: p.panel,
              surface: Surface.panel,
              child: Material(
                type: MaterialType.transparency,
                child: Column(children: children),
              ),
            ),
          ),
          if (footnote != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                footnote!,
                style: TextStyle(color: p.faint, fontSize: 12.5, height: 1.4),
              ),
            ),
        ],
      ),
    );
  }
}

/// A row of a section: an icon, what the row is, and under it what it is
/// set to. A tap does what the row is for.
class _Row extends StatelessWidget {
  final IconData? icon;

  /// Drawn in the icon's place, when the row has something of its own.
  final Widget? leading;
  final String title;

  /// What the row is set to, or what it does.
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Drawn in red, for the one thing here that cannot be taken back.
  final bool danger;

  /// The value in red, for a setting that is not doing what it says.
  final bool warn;

  /// Lifted, as the page open beside the list in a desktop's wide window.
  final bool selected;

  const _Row({
    this.icon,
    this.leading,
    required this.title,
    this.value,
    this.trailing,
    this.onTap,
    this.danger = false,
    this.warn = false,
    this.selected = false,
  });

  /// Where the titles start, from the panel's edge.
  static const textStart = 16.0 + 24 + 16;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final colour = danger ? AppColors.overdue : null;
    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected ? p.field : null,
        constraints: const BoxConstraints(minHeight: 58),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 10, trailing == null ? 12 : 8, 10),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child:
                    leading ?? Icon(icon, size: 21, color: colour ?? p.muted),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colour ?? p.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (value != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        value!,
                        style: TextStyle(
                          color: warn ? AppColors.overdue : p.muted,
                          fontSize: 13,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing ??
                  (onTap == null || danger
                      ? const SizedBox.shrink()
                      : Icon(Icons.chevron_right, size: 20, color: p.faint)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row with a switch, which the whole row flips.
class _SwitchRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({
    required this.icon,
    required this.title,
    this.hint,
    required this.value,
    this.enabled = true,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return _Row(
      icon: icon,
      title: title,
      value: hint,
      onTap: enabled ? () => onChanged(!value) : null,
      // Shrunk to its own size: the whole row is the tap target, and the
      // switch's padding to 48 points made every row with one taller than
      // the rows without.
      trailing: Switch(
        value: value,
        onChanged: enabled ? onChanged : null,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// The accent swatches, under their name, in the row's own column.
class _AccentPicker extends StatelessWidget {
  final String title;
  final AppAccent selected;
  final ValueChanged<AppAccent> onChanged;

  const _AccentPicker({
    required this.title,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 24,
                child: Icon(Icons.palette_outlined, size: 21, color: p.muted),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Text(
                  title,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.only(left: _Row.textStart - 16),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final accent in AppAccent.presets)
                  _Swatch(
                    accent: accent,
                    isSelected: accent.id == selected.id,
                    onTap: () => onChanged(accent),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  final AppAccent accent;
  final bool isSelected;
  final VoidCallback onTap;

  const _Swatch({
    required this.accent,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          gradient: accent.gradient,
          shape: BoxShape.circle,
          border: Border.all(
            color: isSelected ? p.text : Colors.transparent,
            width: 2,
          ),
        ),
        child: isSelected
            ? const Icon(Icons.check, color: Colors.white, size: 18)
            : null,
      ),
    );
  }
}

/// The phone's calendars, each ticked to have its events shown. A holidays
/// calendar is the one most worth unticking: Caldo marks those itself.
class _CalendarPicker extends StatefulWidget {
  final Set<String> hidden;
  final ValueChanged<Set<String>> onChanged;

  const _CalendarPicker({required this.hidden, required this.onChanged});

  @override
  State<_CalendarPicker> createState() => _CalendarPickerState();
}

class _CalendarPickerState extends State<_CalendarPicker> {
  late final Future<List<DeviceCalendar>> _calendars =
      DeviceCalendars.calendars();

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return FutureBuilder<List<DeviceCalendar>>(
      future: _calendars,
      builder: (context, snapshot) {
        final calendars = snapshot.data ?? const <DeviceCalendar>[];
        if (snapshot.connectionState == ConnectionState.done &&
            calendars.isEmpty) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(_Row.textStart, 14, 16, 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                S.of(context).noCalendars,
                style: TextStyle(color: p.faint, fontSize: 13),
              ),
            ),
          );
        }
        return Column(
          children: [
            for (final calendar in calendars)
              _Row(
                leading: Align(
                  child: _CalendarTick(
                    color: calendar.color,
                    on: !widget.hidden.contains(calendar.id),
                  ),
                ),
                title: calendar.name,
                value:
                    calendar.account.isNotEmpty &&
                        calendar.account != calendar.name
                    ? calendar.account
                    : null,
                trailing: const SizedBox.shrink(),
                onTap: () {
                  final hidden = {...widget.hidden};
                  if (!hidden.remove(calendar.id)) {
                    hidden.add(calendar.id);
                  }
                  widget.onChanged(hidden);
                },
              ),
          ],
        );
      },
    );
  }
}

/// A calendar's tick, in the calendar's own colour, as a task's tick is in
/// the task's.
class _CalendarTick extends StatelessWidget {
  final Color color;
  final bool on;

  const _CalendarTick({required this.color, required this.on});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: on ? color : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color, width: 1.6),
      ),
      child: on ? const CustomPaint(painter: CheckMark(progress: 1)) : null,
    );
  }
}

class _CheckUpdates extends StatefulWidget {
  final bool hasUpdate;

  const _CheckUpdates({required this.hasUpdate});

  @override
  State<_CheckUpdates> createState() => _CheckUpdatesState();
}

class _CheckUpdatesState extends State<_CheckUpdates> {
  bool _checking = false;
  UpdateCheck? _result;

  Future<void> _check() async {
    setState(() => _checking = true);
    final result = await Updates.instance.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final value = _checking
        ? s.checkingUpdates
        : switch (_result) {
            UpdateCheck.available when widget.hasUpdate => s.updateReady,
            UpdateCheck.current when !widget.hasUpdate => s.upToDate,
            UpdateCheck.failed => s.updateCheckFailed,
            UpdateCheck.busy => s.updateInProgress,
            _ => null,
          };
    return _Row(
      icon: Icons.refresh_rounded,
      title: s.checkForUpdates,
      value: value,
      warn: !_checking && _result == UpdateCheck.failed,
      onTap: _checking ? null : _check,
    );
  }
}

/// A newer release — the way to it while the prompt is put off.
class _UpdateRow extends StatelessWidget {
  final Update update;

  const _UpdateRow({required this.update});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return _Row(
      icon: Icons.download_rounded,
      title: s.updateOut(update.version),
      value: update.urgent ? s.updateImportantLine : s.whatsNew,
      warn: update.urgent,
      onTap: () => Updates.instance.offered.value = update,
    );
  }
}

/// The app's name and the version installed, so a report of something
/// wrong can say which build it was seen on.
class _Version extends StatefulWidget {
  const _Version();

  @override
  State<_Version> createState() => _VersionState();
}

class _VersionState extends State<_Version> {
  late final Future<String?> _installed = Updates.instance.installed();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _installed,
      builder: (context, snapshot) => _Row(
        icon: Icons.info_outline,
        title: 'Caldo',
        value: snapshot.data == null
            ? null
            : S.of(context).version(snapshot.data!),
      ),
    );
  }
}
