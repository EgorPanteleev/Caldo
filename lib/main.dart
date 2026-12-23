import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'l10n/strings.dart';
import 'providers/events_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/task_provider.dart';
import 'providers/vault_provider.dart';
import 'screens/home_screen.dart';
import 'screens/send_recording.dart';
import 'services/account.dart';
import 'services/agents.dart';
import 'services/app_startup.dart';
import 'services/attachments.dart';
import 'services/background.dart';
import 'services/chat_cache.dart';
import 'services/desktop.dart';
import 'services/device_calendars.dart';
import 'services/recording.dart';
import 'services/reminders.dart';
import 'services/sync.dart';
import 'services/today_widget.dart';
import 'services/updates.dart';
import 'theme/app_theme.dart';
import 'theme/look.dart';
import 'theme/tweaks.dart';
import 'utils/platform.dart';
import 'widgets/background_surface.dart';
import 'widgets/desk.dart';
import 'widgets/perf_hud.dart';
import 'widgets/popups.dart';
import 'widgets/quick_add_bar.dart';
import 'widgets/recording_overlay.dart';
import 'widgets/theme_switcher.dart';
import 'widgets/update_prompt.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (defaultTargetPlatform == TargetPlatform.android) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  // On a desktop the app finds its own directories and database, which on
  // a phone the activity and sqflite's plugin do — before anything below
  // reads either.
  if (onDesktop) await Desktop.start();
  final acceptance = onDesktop ? Desktop.updateAcceptance : null;
  // Every language's month and weekday names, for the dates in Russian.
  await initializeDateFormatting();
  final startup = AppStartup(
    recoverSettings: SettingsProvider.recoverBackupSettings,
    initReminders: () => Reminders.instance.init(),
    takeReminderLaunch: () => Reminders.instance.takeLaunch(),
    listenToKeyboard: () {
      if (!onDesktop) KeyboardGap.instance.listen();
    },
    enableUpdates: () => Updates.instance.enable(),
    bindForeground: () {
      ChatHistoryCache.enable();
      if (!onDesktop) TodayWidget.enable();
      Background.listen();
      Sync.instance.onChanged = () => Background.changed.value++;
    },
    enableAccount: () =>
        Account.instance.enable(refreshDates: Background.refreshDates),
    enableTaskDispatches: () => Agents.instance.enableTaskDispatches(),
    enableDeviceCalendars: () {
      if (!onDesktop) DeviceCalendars.enable();
    },
    prepareAttachments: () => Attachments.instance.enable(),
    sweepAttachments: () => Attachments.instance.sweep(),
    refreshAgenda: () => Background.changed.value++,
    checkUpdates: () => unawaited(Updates.instance.look()),
  );
  await startup.beforeFirstFrame(trial: acceptance != null);
  // Read before the first frame: the app has to open on the right screen,
  // not open on Schedule and swap a frame later. It is one small read, and
  // the provider reads the rest for itself once it is up.
  final start = await SettingsProvider.storedStartScreen();
  // An admin's colours, for the same reason: the first frame in them, not
  // in stock ones a moment before.
  await Tweaks.instance.load();
  // Whether Debug's record button is over every screen.
  await Recording.instance.load();
  // A recording stopped asks where it goes, over whatever is open.
  Recording.instance.onKept = () async {
    final context = CaldoApp._navigator.currentState?.overlay?.context;
    if (context == null) return Recording.instance.share().then((_) {});
    await sendRecording(context);
  };
  runApp(CaldoApp(start: start));
  if (acceptance != null) {
    // The full shell renders during the trial, with SQLite covered by the
    // supervisor's snapshot. Start work outside that snapshot after commit.
    unawaited(startup.afterTrialAcceptance(acceptance));
  }
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => Updates.instance.takeNotificationAction(),
  );
}

class CaldoApp extends StatelessWidget {
  /// The app's navigator, for Escape to go back through on a desktop.
  static final _navigator = GlobalKey<NavigatorState>();

