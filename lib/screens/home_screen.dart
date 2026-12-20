import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../db/database.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/account.dart';
import '../services/agents.dart';
import '../services/backup.dart';
import '../services/reminders.dart';
import '../services/sync.dart';
import '../services/today_widget.dart';
import '../services/updates.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/glass.dart';
import '../widgets/quick_add_bar.dart' show BarFoot, BarRoom, KeyboardGap;
import '../widgets/selection.dart';
import '../widgets/task_card.dart' show CardsCopy;
import '../widgets/task_views.dart';
import '../widgets/sign_in_sheet.dart' show showJoinSheet;
import '../widgets/tick_off.dart' show UndoSlot, withdrawUndo;
import 'agents_screen.dart';
import 'board_screen.dart';
import 'calendar_screen.dart';
import 'desk_shell.dart';
import 'done_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'task_edit_screen.dart';
import 'tasks_screen.dart';
import 'vault_screen.dart';

/// Top-level shell: whichever screen is open, and the way between them —
/// a bar of four tabs floating along the foot; and in a desktop's wide
/// window a sidebar down the left, with a task's form in a panel down the
/// right (`Desk`, `DeskSidebar`, `DeskFormPanel`).
///
/// A menu behind a button at the top left came first; the bar was asked
/// for after the user saw one they liked ("i strongly like bottoms like
/// this", of a floating pill of tabs), and for a while the two were a
/// choice in Settings. Six tabs then read as "overwhelmed", so Schedule,
/// the board and Done went under one tab as views of the same tasks
/// ([taskViews]), switched between by their names in the header, and the
/// menu went.
class HomeScreen extends StatefulWidget {
  /// Which screen to open on. Only read as the shell is built: changing the
  /// setting is about the next launch, and a screen that jumped out from
  /// under the setting being changed would be startling.
  final AppScreen start;

  const HomeScreen({super.key, this.start = AppScreen.schedule});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

const _tabMotionTime = Duration(milliseconds: 240);
const _tabMotionCurve = Curves.easeOutCubic;

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  // The pages are in the order of [AppScreen], Settings after them.
  late int _index = widget.start.index;

  /// The task view last on show, which the Tasks tab goes back to: someone
  /// who works from the board should not be put on Schedule every time.
  late int _lastView = taskViews.contains(widget.start)
      ? widget.start.index
      : AppScreen.schedule.index;

  // Each under a key of its own, so a screen keeps its state — the day
  // picked, how far it is scrolled — when a window dragged wider or narrower
  // moves it from one layout into the other.
  late final List<Widget> _pages = [
    for (final page in [
      const TasksScreen(),
      const CalendarScreen(),
      BoardScreen(shown: _boardShown),
      DoneScreen(shown: _doneShown),
      VaultScreen(shown: _vaultShown, visible: _vaultVisible),
      AgentsScreen(shown: _agentsShown),
      const SettingsScreen(),
    ])
      KeyedSubtree(key: GlobalKey(), child: page),
  ];

  /// What the two screens with a field lend the bar: their field, for the
  /// plus, and their Undo and selection, for the bar's place. The agents
  /// lend it only the plus, for a new chat.
  final _feet = {
    AppScreen.schedule.index: BarFoot(),
    AppScreen.calendar.index: BarFoot(),
    AppScreen.agents.index: BarFoot(),
  };

  BarFoot? get _foot => _feet[_index];

  /// The copy of the screen the heads, the bar and the plus share.
  final _shellCopy = BackdropKey();

  /// A page told the room the bar takes at its foot ([BarRoom]). Every
  /// page runs on under the bar, so what scrolls is seen through its
  /// frosting, and leaves that much room at the end of its scroll; the two
  /// with a field rest it in the bar's room too.
  Widget _room(int i, double gestureInset) => BarRoom(
    height: BarRoom.room + gestureInset,
    gestureInset: gestureInset,
    foot: _feet[i],
    child: _behind(i, _pages[i]),
  );

  /// Only the selected screen runs its own animations, even while the old
  /// screen is sliding away.
  Widget _behind(int i, Widget page) =>
      TickerMode(enabled: i == _index, child: page);

  late final AnimationController _tabMotion;
  late final _tabProgress = _tabMotion.drive(
    CurveTween(curve: _tabMotionCurve),
  );

  // The screens on the move share one translation, in widths of the pane.
  // Keep the part already in view when a second tap redirects the slide.
  Map<int, double> _slideStarts = const {};
  double _slideBy = 0;

  double? _tabPosition(int page) {
    if (_slideStarts.isEmpty) return page == _index ? 0 : null;
    final start = _slideStarts[page];
    return start == null ? null : start + _slideBy * _tabProgress.value;
  }

  static const _navigationOrder = [...taskViews, ...standaloneTabs];