  /// The screen to open on, read from storage before the app was built.
  final AppScreen start;

  const CaldoApp({super.key, this.start = AppScreen.schedule});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
        // The agenda is loaded here rather than waiting for the screen that
        // shows it: the reminders are set from it, and they should be in place
        // whichever screen the app happens to open on.
        //
        // Whether done tasks are drawn is Settings', and is handed over from
        // the first build on, not only once it is switched there.
        ChangeNotifierProxyProvider<SettingsProvider, TaskProvider>(
          create: (_) => TaskProvider()
            ..loadLists()
            ..start(),
          update: (_, settings, tasks) =>
              tasks!..setShowCompleted(settings.showCompleted),
        ),
        // The vault, which reads nothing until its screen is first shown.
        ChangeNotifierProvider(create: (_) => VaultProvider()),
        // The phone's own calendars, read as Settings says.
        ChangeNotifierProxyProvider<SettingsProvider, EventsProvider>(
          create: (_) => EventsProvider(),
          update: (_, settings, events) => events!
            ..configure(
              on: settings.showDeviceEvents,
              hidden: settings.hiddenCalendars,
            ),
        ),
      ],
      child: ListenableBuilder(
        listenable: Listenable.merge([Tweaks.instance, PerfHud.graphs]),
        // Only what the app as a whole is drawn with: a Consumer here had
        // every switch in Settings rebuild every screen there is.
        builder: (context, _) =>
            Selector<
              SettingsProvider,
              ({
                AppAccent accent,
                Look look,
                ThemeMode themeMode,
                Locale? locale,
                bool use24Hour,
              })
            >(
              selector: (_, s) => (
                accent: s.accent,
                look: s.look,
                themeMode: s.themeMode,
                locale: s.locale,
                use24Hour: s.use24Hour,
              ),
              builder: (context, settings, _) => MaterialApp(
                title: 'Caldo',
                debugShowCheckedModeBanner: false,
                showPerformanceOverlay: PerfHud.graphsDrawn,
                theme: AppTheme.light(settings.accent, look: settings.look),
                darkTheme: AppTheme.dark(settings.accent, look: settings.look),
                themeMode: settings.themeMode,
                locale: settings.locale,
                supportedLocales: S.supported,
                localizationsDelegates: const [
                  S.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                // Theme changes apply instantly; ThemeSwitcher animates the switch
                // as a cross-fade for a perfectly smooth transition.
                themeAnimationDuration: Duration.zero,
                scrollBehavior: onDesktop ? const DesktopScrolling() : null,
                // The clock Settings names goes in where every widget can read it,
                // and where reading it has the widget redrawn when it changes.
                builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
                  // Let the screen's background show through the system bars.
                  value: _barsOn(Theme.of(context)),
                  // Settings › Debug's recording and numbers, over everything,
                  // the urgent update's wall included.
                  child: RecordingOverlay(
                    child: PerfHud(
                      child: MediaQuery(
                        data: MediaQuery.of(
                          context,
                        ).copyWith(alwaysUse24HourFormat: settings.use24Hour),
                        child: ThemeSwitcher(
                          // Every snack bar on the menus' surface: the one
                          // messenger each screen finds, over the navigator.
                          child: AppMessenger(
                            child: ValueListenableBuilder<Update?>(
                              valueListenable: Updates.instance.offered,
                              // An urgent update takes the navigator's place, and
                              // everything on it goes: the app is not to be used again
                              // until the update is in, and it starts afresh then.
                              builder: (context, update, child) =>
                                  update != null && update.urgent
                                  ? UpdateWall(update: update)
                                  : UpdatePrompt(
                                      update: update,
                                      navigator: _navigator,
                                      child: child!,
                                    ),
                              child: onDesktop
                                  ? DeskScope(
                                      navigator: _navigator,
                                      builder: (context, wide) => DeskKeys(
                                        navigator: _navigator,
                                        wide: wide,
                                        // A window too narrow for the desktop's layout is
                                        // the phone's app, at a phone's width.
                                        child: PhoneWide(
                                          on: !wide,
                                          child: child!,
                                        ),
                                      ),
                                    )
                                  : child!,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                navigatorObservers: [
                  if (onDesktop) DeskScope.observer,
                  Recording.routes,
                ],
                navigatorKey: _navigator,
                home: HomeScreen(start: start),
              ),
            ),
      ),
    );
  }
}

SystemUiOverlayStyle _barsOn(ThemeData theme) {
  final dark = theme.brightness == Brightness.dark;
  final icons = dark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: icons,
    statusBarBrightness: theme.brightness,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarContrastEnforced: false,
    systemNavigationBarIconBrightness: icons,
    systemNavigationBarDividerColor: Colors.transparent,
  );
}

/// Keeps the app to the width of a large phone, in the middle of a window
/// made a little wider than that — one wider still gets the desktop's own
/// layout (`Desk`).
///
/// Every screen here is laid out for a phone held upright, and a window can
/// be made any shape: stretched, the tab bar was a pill a metre long and a
/// task's card a stripe from one edge to the other.
///
/// The same widgets whatever the width, so nothing under it loses its
/// state as the window is dragged past [width]; and the window's size is
/// handed down as the column's, for whatever measures itself against "the
/// screen".
class PhoneWide extends StatelessWidget {
  /// Off for the wide layout, which has the whole window. Still in the tree
  /// then, so the navigator under it stays where it is as the layout
  /// changes.
  final bool on;
  final Widget child;

  const PhoneWide({super.key, this.on = true, required this.child});

  static const width = 640.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final width = on ? PhoneWide.width : double.infinity;
    return _WindowGround(
      colour: SurfaceBox.groundColourOf(context),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          // Each route already paints its own Screens surface. The outer
          // ground is visible only when the phone column leaves gutters.
          if (media.size.width > width)
            Positioned.fill(
              child: SurfaceBox(
                colour: AppTheme.of(context).bg,
                child: const SizedBox.expand(),
              ),
            ),
          Center(
            // The menu slides in from beyond the app's edge, and stays beyond
            // it until it does.
            child: ClipRect(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: width),
                child: MediaQuery(
                  data: media.copyWith(
                    size: Size(
                      media.size.width < width ? media.size.width : width,
                      media.size.height,
                    ),
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WindowGround extends StatefulWidget {
  const _WindowGround({required this.colour, required this.child});

  final Color colour;
  final Widget child;

  @override
  State<_WindowGround> createState() => _WindowGroundState();
}

class _WindowGroundState extends State<_WindowGround> {
  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_WindowGround oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.colour != oldWidget.colour) _sync();
  }

  void _sync() {
    if (!onDesktop) return;
    final ground = HSLColor.fromColor(widget.colour);
    final strip = ground.withLightness((ground.lightness + 0.035).clamp(0, 1));
    final argb = strip.toColor().toARGB32();
    // At this luminance black and white have equal contrast against the strip.
    final lightControls = Color(argb).computeLuminance() <= 0.179;
    unawaited(
      Desktop.setWindowGround(
        rgb: argb & 0xFFFFFF,
        lightControls: lightControls,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// How the app scrolls under a mouse: as it does under a finger.
///
/// Left to itself Flutter gives a desktop a scrollbar down every list —
/// the clock's wheels and the row of groups among them — and takes a drag
/// of the mouse for the start of a selection rather than a scroll, which
/// would leave the month, the days under it and the board's lanes with no
/// way to be turned: they have no arrows, they are swiped.
class DesktopScrolling extends MaterialScrollBehavior {
  const DesktopScrolling();

  @override
  Set<PointerDeviceKind> get dragDevices => PointerDeviceKind.values.toSet();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}