  void _slideTo(int page) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _tabMotion.stop();
      _slideStarts = const {};
      return;
    }

    int place(int i) => i == AppScreen.values.length
        ? i
        : _navigationOrder.indexOf(AppScreen.values[i]);
    final step = place(page) > place(_index) ? 1.0 : -1.0;
    final visible = <int, double>{
      for (var i = 0; i < _pages.length; i++)
        i: ?switch (_tabPosition(i)) {
          final x? when x.abs() < 1 => x,
          _ => null,
        },
    };
    // A destination outside the pane starts just beyond the visible strip.
    final edge = visible.values.reduce((a, b) => a * step > b * step ? a : b);
    final start = visible.putIfAbsent(page, () => edge + step);
    _slideStarts = visible;
    _slideBy = -start;
    _tabMotion.forward(from: 0);
  }

  void _tabMotionStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _slideStarts = const {};
    _followVaultVisibility();
  }

  void _followVaultVisibility() {
    if (_index == _vault || _slideStarts.containsKey(_vault)) {
      _vaultVisible.value = true;
    } else if (_vaultVisible.value) {
      // Android can allow captures again once the last Vault frame is gone.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _index != _vault && !_slideStarts.containsKey(_vault)) {
          _vaultVisible.value = false;
        }
      });
    }
  }

  Widget _tabPane(List<Widget> pages) => AnimatedBuilder(
    animation: _tabMotion,
    builder: (context, _) => ClipRect(
      clipBehavior: _slideStarts.isEmpty ? Clip.none : Clip.hardEdge,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < pages.length; i++)
            _tabPage(i, pages[i], _tabPosition(i)),
        ],
      ),
    ),
  );

  Widget _tabPage(int i, Widget page, double? x) => Offstage(
    offstage: x == null || x.abs() >= 1,
    child: FractionalTranslation(
      translation: Offset(x ?? 0, 0),
      child: ExcludeSemantics(
        excluding: i != _index,
        child: ExcludeFocus(
          excluding: i != _index,
          child: IgnorePointer(ignoring: i != _index, child: page),
        ),
      ),
    ),
  );

  /// The plus above the bar brings up the screen's field on the keyboard;
  /// held, it is the full form. It is only there on the two screens with a
  /// field, and on the agents', where it starts a new chat.
  void _add() {
    // The native keyboard carry measures the field in window coordinates.
    // Bring it into place before it takes its picture.
    if (_tabMotion.isAnimating) _tabMotion.value = 1;
    _foot?.open?.call();
  }

  void _addInFull() => _foot?.form?.call();

  /// Whether the board and Done are the screen on show, which is when each
  /// reads what it draws — and the vault, which asks for a fingerprint
  /// on selection and keeps capture disabled until its exit slide clears.
  late final _boardShown = ValueNotifier<bool>(_index == _board);
  late final _doneShown = ValueNotifier<bool>(_index == _done);
  late final _vaultShown = ValueNotifier<bool>(_index == _vault);
  late final _vaultVisible = ValueNotifier<bool>(_index == _vault);
  late final _agentsShown = ValueNotifier<bool>(_index == _agentsPage);

  static final _board = AppScreen.board.index;
  static final _done = AppScreen.done.index;
  static final _vault = AppScreen.vault.index;
  static final _agentsPage = AppScreen.agents.index;

  @override
  void initState() {
    super.initState();
    _tabMotion = AnimationController(vsync: this, duration: _tabMotionTime)
      ..addStatusListener(_tabMotionStatus);
    // After the first frame rather than before it: the answer comes off the
    // network, and nothing on screen should wait for it.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => Updates.instance.look(),
    );
    TodayWidget.listen(
      _openFromWidget,
      invited: _openInvite,
      chat: _openChatFromPush,
      tab: _openWidgetTab,
    );
    // One that started the app is already waiting by the first frame.
    Reminders.opened.addListener(_openReminder);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openReminder());
    WidgetsBinding.instance.addObserver(this);
    _checkFullScreen();
    _waitForMidnight();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final settings = context.read<SettingsProvider>();
      Backup.autoIfDue(settings);
      if (!settings.hiddenScreens.contains(AppScreen.agents)) {
        Agents.instance.readAhead();
      }
    });
    DeskActions.instance
      ..newTask = _newTask
      ..search = _search
      ..show = _show
      ..onCalendar = _index == AppScreen.calendar.index;
  }

  /// A new task, from the sidebar or the keys: the form the screen on show
  /// would open — on the calendar's day, on today — or, where the screen has
  /// none of its own, one on today; the board's has no day, as its own plus
  /// gives it none.
  void _newTask() {
    final form = _foot?.form;
    if (form != null) return form();
    openTaskForm(
      context,
      initialDate: _index == _board ? null : dayOf(DateTime.now()),
    );
  }

  void _search() => openSearch(context);

  void _selectView(AppScreen view) => _select(view.index);

  /// The shortcut's original screen number, even when the sidebar groups
  /// the task views together. Settings is the seventh.
  void _show(int place) {
    final hidden = context.read<SettingsProvider>().hiddenScreens;
    if (place < AppScreen.values.length &&
        hidden.contains(AppScreen.values[place])) {
      return;
    }
    _select(place);
  }

  /// Escape on the form's panel closes it, as Cancel does — but with
  /// something typed and the caret still in a field, the first press only
  /// leaves the field: Escape is pressed out of habit, and a note is a lot
  /// to lose to one.
  void _escapeForm() {
    final panel = TaskPanel.instance;
    final typing = DeskKeys.typing;
    FocusManager.instance.primaryFocus?.unfocus();
    if (!(panel.dirty && typing)) panel.close();
  }

  /// Wakes the lists at the turn of the day, for an app left open across
  /// it; one left in the background is caught up on its return instead.
  Timer? _midnight;

  void _waitForMidnight() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () {
      context.read<TaskProvider>().catchUp();
      _waitForMidnight();
    });
  }

  /// Whether Android lets a reminder take the screen, once asked; asked on
  /// opening and on every return, since the way to allow it is a page in
  /// Android's settings, and coming back from it is a return.
  bool? _fullScreenAllowed;

  /// The offer to allow it has been closed for this opening.
  bool _fullScreenPutOff = false;

  Future<void> _checkFullScreen() async {
    final allowed = await Reminders.instance.canFullScreen();
    if (mounted && allowed != _fullScreenAllowed) {
      setState(() => _fullScreenAllowed = allowed);
    }
  }

  Future<void> _catchUp() async {
    final moved = await Reminders.instance.refreshZone();
    if (!mounted) return;
    _midnight?.cancel();
    _waitForMidnight();
    await context.read<TaskProvider>().catchUp(zoneChanged: moved == true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _checkFullScreen();
    Reminders.instance.recheckExact();
    _catchUp();
    Backup.autoIfDue(context.read<SettingsProvider>());
    // Another device may have changed things while this one was away.
    Sync.instance.run();
    // And a release may have come out.
    Updates.instance.look();
  }

  /// A reminder tapped with the phone in use opens its task, as a row of
  /// the widget does; over the lock screen the activity shows it itself.
  void _openReminder() {
    final id = Reminders.opened.value;
    if (id == null || !mounted) return;
    Reminders.opened.value = null;
    _openFromWidget(id);
  }

  /// An invite link opens the sheet that makes an account with it — unless
  /// this device is already signed in, when there is nothing for it to do.
  void _openInvite(String invite) {
    final account = Account.instance;
    if (account.email.value != null || account.server.value == null) return;
    // The link that started the app arrives before its first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      showJoinSheet(context, invite: Account.inviteIn(invite));
    });
  }

  /// A chat's notification opens the chat, over the Agents tab so Back
  /// lands among the chats — the tab shown, if it isn't hidden.
  void _openChatFromPush(String chat) {
    // The tap that started the app arrives before its first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      _show(_agentsPage);
      openChat(context, chat);
    });
  }

  void _openWidgetTab(String tab) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final hidden = context.read<SettingsProvider>().hiddenScreens;
      if (tab == 'schedule' || tab == 'tasks') {
        final views = taskViews.where((screen) => !hidden.contains(screen));
        if (views.isEmpty) return;
        Navigator.of(context).popUntil((route) => route.isFirst);
        _show(
          tab == 'schedule' && !hidden.contains(AppScreen.schedule)
              ? AppScreen.schedule.index
              : views.any((view) => view.index == _lastView)
              ? _lastView
              : views.first.index,
        );
        return;
      }
      final page = switch (tab) {
        'calendar' => AppScreen.calendar.index,
        'agents' => _agentsPage,
        _ => null,
      };
      if (page == null) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      _show(page);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// A row of the home-screen widget opens its task's form, and the
  /// widget's plus a new one on today, over whichever screen is showing —
  /// and over nothing else: a form left open from before is closed first.
  Future<void> _openFromWidget(int? id, [String? day]) async {
    final task = id == null ? null : await AppDatabase.instance.getTask(id);
    if (!mounted || (id != null && task == null)) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    await openTaskForm(
      context,
      task: task,
      initialDate: task == null
          ? CivilDate.tryParse(day)?.calendar ?? dayOf(DateTime.now())
          : null,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    Reminders.opened.removeListener(_openReminder);
    DeskActions.instance
      ..newTask = null
      ..search = null
      ..show = null;
    for (final foot in _feet.values) {
      foot.dispose();
    }
    _boardShown.dispose();
    _doneShown.dispose();
    _vaultShown.dispose();
    _vaultVisible.dispose();
    _agentsShown.dispose();
    _tabMotion.dispose();
    super.dispose();
  }

  /// Switch screens, refreshing the dated views so they stay correct across a
  /// midnight rollover or edits made from another one.
  ///
  /// What is picked out on a screen is put down on the way off it: the
  /// screens stay alive behind one another, and one left holding a selection
  /// would have back answer to it from out of sight.
  void _select(int i) {
    if (i == _index) return;
    Selection.dropAll();
    withdrawUndo();
    setState(() {
      _slideTo(i);
      _index = i;
      if (taskViews.any((v) => v.index == i)) _lastView = i;
    });
    _followVaultVisibility();
    _boardShown.value = i == _board;
    _doneShown.value = i == _done;
    _vaultShown.value = i == _vault;
    _agentsShown.value = i == _agentsPage;
    DeskActions.instance.onCalendar = i == AppScreen.calendar.index;
    final provider = context.read<TaskProvider>();
    if (i == AppScreen.schedule.index) provider.catchUp();
    if (i == AppScreen.calendar.index) provider.loadMonth(provider.month);
  }

  /// The screen back returns to before it leaves the app, as it does in an
  /// app with tabs along the foot: the one the app opened on, or the first
  /// one still in the app if that has since been taken out of it.
  int _home(Set<AppScreen> hidden) => !hidden.contains(widget.start)
      ? widget.start.index
      : AppScreen.values.firstWhere((s) => !hidden.contains(s)).index;

  /// The least a screen is squeezed to beside the form's panel. In a
  /// window with less to spare than that the panel lies over the screen
  /// instead of moving it aside.
  static const _leastBeside = 420.0;

  /// The shell in a desktop's wide window: the sidebar, the screen on show,
  /// and the form's panel over the screen's right edge.
  ///
  /// Every screen but the calendar is given the panel's width as room at
  /// its right while a form is open, so its cards stand beside the form
  /// rather than under it. The calendar keeps its width: the panel is as
  /// wide as the day down its right side and covers exactly that, and the
  /// month beside it does not move.
  ///
  /// The two screens with a field still hand over what their plus opens
  /// ([BarFoot]), for the sidebar's New task; with no bar's room to rest in
  /// (`BarRoom.height` nothing) the field itself stays at the foot of the
  /// screen.
  Widget _wide(AppPalette p, Widget banner, Set<AppScreen> hidden) {
    final panel = TaskPanel.instance;
    return ListenableBuilder(
      listenable: panel,
      builder: (context, _) => PopScope(
        canPop: !panel.isOpen,
        onPopInvokedWithResult: (didPop, _) {
          // What is picked out answers to Escape first, on its own.
          if (!didPop && !Selection.anyActive) _escapeForm();
        },
        child: AppScaffold(
          backgroundColor: p.bg,
          resizeToAvoidBottomInset: false,
          body: ScrollConfiguration(
            behavior: const WideScrolling(),
            child: Row(
              children: [
                DeskSidebar(
                  index: _index,
                  tasksTab: _tasksTab(hidden),
                  onSelected: _select,
                  onNew: _newTask,
                  onSearch: _search,
                ),
                Expanded(
                  child: Column(
                    children: [
                      banner,
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final beside =
                                panel.isOpen &&
                                box.maxWidth - Desk.side >= _leastBeside;
                            return ClipRect(
                              child: Stack(
                                children: [
                                  CardsCopy(
                                    child: _tabPane([
                                      for (var i = 0; i < _pages.length; i++)
                                        BarRoom(
                                          height: 0,
                                          foot: _feet[i],
                                          child: _behind(
                                            i,
                                            i == AppScreen.calendar.index
                                                ? _pages[i]
                                                : AnimatedPadding(
                                                    duration: const Duration(
                                                      milliseconds: 220,
                                                    ),
                                                    curve: Curves.easeOutCubic,
                                                    padding: EdgeInsets.only(
                                                      right: beside
                                                          ? Desk.side
                                                          : 0,
                                                    ),
                                                    child: _pages[i],
                                                  ),
                                          ),
                                        ),
                                    ]),
                                  ),
                                  const Positioned(
                                    top: 0,
                                    bottom: 0,
                                    right: 0,
                                    child: DeskFormPanel(),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final hidden = context.select<SettingsProvider, Set<AppScreen>>(
      (s) => s.hiddenScreens,
    );
    final home = _home(hidden);
    // Offered only to someone who wants full-screen reminders and is not
    // getting them: switched off in Settings, it is not asked about again.
    final wantsFullScreen = context.select<SettingsProvider, bool>(
      (s) => s.loaded && s.reminders && s.fullScreenReminders,
    );
    final offerFullScreen =
        wantsFullScreen && _fullScreenAllowed == false && !_fullScreenPutOff;
    final fullScreenBanner = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: offerFullScreen
          ? _FullScreenBanner(
              onAllow: Reminders.instance.requestFullScreen,
              onDismiss: () => setState(() => _fullScreenPutOff = true),
            )
          : const SizedBox(width: double.infinity),
    );
    if (Desk.wideOf(context)) return _wide(p, fullScreenBanner, hidden);
    final below = MediaQuery.viewPaddingOf(context).bottom;
    final pages = TaskViews(
      shown: [
        for (final view in taskViews)
          if (!hidden.contains(view)) view,
      ],
      onSelected: _selectView,
      child: CardsCopy(
        child: _tabPane([
          for (var i = 0; i < _pages.length; i++) _room(i, below),
        ]),
      ),
    );
    final screen = SafeArea(
      // The strip at the foot of the screen stays reserved while the
      // keyboard is over it. Android stops counting the gesture bar as
      // padding the moment the keys cover it, and without this the screen
      // grows by that much as the keyboard arrives — which on a phone drawn
      // edge to edge was the month and the day's tasks shifting slightly
      // every time the add field was tapped. Nothing about the screen should
      // move when the keyboard does; only the field rides it up.
      maintainBottomViewPadding: true,
      // The screens run up under the status bar, so what scrolls under a
      // screen's head is blurred there too ([GlassTop]); each keeps clear
      // of it itself. A banner takes the status bar's room in their place,
      // at once rather than as it slides in, so the screen under it doesn't
      // jump up first.
      top: false,
      // The shell's own glass — a screen's head, the tab bar, the plus —
      // reads the one copy of the screen: two copies a frame were most of
      // what a phone's GPU did on Schedule.
      child: ShellCopy(
        copy: _shellCopy,
        child: Stack(
          // Tab content paints into the gesture area below the safe bounds.
          clipBehavior: Clip.none,
          children: [
            Column(
              children: [
                if (offerFullScreen)
                  SizedBox(height: MediaQuery.paddingOf(context).top),
                fullScreenBanner,
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: offerFullScreen,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [Positioned.fill(bottom: -below, child: pages)],
                    ),
                  ),
                ),
              ],
            ),
            // Fade the scrolling content through to the screen edge,
            // including the area behind Android's gesture bar.
            Positioned(
              left: 0,
              right: 0,
              bottom: -below,
              height: BarRoom.room + below,
              child: _WhileKeyboardDown(
                child: EdgeFade(
                  key: tabBarFadeKey,
                  surface: Surface.bar,
                  colour: BarRoom.tint(p),
                ),
              ),
            ),
            // Over the screen rather than under it, so the ground the screen
            // stands on runs on beneath the bar. It goes while the keyboard is
            // up: the screen's field is brought up in its place and rides the
            // keys, and the bar stays behind them.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _WhileKeyboardDown(
                child: ListenableBuilder(
                  listenable: Listenable.merge([?_foot, ?_foot?.selection]),
                  builder: (context, _) => _TabBar(
                    index: _index,
                    tasksTab: _tasksTab(hidden),
                    hidden: hidden,
                    foot: _foot,
                    onSelected: _select,
                    onAdd: _add,
                    onAddInFull: _addInFull,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return PopScope(
      canPop: _index == home,
      onPopInvokedWithResult: (didPop, _) {
        // Back puts down what is picked out first; the selection answers to
        // it on its own.
        if (!didPop && !Selection.anyActive) _select(home);
      },
      child: AppScaffold(
        backgroundColor: p.bg,
        // Each screen decides for itself what the keyboard does to it. Resize
        // here and the shell shortens all of them before any of them is asked.
        resizeToAvoidBottomInset: false,
        body: screen,
      ),
    );
  }

  /// Where the Tasks tab goes: the view last on show, or the first one
  /// still in the app if that has since been taken out; none if all three
  /// have been.
  int? _tasksTab(Set<AppScreen> hidden) {
    final shown = [
      for (final view in taskViews)
        if (!hidden.contains(view)) view.index,
    ];
    if (shown.isEmpty) return null;
    return shown.contains(_lastView) ? _lastView : shown.first;
  }
}

/// Offers to let reminders take the whole screen while the phone is locked,
/// when that has been asked for in Settings and Android does not allow it.
///
/// Shown where the update banner is, above whichever screen is open. Allow
/// opens the page in Android's settings; the shell asks again on the way
/// back and the banner goes once it is allowed. Closing it puts it off until
/// the app is next opened; switching full screen off in Settings is the way
/// to stop it for good.
class _FullScreenBanner extends StatelessWidget {
  final VoidCallback onAllow;
  final VoidCallback onDismiss;

  const _FullScreenBanner({required this.onAllow, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final accent = AppTheme.accentOf(context).color;
    final s = S.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.fullscreen_rounded, size: 22, color: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              s.fullScreenOffer,
              style: TextStyle(color: p.text, fontSize: 14),
            ),
          ),
          TextButton(
            onPressed: onAllow,
            child: Text(
              s.allow,
              style: TextStyle(color: accent, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: s.notNow,
            icon: Icon(Icons.close_rounded, color: p.muted, size: 20),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// The screens, in a pill floating along the foot of the window, the one on
/// show lifted out in a pill of its own that slides to the one picked, and
/// a round plus floating above its far end for a new task.
///
/// Four tabs: Tasks — Schedule, the board and Done, whichever was last on
/// show ([taskViews]) — the calendar, the vault, and Settings last, always
/// there, as the way to put back what was taken out.
///
/// Neutral: the screen on show is lifted in grey, not the accent, which is
/// kept for what is rare.
///
/// The plus is where the add field went. The field sat over the bar as a
/// second pill of the same grey, and the two read as one toolbar stacked on
/// another — "badly fit". Chosen over a plus as a sixth tab, which squeezed
/// every name and was a tab that is not a screen. It sat in the bar's row
/// at first, and was asked up out of it ("mustn't be in the same row"), so
/// the bar has the whole width again. A tap brings up the screen's field on
/// the keyboard, in the bar's place; held, it opens the full form, as the
/// plus beside the field did. Undo and the selection stand in the bar's
/// place, as they stood in the field's — which costs the tabs for Undo's
/// four seconds, unless it is tapped or brushed away. The plus stays over
/// Undo, and goes while tasks are picked out: nothing is added halfway
/// through dealing with them.
class _TabBar extends StatelessWidget {
  final int index;

  /// The page the Tasks tab opens; null with all three views taken out.
  final int? tasksTab;
  final Set<AppScreen> hidden;
  final BarFoot? foot;
  final ValueChanged<int> onSelected;
  final VoidCallback onAdd;
  final VoidCallback onAddInFull;

  const _TabBar({
    required this.index,
    required this.tasksTab,
    required this.hidden,
    required this.foot,
    required this.onSelected,
    required this.onAdd,
    required this.onAddInFull,
  });

  static const _height = BarRoom.pill;

  /// Settings, after the screens [AppScreen] names.
  static final _settings = AppScreen.values.length;

  static bool _isView(int i) => taskViews.any((v) => v.index == i);

  @override
  Widget build(BuildContext context) {
    // Only Schedule and the calendar have a field for it to bring up. On
    // the board, Done and Settings it opened the form on its own, and was
    // asked off them. The agents lend it for a new chat, asked for in place
    // of the plus at their head's end, and take it back where no chat can
    // be started or while chats are picked out: then nothing is lent.
    final gone = foot?.open == null || (foot?.selection?.active ?? false);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: BarRoom.tabsSide, bottom: 10),
          child: IgnorePointer(
            ignoring: gone,
            child: AnimatedScale(
              scale: gone ? 0.6 : 1,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: gone ? 0 : 1,
                duration: const Duration(milliseconds: 200),
                child: _AddButton(
                  label: index == AppScreen.agents.index
                      ? S.of(context).newChat
                      : S.of(context).newTask,
                  onTap: onAdd,
                  onLongPress: onAddInFull,
                ),
              ),
            ),
          ),
        ),
        _bar(context),
      ],
    );
  }

  Widget _bar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        BarRoom.tabsSide,
        BarRoom.above,
        BarRoom.tabsSide,
        BarRoom.below,
      ),
      // Undo under the selection, as in the field's place: a tick offered
      // back while cards are being picked out waits beneath the bar for
      // them.
      child: SelectionSlot(
        selection: foot?.selection,
        child: UndoSlot(
          place: foot?.undo,
          // A tap on it away from Undo only puts it away. It is over the
          // tabs, and the tap is more likely to have been meant for them
          // than for a new task.
          onField: () {},
          child: SizedBox(
            key: tabBarKey,
            height: _height,
            child: _screens(context),
          ),
        ),
      ),
    );
  }

  Widget _screens(BuildContext context) {
    final p = AppTheme.of(context);
    // Whether there is anything, and nothing else: watching the whole
    // provider rebuilt the bar on every change to every task.
    final overdue = context.select<TaskProvider, bool>(
      (p) => p.allOverdue.isNotEmpty,
    );
    // Each tab as the page it opens and the item it draws; the Tasks tab
    // stands for all three views and is lit on any of them.
    final tabs = <(int, ScreenItem)>[
      if (tasksTab case final views?) (views, tasksItem),
      for (final screen in standaloneTabs)
        if (!hidden.contains(screen)) (screen.index, screenItems[screen.index]),
      (_settings, screenItems[_settings]),
    ];
    bool lit(int page) => page == index || (_isView(page) && _isView(index));
    // The overdue backlog is Schedule's, so the dot goes on the Tasks tab —
    // or on the calendar, where the overdue days are, when Schedule is out.
    bool late(int page) => !hidden.contains(AppScreen.schedule)
        ? _isView(page)
        : page == AppScreen.calendar.index;
    final at = tabs.indexWhere((tab) => lit(tab.$1));
    // The picked tab's pill all but touches the rim, as on the bar this was
    // matched to: four points in, it was a pill floating inside a pill. A
    // seam of the bar's fill is kept, or the pill's grey runs into the rim
    // and the rim is lost round the picked tab.
    const inset = 1.0;
    final pill = Container(
      padding: const EdgeInsets.all(inset),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_height / 2),
        border: Border.all(color: BarRoom.rim(p), width: BarRoom.rimWidth),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth / tabs.length;
          return Stack(
            children: [
              if (at >= 0)
                AnimatedPositioned(
                  duration: _tabMotionTime,
                  curve: _tabMotionCurve,
                  left: width * at,
                  top: 0,
                  bottom: 0,
                  width: width,
                  // Its own surface, so it can be given a colour and
                  // effects apart from the bar's. A glass reads its own
                  // copy of the screen, not the shell's: it lies over the
                  // bar, and overlapping filters on one copy draw only one.
                  child: BackdropGroup(
                    child: SurfaceBox(
                      surface: Surface.selection,
                      radius: BorderRadius.circular(_height / 2),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              Row(
                children: [
                  for (final (page, item) in tabs)
                    Expanded(
                      key: ValueKey(item),
                      child: _Tab(
                        item: item,
                        selected: lit(page),
                        dot: overdue && late(page),
                        onTap: () => onSelected(page),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
    // Solid as built; given a blur, it reads the shell's one copy of the
    // screen, as the plus and the screens' heads do.
    return sharingCopy(
      context,
      SurfaceBox(
        surface: Surface.bar,
        radius: BorderRadius.circular(_height / 2),
        colour: BarRoom.tint(p),
        child: pill,
      ),
    );
  }
}

/// Identifies the tab bar's pill.
const tabBarKey = Key('tab-bar');

/// Identifies the gradient behind the tab bar.
const tabBarFadeKey = Key('tab-bar-fade');

/// Identifies the plus above the tab bar.
const barAddKey = Key('bar-add');

/// The plus, a disc in the bar's own grey and edge, so the two read as a
/// pair at the foot. Plain, as the plus beside the field was: it is pressed
/// often and looked at rarely. Frosted as the bar is, and like it without a
/// shadow, which would show dark through the fill.
class _AddButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _AddButton({
    required this.label,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    // No tooltip: a long press is the full form, and a tooltip would take
    // it.
    return Semantics(
      button: true,
      label: label,
      // On the shell's copy of the screen, as the bar is.
      child: sharingCopy(
        context,
        SurfaceBox(
          surface: Surface.bar,
          blurShare: Effects.plusApart,
          oval: true,
          radius: BorderRadius.circular(28),
          colour: BarRoom.tint(p),
          child: Material(
            key: barAddKey,
            color: Colors.transparent,
            shape: CircleBorder(
              side: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
              onLongPress: () {
                HapticFeedback.mediumImpact();
                onLongPress();
              },
              customBorder: const CircleBorder(),
              child: SizedBox.square(
                dimension: 56,
                child: Icon(Icons.add_rounded, color: p.text, size: 28),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws [child] only while the keyboard is down. With it up, the screen's
/// field is in the bar's place, riding the keys, and the bar is behind them
/// anyway — but not for the first frames of a slide, when the field would
/// be coming up through it. Reads the lift, so it is rebuilt on every frame
/// of one; it is the smallest widget that can.
///
/// Hidden, it is still drawn, at the faintest alpha there is: not drawn at
/// all, the bar's blurs gave up what they draw through, and the frame that
/// brought them back took 23-30ms to draw on the 120Hz Galaxy, at the end of
/// every closing in every recording (2.11.22-2.11.30) — three frames lost
/// just as the keys went. Drawn, they cost what they cost with the keys
/// down, behind the keys.
class _WhileKeyboardDown extends StatelessWidget {
  final Widget child;

  const _WhileKeyboardDown({required this.child});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: KeyboardGap.instance.changes,
      builder: (context, child) {
        final down = !KeyboardGap.up(context);
        return IgnorePointer(
          ignoring: !down,
          child: Opacity(opacity: down ? 1 : _faint, child: child),
        );
      },
      child: child,
    );
  }

  /// One step of 255: drawn, and nothing anyone can see.
  static const _faint = 1 / 255;
}

class _Tab extends StatelessWidget {
  final ScreenItem item;
  final bool selected;

  /// Something is overdue: the one thing worth pulling the user back to a
  /// screen they are not on.
  final bool dot;
  final VoidCallback onTap;

  const _Tab({
    required this.item,
    required this.selected,
    required this.dot,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final color = selected ? p.text : p.muted;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  NavigationIcon(
                    item: item,
                    selected: selected,
                    size: 24,
                    animate: true,
                  ),
                  if (dot)
                    Positioned(
                      top: -2,
                      right: -4,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: AppColors.overdue,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 3),
              // Shrunk rather than cut: four to a phone's width is about
              // eleven letters each, and "Einstellungen" has thirteen.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.label(S.of(context)),
                  maxLines: 1,
                  style: TextStyle(
                    color: color,
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Draws a tab icon for the phone, sidebar or Appearance preview.
class NavigationIcon extends StatelessWidget {
  const NavigationIcon({
    super.key,
    required this.item,
    required this.selected,
    this.size = 22,
    this.animate = false,
    this.previewLook,
  });

  final ScreenItem item;
  final bool selected;
  final double size;
  final bool animate;
  final Look? previewLook;

  static const _fillDuration = Duration(milliseconds: 150);

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    (bool, Color?) appearance(Look look) => (
      look.fillSelectedTabIcons,
      look.colourOf(Surface.selectedTabIcons, brightness),
    );
    final (fills, customInk) = switch (previewLook) {
      final look? => appearance(look),
      null => context.select<SettingsProvider, (bool, Color?)>(
        (settings) => appearance(settings.look),
      ),
    };
    final activeInk = customInk ?? palette.text;
    Widget glyph(bool filled, Color color) =>
        item.glyph?.call(filled, color) ??
        Icon(filled ? item.activeIcon : item.icon, color: color, size: size);

    return SizedBox.square(
      dimension: size,
      child: animate && !MediaQuery.disableAnimationsOf(context)
          ? TweenAnimationBuilder<double>(
              tween: Tween(end: selected ? 1 : 0),
              duration: _fillDuration,
              curve: _tabMotionCurve,
              builder: (context, fill, _) {
                if (fill == 0) return glyph(false, palette.muted);
                if (fill == 1) return glyph(fills, activeInk);
                final ink = Color.lerp(palette.muted, activeInk, fill)!;
                if (!fills) return glyph(false, ink);

                // Paint each silhouette on its own side of the fill edge
                // so the cutouts continue to show the tab's surface.
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipPath(
                      clipper: _TabFillClipper(fill, filled: false),
                      clipBehavior: Clip.hardEdge,
                      child: glyph(false, ink),
                    ),
                    ClipPath(
                      clipper: _TabFillClipper(fill, filled: true),
                      clipBehavior: Clip.hardEdge,
                      child: glyph(true, ink),
                    ),
                  ],
                );
              },
            )
          : glyph(selected && fills, selected ? activeInk : palette.muted),
    );
  }
}

class _TabFillClipper extends CustomClipper<Path> {
  const _TabFillClipper(this.fill, {required this.filled});

  final double fill;
  final bool filled;

  @override
  Path getClip(Size size) {
    final bounds = Offset.zero & size;
    final opening = Rect.fromCenter(
      center: bounds.center,
      width: size.width * (1 - fill),
      height: size.height * (1 - fill),
    );
    final path = Path()..addRect(opening);
    if (filled) {
      // The outside advances inward as the center opening closes.
      path
        ..fillType = PathFillType.evenOdd
        ..addRect(bounds);
    }
    return path;
  }

  @override
  bool shouldReclip(_TabFillClipper old) =>
      old.fill != fill || old.filled != filled;
}

/// Screens with a tab of their own between Tasks and Settings.
const standaloneTabs = [AppScreen.calendar, AppScreen.vault, AppScreen.agents];

/// What the tab bar and the desktop's sidebar draw for each screen, in the
/// order of [AppScreen] and Settings last. Settings draws its list of
/// screens from it too, so a screen looks the same everywhere.
final screenItems = [
  // A list, not a tick: the screen is a running order of days, and a tick
  // is what sits on each of the rows inside it.
  ScreenItem(Icons.list_alt_outlined, Icons.list_alt, (s) => s.schedule),
  ScreenItem(
    Icons.calendar_month_outlined,
    Icons.calendar_month,
    (s) => s.calendar,
    glyph: (selected, color) => CalendarGlyph(selected: selected, color: color),
  ),
  ScreenItem(Icons.view_kanban_outlined, Icons.view_kanban, (s) => s.board),
  ScreenItem(Icons.task_alt_outlined, Icons.task_alt, (s) => s.done),
  ScreenItem(
    Icons.lock_outline_rounded,
    Icons.lock_rounded,
    (s) => s.vault,
    glyph: (selected, color) => VaultGlyph(selected: selected, color: color),
  ),
  ScreenItem(
    Icons.terminal_rounded,
    Icons.terminal_rounded,
    (s) => s.agents,
    glyph: (selected, color) => AgentsGlyph(selected: selected, color: color),
  ),
  ScreenItem(
    Icons.settings_outlined,
    Icons.settings,
    (s) => s.settings,
    glyph: (selected, color) => SettingsGlyph(selected: selected, color: color),
  ),
];

/// The shared entry point for the three task views.
final tasksItem = ScreenItem(
  Icons.check_box_outlined,
  Icons.check_box,
  (s) => s.tasks,
  glyph: (selected, color) => TasksGlyph(selected: selected, color: color),
);

class ScreenItem {
  final IconData icon;
  final IconData activeIcon;
  final String Function(S) label;

  /// Draws the tab in place of [icon] where a font icon won't do.
  final Widget Function(bool selected, Color color)? glyph;

  const ScreenItem(this.icon, this.activeIcon, this.label, {this.glyph});
}

/// The two-line Calendar page shared by the tab and sidebar.
class CalendarGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const CalendarGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _CalendarPainter(selected, color),
  );
}

class _CalendarPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _CalendarPainter(this.selected, this.color);

  static final _page = Path.combine(
    PathOperation.union,
    Path()
      ..addRRect(const RRect.fromLTRBXY(2.75, 3.65, 19.25, 20.15, 1.85, 1.85)),
    Path()
      ..addRect(const Rect.fromLTRB(5.5, 1.85, 7.35, 4.5))
      ..addRect(const Rect.fromLTRB(14.65, 1.85, 16.5, 4.5)),
  );
  static const _longLine = RRect.fromLTRBXY(7, 11.15, 15, 12.65, 0.55, 0.55);
  static const _shortLine = RRect.fromLTRBXY(7, 14.8, 12.4, 16.3, 0.55, 0.55);
  static final _outline = Path.from(_page)
    ..fillType = PathFillType.evenOdd
    ..addRect(const Rect.fromLTRB(4.6, 5.5, 17.4, 7.35))
    ..addRect(const Rect.fromLTRB(4.6, 9.15, 17.4, 18.3))
    ..addRRect(_longLine)
    ..addRRect(_shortLine);
  // The cutouts reveal the selected surface, including its glass effects.
  static final _filled = Path.from(_page)
    ..fillType = PathFillType.evenOdd
    ..addRRect(const RRect.fromLTRBXY(4.95, 5.9, 17.05, 7.1, 0.5, 0.5))
    ..addRRect(_longLine)
    ..addRRect(_shortLine);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.drawPath(selected ? _filled : _outline, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CalendarPainter old) =>
      old.selected != selected || old.color != color;
}

/// The rounded Vault padlock shared by the tab and sidebar.
class VaultGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const VaultGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _VaultPainter(selected, color),
  );
}

class _VaultPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _VaultPainter(this.selected, this.color);

  static const _weight = 1.55;
  static const _body = RRect.fromLTRBXY(3.65, 8.5, 18.35, 19.9, 3.35, 3.35);
  static final _inside = _body.deflate(_weight);
  static const _shackleCorner = Radius.circular(2.9);
  static final _shackle = Path()
    ..moveTo(7.075, 9.2)
    ..lineTo(7.075, 5.775)
    ..arcToPoint(const Offset(9.975, 2.875), radius: _shackleCorner)
    ..lineTo(12.025, 2.875)
    ..arcToPoint(const Offset(14.925, 5.775), radius: _shackleCorner)
    ..lineTo(14.925, 9.2);
  static final _keyhole = Path()
    ..addOval(Rect.fromCircle(center: const Offset(11, 13.32), radius: 1.32))
    ..addRRect(const RRect.fromLTRBXY(10.27, 13.25, 11.73, 16.9, 0.73, 0.73));
  // Let the selection surface show through the keyhole, including on glass.
  static final _filled = Path.combine(
    PathOperation.difference,
    Path()..addRRect(_body),
    _keyhole,
  );

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    final ink = Paint()..color = color;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.drawPath(
      _shackle,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _weight,
    );
    if (selected) {
      canvas.drawPath(_filled, ink);
    } else {
      canvas.drawDRRect(_body, _inside, ink);
      canvas.drawPath(_keyhole, ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VaultPainter old) =>
      old.selected != selected || old.color != color;
}

/// The Agents terminal window shared by the tab and sidebar.
class AgentsGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const AgentsGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _AgentsPainter(selected, color),
  );
}

class _AgentsPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _AgentsPainter(this.selected, this.color);

  static const _window = RRect.fromLTRBXY(2.05, 3.9, 19.95, 18.1, 3.4, 3.4);
  static final _screen = _window.deflate(1.55);
  static final _prompt = _promptPath();
  // The cutout shows the actual selection surface, including glass effects.
  static final _filled = Path.combine(
    PathOperation.difference,
    Path()..addRRect(_window),
    _prompt,
  );

  static Path _promptPath() {
    const tip = Offset(8, 11);
    const radius = 0.8;
    const cap = Radius.circular(radius);

    Path arm(Offset start) {
      final delta = tip - start;
      final shape = Path()
        ..addRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(-radius, -radius, delta.distance + radius, radius),
            cap,
          ),
        );
      final pose = Matrix4.rotationZ(delta.direction)
        ..setTranslationRaw(start.dx, start.dy, 0);
      return shape.transform(pose.storage);
    }

    return Path()
      ..addPath(arm(const Offset(5.5, 8.6)), Offset.zero)
      ..addPath(arm(const Offset(5.5, 13.4)), Offset.zero)
      ..addRRect(
        const RRect.fromLTRBXY(10.3, 12.6, 16.6, 14.2, radius, radius),
      );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    final ink = Paint()..color = color;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    if (selected) {
      canvas.drawPath(_filled, ink);
    } else {
      canvas.drawDRRect(_window, _screen, ink);
      canvas.drawPath(_prompt, ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AgentsPainter old) =>
      old.selected != selected || old.color != color;
}

/// The rounded, six-tooth Settings gear shared by the tab and sidebar.
class SettingsGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const SettingsGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _SettingsPainter(selected, color),
  );
}

class _SettingsPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _SettingsPainter(this.selected, this.color);

  static const _strokeWidth = 1.45;
  static const _tip = 8.48;
  // Match the outline's outer edge while keeping the center open.
  static const _filledScale = 1 + _strokeWidth / (2 * _tip);

  static final _centerRing = Rect.fromCircle(center: Offset.zero, radius: 3.15);
  static final _contour = _gearPath();
  static final _outline = Path.from(_contour)..addOval(_centerRing);
  static final _filled =
      _contour.transform(
          Matrix4.diagonal3Values(_filledScale, _filledScale, 1).storage,
        )
        ..fillType = PathFillType.evenOdd
        ..addOval(_centerRing);

  static Path _gearPath() {
    // Each tooth runs between two valleys, so rotating it joins the
    // curves into one outline with no seams at the valleys.
    final valley = -3.25 * math.sqrt(3);
    final tooth = Path()
      ..moveTo(-3.25, valley)
      ..cubicTo(-2.85, valley - 0.23, -2.60, -6.18, -2.44, -6.67)
      ..lineTo(-2.20, -7.40)
      ..cubicTo(-1.97, -8.12, -1.54, -_tip, -0.8, -_tip)
      ..lineTo(0.8, -_tip)
      ..cubicTo(1.54, -_tip, 1.97, -8.12, 2.20, -7.40)
      ..lineTo(2.44, -6.67)
      ..cubicTo(2.60, -6.18, 2.85, valley - 0.23, 3.25, valley);
    final gear = Path()..addPath(tooth, Offset.zero);
    for (var i = 1; i < 6; i++) {
      gear.extendWithPath(
        tooth,
        Offset.zero,
        matrix4: Matrix4.rotationZ(i * math.pi / 3).storage,
      );
    }
    return gear..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.drawPath(
      selected ? _filled : _outline,
      Paint()
        ..color = color
        ..style = selected ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = _strokeWidth
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SettingsPainter old) =>
      old.selected != selected || old.color != color;
}

/// Two stacked cards shared by the Tasks tab and sidebar.
class TasksGlyph extends StatelessWidget {
  final bool selected;
  final Color color;

  const TasksGlyph({super.key, required this.selected, required this.color});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(22),
    painter: _TasksPainter(selected, color),
  );
}

class _TasksPainter extends CustomPainter {
  final bool selected;
  final Color color;

  const _TasksPainter(this.selected, this.color);

  static final _card = Path()
    ..moveTo(4.42, 10.31)
    ..quadraticBezierTo(2, 8.9, 4.42, 7.49)
    ..lineTo(8.58, 5.06)
    ..quadraticBezierTo(11, 3.65, 13.42, 5.06)
    ..lineTo(17.58, 7.49)
    ..quadraticBezierTo(20, 8.9, 17.58, 10.31)
    ..lineTo(13.42, 12.74)
    ..quadraticBezierTo(11, 14.15, 8.58, 12.74)
    ..close();

  // The rear card shows only its shorter, rounded lower edge.
  static final _lowerEdge = Path()
    ..moveTo(3.65, 13.98)
    ..lineTo(8.72, 16.96)
    ..quadraticBezierTo(11, 18.3, 13.28, 16.96)
    ..lineTo(18.35, 13.98);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 22;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.55
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(
      (size.width - 22 * scale) / 2,
      (size.height - 22 * scale) / 2,
    );
    canvas.scale(scale);
    if (selected) canvas.drawPath(_card, Paint()..color = color);
    canvas.drawPath(_card, stroke);
    canvas.drawPath(_lowerEdge, stroke);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TasksPainter old) =>
      old.selected != selected || old.color != color;
}
