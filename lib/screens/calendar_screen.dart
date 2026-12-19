import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../data/holidays.dart';
import '../models/task.dart';
import '../models/task_list.dart';
import '../providers/events_provider.dart';
import '../providers/settings_provider.dart';
import '../services/device_calendars.dart';
import '../providers/task_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/carry.dart';
import '../widgets/control_motion.dart';
import '../widgets/day_sheet.dart';
import '../widgets/desk.dart';
import '../widgets/groups.dart';
import '../widgets/islands.dart';
import '../widgets/day_hours.dart';
import '../widgets/month_grid.dart';
import '../widgets/put_off.dart';
import '../widgets/screen_header.dart';
import '../widgets/selection.dart';
import '../widgets/tick_off.dart';
import '../widgets/quick_add_bar.dart';
import '../widgets/reorderable_task_list.dart';
import 'search_screen.dart';
import 'task_edit_screen.dart';

enum _DesktopCalendarView { week, compact, expanded }

/// A month grid of the user's dated tasks, with the selected day's tasks
/// listed underneath. Swipe or use the arrows to move between months, and
/// drag the grid down to open it up until every day spells out its tasks.
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen>
    with TickerProviderStateMixin {
  /// Middle of the page range; page [_basePage] shows [_baseMonth].
  static const _basePage = 6000;

  /// Height of the strip carrying the drag handle. Wide enough to be hit
  /// reliably with a thumb — at 16 the week view left almost nothing to aim
  /// at between the grid and the list.
  static const _handleHeight = 24.0;

  late final DateTime _baseMonth;
  late final PageController _controller;

  /// The day page range works the same way: page [_baseDayPage] is
  /// [_dayAnchor], which starts as [_baseDay] and moves whenever a far day
  /// is brought in as the next page (see [_goToDayPage]).
  static const _baseDayPage = 6000;

  late final DateTime _baseDay;
  late DateTime _dayAnchor;
  late final PageController _dayController;

  /// A page held to the day it showed while it slides out after the anchor
  /// has moved under it; null once it is off the screen.
  int? _heldPage;
  DateTime? _heldDay;

  /// The week pager, which takes the grid's sideways swipes while it is down
  /// to a week, so a swipe there turns a week rather than a month. Page
  /// [_baseWeekPage] is the week [_baseDay] falls in.
  static const _baseWeekPage = 6000;
  late final PageController _weekController;

  /// Whether the week pager is the one on show: only while the grid rests
  /// on the week, and not while a card is carried — the carry turns months
  /// and finds its days through the month's layout. It draws the same
  /// `MonthGrid` the month pager does, held at the week, so swapping one
  /// for the other at rest changes no pixel.
  final _weekShown = ValueNotifier<bool>(false);

  /// Where the grid sits between its three states: -1 is the selected day's
  /// week alone, 0 the compact month with the day's tasks below it, and 1 the
  /// month opened to the full screen with each day's tasks written out.
  late final AnimationController _expansion;

  /// Pixels the grid grows or shrinks by between the states; set during
  /// layout and used to turn a drag into movement.
  double _rangeUp = 1;
  double _rangeDown = 1;

  DateTime _selected = dayOf(DateTime.now());

  /// The one-line "add a task on this day" field under the list.
  final _quickAdd = TextEditingController();

  /// The grid's box, for finding the day a carried card is held over.
  final _grid = GlobalKey();

  /// The day panel's box and the calendar's surface behind the screen: the
  /// surface is cut away where the panel stands ([_AroundPanel]).
  final _panel = GlobalKey();
  final _backdrop = GlobalKey();

  /// A card carried up out of the day's list, perhaps onto another day.
  late final _carry = Carry<DateTime>(resolve: _dayUnder, shrinkTo: _dayTile);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _baseMonth = DateTime(now.year, now.month);
    _controller = PageController(initialPage: _basePage);
    _baseDay = dayOf(now);
    _dayAnchor = _baseDay;
    _dayController = PageController(initialPage: _baseDayPage);
    _weekController = PageController(initialPage: _baseWeekPage);
    _expansion = AnimationController(
      vsync: this,
      lowerBound: -1,
      upperBound: 1,
      value: 0,
      duration: const Duration(milliseconds: 280),
    );
    _expansion.addListener(_leaveWeek);
    _expansion.addListener(_hidePanel);
    _carry.addListener(_watchEdges);
    _carry.addListener(_showWeek);
    DeskActions.instance
      ..step = _step
      ..today = _jumpToToday;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<TaskProvider>().loadMonth(_baseMonth);
      context.read<EventsProvider?>()?.cover(_baseMonth);
    });
  }

  /// The desktop keeps its day pane beside the grid in every view. Its
  /// explicit view selection is independent of the phone's drag.
  bool _wide = false;
  var _desktopView = _DesktopCalendarView.expanded;

  bool get _wideWeek => _wide && _desktopView == _DesktopCalendarView.week;

  PageController get _visiblePager =>
      (_wide ? _wideWeek : _weekShown.value) ? _weekController : _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wide = Desk.wideOf(context);
    final read = Provider.of<TaskProvider>(context, listen: false).monthRead;
    if (read != _monthRead) {
      _monthRead?.removeListener(_reread);
      _monthRead = read..addListener(_reread);
    }
  }

  /// A month read in ([TaskProvider.monthRead]), which the provider tells
  /// only the calendar and the day sheet of.
  ValueListenable<int>? _monthRead;

  void _reread() => setState(() {});

  void _selectDesktopView(_DesktopCalendarView view) {
    if (view == _desktopView) return;
    if (view == _DesktopCalendarView.week && _weekController.hasClients) {
      // The first weekday can change while the month is on show.
      final page = _weekPageOf(_selected, _mondayFirst);
      if (_weekController.page?.round() != page) {
        _weekController.jumpToPage(page);
      }
    }
    setState(() => _desktopView = view);
  }

  /// The desktop keys move the selected day or turn the period on show.
  void _step({int days = 0, int months = 0}) {
    if (months != 0) {
      unawaited(_turnVisiblePage(months));
    } else {
      _selectDay(addDays(_selected, days), openSheet: false);
    }
  }

  Future<void> _turnVisiblePage(int step) async {
    final pager = _visiblePager;
    final page = pager.hasClients ? pager.page?.round() : null;
    if (page == null) return;
    await _goToPage(page + step, pager: pager);
  }

  @override
  void dispose() {
    DeskActions.instance
      ..step = null
      ..today = null;
    _monthRead?.removeListener(_reread);
    _turning?.cancel();
    _hold.dispose();
    _edgeShown.dispose();
    _carry.dispose();
    _controller.dispose();
    _dayController.dispose();
    _weekController.dispose();
    _weekShown.dispose();
    _panelHidden.dispose();
    _expansion.dispose();
    _dayLists.dispose();
    _quickAdd.dispose();
    super.dispose();
  }

  /// Creates an all-day task on the selected day straight from the field.
  Future<void> _addQuickTask(
    int? group,
    List<Attachment> attached,
    String? claude,
  ) async {
    final title = _quickAdd.text;
    _quickAdd.clear();
    await quickAddTask(
      context,
      day: _selected,
      title: title,
      group: group,
      attachments: attached,
      claude: claude,
    );
  }

  /// Where the grid stood when the current drag began; a drag is measured
  /// against it rather than against the nearest state, so a short pull still
  /// commits to the next one.
  double _dragFrom = 0;

  /// How tall the day panel under the grid is drawn this frame. Kept from
  /// the layout so the add field can tell what it is standing over once the
  /// keyboard has lifted it out of its own slot.
  double _panelVisible = 0;

  /// How much of the day panel is cut off at its foot: what it is laid out
  /// at past what shows. Between the week and the month it is laid out at
  /// the week's height throughout, and the empty day's words are centred
  /// in what shows by this much more room under them.
  final _panelHidden = ValueNotifier<double>(0);

  /// The grid's heights as last laid out: a week, the compact month, and
  /// what the grid and the day share.
  double _weekHeight = 0, _monthHeight = 0, _available = 0;

  /// The day panel's height in the week, the most it ever shows.
  double get _weekPanel =>
      math.max(0.0, _available - _weekHeight - _handleHeight);

  void _hidePanel() {
    final t = _expansion.value;
    _panelHidden.value = t < 0
        ? math.min(_weekPanel, _gridAt(t) - _weekHeight)
        : 0;
  }

  /// The grid's height at [t] of [_expansion].
  double _gridAt(double t) =>
      t >= 0 ? _monthHeight + _rangeUp * t : _weekHeight + _rangeDown * (1 + t);

  /// How far the field has climbed past the day panel and over the grid, as
  /// a fraction of the fade above it: nothing while it is over the panel or
  /// in its own slot, all of it once the keyboard has carried it a fade's
  /// height onto the month.
  double _overGrid(double lift) =>
      ((lift - _panelVisible) / GroundFade.height).clamp(0.0, 1.0);

  /// The ground the add field sits on, and the colour whatever is above it
  /// fades into — which is whatever it is actually standing over. The
  /// calendar's black once the month is opened out, the panel's grey while
  /// the day's tasks have the lower half of the screen, and the black again
  /// when the keyboard has lifted the field up past the panel onto the grid:
  /// it used to keep the panel's grey wherever it went, and rode up over
  /// the month as a grey slab.
  Color _groundUnderField(Color panel, Color month, double lift) => Color.lerp(
    panel,
    month,
    math.max(math.max(0.0, _expansion.value), _overGrid(lift)),
  )!;

  /// How much of the fade to draw. It is for something running under the
  /// field: the day's tasks while they are on screen, and the grid itself
  /// once the keyboard has lifted the field over it. Opened out with the
  /// keyboard down, the grid ends above the field and there is nothing to
  /// soften — but with the keyboard up the field sits across the month, and
  /// without the fade it cut the week under it off square.
  double _fadeStrength(double lift) => math.max(
    1 - _expansion.value.clamp(0.0, 1.0),
    (lift / GroundFade.height).clamp(0.0, 1.0),
  );

  /// Set while a pick is being carried to the two pagers, so the pages their
  /// animations pass through are not mistaken for picks of their own.
  bool _driving = false;

  /// Which way a tap steps through the states. It turns around at either end,
  /// so tapping repeatedly walks the grid open and back down again.
  int _tapDirection = 1;

  /// How long a snap from one state to the next takes from a standstill. It
  /// was a spring, made softer twice on request ("a little bit slower"),
  /// and softer was worse: a soft spring crept the last few points for most
  /// of a second, and a flick carried it past the state and back, which at
  /// either end was cut off at the bound — reported as "not smooth". See
  /// [_Glide]. 420ms, with a flick allowed to shorten it to match the
  /// finger, still came out as "too fast": most snaps follow a flick, and
  /// those were over in a quarter of a second.
  static const _snap = Duration(milliseconds: 460);

  void _onDragStart(DragStartDetails details) {
    _dragFrom = _expansion.value.roundToDouble();
  }

  /// The day panel pulling past one of its ends, in pixels. Positive means
  /// the finger is going down, which is the direction that opens the month —
  /// the same sign the grid's own drag uses.
  void _onPull(double delta) {
    if (!_listScrolled) _dragBy(delta);
  }

  void _onPullStart() {
    _listDragged = true;
    _listScrolled = false;
    _dragFrom = _expansion.value.roundToDouble();
  }

  /// [details] is null when the list ends a fling rather than a drag: the
  /// finger left before it, and the grid was settled then, or never moved.
  void _onPullEnd(DragEndDetails? details) {
    if (!_listDragged) return;
    _listDragged = false;
    if (details != null && !_listScrolled) _onDragEnd(details);
  }

  /// Set once the drag under way has actually moved the day's list. Such a
  /// drag is a scroll and stays one: running into the top of the list and
  /// on, or flicking down as it got there, used to open the month out from
  /// the week in the middle of reading the day — "while I'm scrolling I
  /// mustn't". A fresh drag from the top still opens it.
  bool _listScrolled = false;

  void _onListScrolled() => _listScrolled = true;

  /// Set while a finger is dragging the day's list, and on through the fling
  /// it throws.
  bool _listDragged = false;

  /// The day's list scrolls only once the grid is down to its week. Above
  /// that, a drag on the list is a drag on the grid, all of it: a list that
  /// scrolled until it ran out and only then moved the grid made the same
  /// gesture do one thing or the other depending on where the list stood,
  /// and could leave the grid stopped halfway with the list scrolled beside
  /// it. From the week, a pull down from the top of the list opens it again.
  bool get _listHeld => _listDragged && _expansion.value > -1 + 1e-6;

  late final _dayListPhysics = _HeldScrollPhysics(() => _listHeld);

  /// Every day page's list, so they can be put back at their tops.
  final _dayLists = ScrollController();

  bool _atWeek = false;

  /// A list scrolled down in the week cannot be scrolled back once the grid
  /// has left it, so it is brought back to its top as the grid opens —
  /// otherwise its first tasks would be out of reach until the week again.
  void _leaveWeek() {
    final atWeek = _expansion.value <= -1 + 1e-6;
    if (atWeek == _atWeek) return;
    _atWeek = atWeek;
    _showWeek();
    if (atWeek) return;
    for (final position in _dayLists.positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      position.animateTo(
        position.minScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _showWeek() => _weekShown.value = _atWeek && _carry.task == null;

  void _onDrag(DragUpdateDetails details) => _dragBy(details.primaryDelta!);

  /// Moves the grid by [delta] pixels of drag.
  void _dragBy(double delta) {
    // Pulling down opens the month out, pushing up squeezes it to a week;
    // the two directions cover different distances. Exactly at the compact
    // month it is the direction of travel that says which range applies —
    // reading the value alone made an upward drag from 0 move by the opened
    // month's range and jump.
    final value = _expansion.value;
    final range = value > 0 || (value == 0 && delta > 0)
        ? _rangeUp
        : _rangeDown;
    // One drag reaches the next state and no further: from the week a
    // single long pull used to run on through the month and open it out.
    _expansion.value = (value + delta / range).clamp(
      _dragFrom - 1,
      _dragFrom + 1,
    );
  }

  /// How far into the next state a drag has to reach before it counts as
  /// meaning it — a fifth of the way. Dragging the grid the whole distance
  /// was never the point; a nudge in the right direction is.
  static const _commit = 0.2;

  /// Settles on a state when the finger leaves: the one the flick points at,
  /// the one the drag has reached, or the next one along when the drag was
  /// short but deliberate.
  void _onDragEnd(DragEndDetails details) {
    // The two directions cover different distances, so pixels a second only
    // become states a second once divided by the one in play.
    final range = _expansion.value >= 0 ? _rangeUp : _rangeDown;
    final velocity = (details.primaryVelocity ?? 0) / range;
    final moved = _expansion.value - _dragFrom;

    var target = _expansion.value.roundToDouble();
    if (velocity > 0.7) {
      target = math.max(target, _dragFrom + 1);
    } else if (velocity < -0.7) {
      target = math.min(target, _dragFrom - 1);
    } else if (target == _dragFrom && moved.abs() > _commit) {
      target = _dragFrom + (moved > 0 ? 1 : -1);
    }
    _settleTo(target, velocity: velocity);
  }

  /// Runs the grid to [target], keeping whatever speed the gesture ended
  /// with so the hand-off is invisible.
  void _settleTo(double target, {double velocity = 0}) {
    final to = target.clamp(-1.0, 1.0);
    if (_expansion.value == to) return;
    _expansion.animateWith(
      _Glide(from: _expansion.value, to: to, velocity: velocity, full: _snap),
    );
  }

  /// A tap steps one state along instead of asking for the whole pull: from
  /// the month to the opened month, back to the month, on down to the week.
  void _toggleExpansion() {
    final state = _expansion.value.round();
    if (state >= 1) _tapDirection = -1;
    if (state <= -1) _tapDirection = 1;
    _settleTo((state + _tapDirection).toDouble());
  }

  /// How many week rows the grid of [month] needs.
  int _rowsOf(DateTime month, bool mondayFirst) {
    final first = calendarDay(month.year, month.month);
    final lead = mondayFirst ? first.weekday - 1 : first.weekday % 7;
    final days = DateTime.utc(month.year, month.month + 1, 0).day;
    return ((lead + days) / 7).ceil();
  }

  /// Moves to [day], sliding the day below the grid across to it and taking
  /// the month with it when the day is in another one. With [jump], both are
  /// cut to instead: a week turned by a swipe has already moved the grid,
  /// and seven days sliding past under it in a quarter second is a smear.
  void _selectDay(DateTime day, {bool openSheet = true, bool jump = false}) {
    if (day != _selected) {
      setState(() => _selected = day);
      // Both pagers report every page their animation passes through, and a
      // jump of a week reports six days nobody chose. Each of those was taken
      // for a new pick and sent the other pager off after it, which is how
      // tapping Today moved the selection back but left the grid a month away.
      _driving = true;
      Future.wait([
        _goToDayPage(day, jump: jump),
        _goToMonthOf(day, jump: jump),
        _goToWeekOf(day),
      ]).whenComplete(() {
        if (mounted) _driving = false;
      });
    }
    // Picking a day when the grid fills the screen means wanting to see that
    // day. There is nowhere left on the screen to list it out, so it opens on
    // top of the month instead — and the month is still there underneath when
    // the card is dismissed.
    // In a desktop's wide window the day is already down the side.
    if (openSheet && !_wide && _expansion.value > 0.5) {
      showDaySheet(context, day);
    }
  }

  DateTime _monthOfPage(int page) =>
      DateTime(_baseMonth.year, _baseMonth.month + (page - _basePage));

  DateTime _dayOfPage(int page) =>
      page == _heldPage ? _heldDay! : addDays(_dayAnchor, page - _baseDayPage);

  /// The furthest the day pager slides past every day between: the six
  /// weeks a month's grid can show.
  static const _passThrough = 42;

  Future<void> _goToPage(int page, {PageController? pager}) async {
    final controller = pager ?? _controller;
    if (_wide && MediaQuery.disableAnimationsOf(context)) {
      controller.jumpToPage(page);
    } else {
      await controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// Slides the day panel to [day], past the days between, for anything
  /// within a grid's span ([_passThrough]): any day picked on the month on
  /// show, and the first or today a turned month lands on. Further than
  /// that — Today from months away — is not worth watching scroll past, so
  /// it is brought in as the very next page, on the side it lies on, and
  /// slid across alone. The span was ten days once, and a day picked two
  /// weeks off came in as if it were the next one, where one a week off
  /// passed through the week.
  Future<void> _goToDayPage(DateTime day, {bool jump = false}) async {
    if (!_dayController.hasClients) return;
    final page = _baseDayPage + daysBetween(_dayAnchor, day);
    final current = _dayController.page?.round() ?? page;
    if (current == page) return;
    if (jump) {
      _dayController.jumpToPage(page);
      return;
    }
    var target = page;
    if ((current - page).abs() > _passThrough) {
      // Move the anchor rather than the controller, so nothing jumps: the
      // page on show keeps its day until it has slid off, and the next one
      // along is [day].
      target = current + (page > current ? 1 : -1);
      final leaving = _dayOfPage(current);
      setState(() {
        _heldPage = current;
        _heldDay = leaving;
        _dayAnchor = addDays(day, -(target - _baseDayPage));
      });
    }
    await _dayController.animateToPage(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
    // Let go of the held page only if no later move has taken it over.
    if (mounted && target != page && _heldPage == current) {
      setState(() => _heldPage = _heldDay = null);
    }
  }

  /// Brings the grid round to the month [day] falls in, if it is not there.
  /// A couple of months slide past; a year is cut to, for the same reason.
  Future<void> _goToMonthOf(DateTime day, {bool jump = false}) async {
    final page =
        _basePage +
        (day.year - _baseMonth.year) * 12 +
        (day.month - _baseMonth.month);
    if (!_controller.hasClients) return;
    final current = _controller.page?.round() ?? page;
    if (current == page) return;
    if (!jump && !_wideWeek && (current - page).abs() <= 3) {
      await _goToPage(page);
    } else {
      _controller.jumpToPage(page);
    }
  }

  /// The first day of the week [day] is in, as Settings starts weeks.
  static DateTime _weekStartOf(DateTime day, bool mondayFirst) =>
      addDays(day, -(mondayFirst ? day.weekday - 1 : day.weekday % 7));

  bool get _mondayFirst => context.read<SettingsProvider>().weekStartsMonday;

  int _weekPageOf(DateTime day, bool mondayFirst) =>
      _baseWeekPage +
      daysBetween(
            _weekStartOf(_baseDay, mondayFirst),
            _weekStartOf(day, mondayFirst),
          ) ~/
          7;

  /// The day a week page stands for: the selected one's weekday in that
  /// week, so turning weeks keeps to Tuesdays if a Tuesday was picked.
  DateTime _dayOfWeekPage(int page, bool mondayFirst) {
    final start = _weekStartOf(_baseDay, mondayFirst);
    final weekday = daysBetween(
      _weekStartOf(_selected, mondayFirst),
      _selected,
    );
    return addDays(start, (page - _baseWeekPage) * 7 + weekday);
  }

  /// Brings the week pager round to [day]'s week: a slide to the next or
  /// last one while it is on show, a cut otherwise.
  Future<void> _goToWeekOf(DateTime day) async {
    if (!_weekController.hasClients) return;
    final page = _weekPageOf(day, _mondayFirst);
    final current = _weekController.page?.round() ?? page;
    if (current == page) return;
    if (identical(_visiblePager, _weekController) &&
        (current - page).abs() == 1) {
      await _goToPage(page, pager: _weekController);
    } else {
      _weekController.jumpToPage(page);
    }
  }

  /// How far a wheel has turned since it last turned a page, and whether
  /// that page is still turning.
  double _wheeled = 0;
  bool _wheelTurning = false;

  /// A mouse wheel over the grid turns the month, or the week while the
  /// grid rests on its week. The grid is swiped and has no arrows, and a
  /// swipe with a mouse is a drag nobody would think to try; the wheel is
  /// what a hand on a mouse reaches for. One page a notch, and the next
  /// only once that one has landed: a trackpad sends a stream of small
  /// turns where a wheel sends one large one, and each of them a page
  /// would be a year gone by in one stroke.
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final delta = event.scrollDelta;
    // Sideways is the pager's own to follow.
    if (delta.dy.abs() <= delta.dx.abs()) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (_wheelTurning || _carry.task != null) return;
      if (_wheeled.sign != delta.dy.sign) _wheeled = 0;
      _wheeled += delta.dy;
      if (_wheeled.abs() < 40) return;
      final step = _wheeled.sign.toInt();
      _wheeled = 0;
      _wheelTurning = true;
      _turnVisiblePage(step).whenComplete(() => _wheelTurning = false);
    });
  }

  void _onWeekPageChanged(int i) {
    if (_driving || (_wide && !_wideWeek)) return;
    final day = _dayOfWeekPage(i, _mondayFirst);
    if (day == _selected) return;
    _selectDay(day, openSheet: false, jump: true);
  }

  /// A month arrives under the grid: load it, and move the selection into it
  /// unless it is already there — swiping the days across a month boundary
  /// brings the month with it, and must not have the month answer back.
  void _onMonthPageChanged(int i) {
    final month = _monthOfPage(i);
    final carried = _carry.task;
    context.read<TaskProvider>().loadMonth(month, keep: carried?.dueDay);
    context.read<EventsProvider?>()?.cover(month);
    // The header reads its month off the controller, so every page change
    // owes it a frame — including the ones we drove ourselves, which take no
    // other path back into build.
    setState(() {});
    // A task carried across months: the day it was picked up from is still
    // the day below the grid, holding its list, until the carry is over.
    if (_driving || carried != null || _wideWeek) return;
    _followMonth(month);
  }

  /// Picks the day to show for a month the grid has been turned to: today
  /// if it is in it, its first otherwise.
  void _followMonth(DateTime month) {
    if (_selected.year == month.year && _selected.month == month.month) return;
    final today = dayOf(DateTime.now());
    final day = (today.year == month.year && today.month == month.month)
        ? today
        : month;
    _selectDay(day, openSheet: false);
  }

  void _onDayPageChanged(int i) {
    if (_driving) return;
    final day = _dayOfPage(i);
    // Fired by our own animation towards the day already chosen.
    if (day == _selected) return;
    _selectDay(day, openSheet: false);
  }

  void _jumpToToday() {
    final today = dayOf(DateTime.now());
    if (today == _selected) {
      context.read<TaskProvider>().loadMonth(DateTime(today.year, today.month));
      return;
    }
    _selectDay(today, openSheet: false);
  }

  /// How long a carried card has to be held at the side of the grid before
  /// the month turns, and how long between turns after that. Held, not
  /// touched: the outer columns are days too, and a card passing through
  /// one on its way to be dropped there must not set the month going.
  static const _edgeHold = Duration(milliseconds: 600);
  static const _edgeRepeat = Duration(milliseconds: 900);

  /// How close to the side of the grid counts as at it — under half a day's
  /// width, so the outer days can still be aimed at.
  static const _edgeWidth = 24.0;

  /// Which way the month is about to turn while a card is held at a side.
  int _edge = 0;

  /// The same, for the hints drawn at the sides, which only need to hear
  /// when it changes.
  final _edgeShown = ValueNotifier<int>(0);

  /// How far into the hold before the next turn: the side being held fills
  /// over it, so the wait is something to watch rather than a pause that
  /// looks like nothing happening.
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: _edgeHold,
  );
  Timer? _turning;
  bool _carrying = false;

  /// Turns the month under a card held at either side of the grid, and puts
  /// the day below the grid back in step once the carry is over.
  void _watchEdges() {
    final active = _carry.active;
    if (_carrying && !active) {
      _carrying = false;
      _edge = 0;
      _edgeShown.value = 0;
      _hold.value = 0;
      _turning?.cancel();
      // Turned to another month and let go without a drop: show a day of
      // the month on show, as turning it would have without a card.
      final page = _controller.hasClients
          ? (_controller.page?.round() ?? _basePage)
          : _basePage;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_carry.active && !_wideWeek) {
          _followMonth(_monthOfPage(page));
        }
      });
      return;
    }
    _carrying = active;
    if (!active) return;

    var edge = 0;
    final pointer = _carry.pointer;
    final box = _grid.currentContext?.findRenderObject() as RenderBox?;
    if (!_wideWeek &&
        pointer != null &&
        box != null &&
        box.attached &&
        box.hasSize) {
      final local = box.globalToLocal(pointer);
      if (local.dy >= 0 && local.dy < box.size.height) {
        if (local.dx < _edgeWidth) edge = -1;
        if (local.dx > box.size.width - _edgeWidth) edge = 1;
      }
    }
    if (edge == _edge) return;
    _edge = edge;
    _edgeShown.value = edge;
    _turning?.cancel();
    if (edge != 0) {
      _turning = Timer(_edgeHold, _turn);
      _hold
        ..duration = _edgeHold
        ..forward(from: 0);
    } else {
      _hold.value = 0;
    }
  }

  void _turn() {
    if (!mounted ||
        _wideWeek ||
        !_carry.active ||
        _edge == 0 ||
        !_controller.hasClients) {
      return;
    }
    final page = _controller.page?.round() ?? _basePage;
    _controller
        .animateToPage(
          page + _edge,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        )
        .then((_) => _carry.refresh());
    _turning = Timer(_edgeRepeat, _turn);
    _hold
      ..duration = _edgeRepeat
      ..forward(from: 0);
  }

  /// Where the days of the month on show fall in the grid's box, now — the
  /// grid may be anywhere between its week and its opened month.
  (MonthLayout, RenderBox)? _gridLayout() {
    final box = _grid.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    final page = _controller.hasClients
        ? (_controller.page?.round() ?? _basePage)
        : _basePage;
    final t = _wide ? (_wideWeek ? -1.0 : 0.0) : _expansion.value;
    final layout = MonthLayout(
      month: _wideWeek ? _selected : _monthOfPage(page),
      mondayFirst: context.read<SettingsProvider>().weekStartsMonday,
      selected: _selected,
      weekCollapse: t < 0 ? -t : 0,
      size: box.size,
    );
    return (layout, box);
  }

  /// The day a carried card is held over in the grid, unless it is the day
  /// the card already belongs to.
  DateTime? _dayUnder(Task task, Offset global) {
    final found = _gridLayout();
    if (found == null) return null;
    final (layout, box) = found;
    final day = layout.dayAt(box.globalToLocal(global));
    return day == null || day == task.dueDay ? null : day;
  }

  /// Over the grid, a carried card is drawn as a tile the size of a day,
  /// under the finger and moving with it. Not in the day: the day it would
  /// land on is the outline's to say, and a tile that jumped from cell to
  /// cell was asked to "move freely without sticking".
  Rect? _dayTile(Offset global) {
    final found = _gridLayout();
    if (found == null) return null;
    final (layout, box) = found;
    if (!(Offset.zero & box.size).contains(box.globalToLocal(global))) {
      return null;
    }
    // Held to a day's shape where the rows are tall — the week view's single
    // row is most of the grid.
    final cell = layout.cellSize;
    final tile = Rect.fromCenter(
      center: global,
      // A desktop's day is far larger than a tile needs to be to be read
      // as one going into it.
      width: math.min(cell.width - 4, 150),
      height: math.min(math.min(cell.height, cell.width) - 6, 64),
    );
    // Kept on the grid: held at a side to turn the month, a tile centred on
    // the finger was half off the screen.
    final grid = box.localToGlobal(Offset.zero) & box.size;
    return tile.shift(
      Offset(
        tile.left < grid.left
            ? grid.left - tile.left
            : math.min(0, grid.right - tile.right),
        tile.top < grid.top
            ? grid.top - tile.top
            : math.min(0, grid.bottom - tile.bottom),
      ),
    );
  }

  /// The cell of the day a carried card would be put down on, on the screen.
  Rect? _cellOf(DateTime day) {
    final found = _gridLayout();
    if (found == null) return null;
    final (layout, box) = found;
    final cell = layout.rectOf(day);
    if (cell == null) return null;
    // Clipped to the grid: in the week view the rows above and below are
    // slid out of its window.
    final visible = cell.intersect(Offset.zero & box.size);
    if (visible.isEmpty) return null;
    return box.localToGlobal(visible.topLeft) & visible.size;
  }

  Future<void> _openEditor([Task? task]) =>
      openTaskForm(context, task: task, initialDate: _selected);

  /// A card carried onto a day of the month and let go there.
  void _onCarried(Task task, DateTime day) {
    // Put down in another month, the day it went to is the one shown — the
    // day it came from is a turn or more away and no longer loaded.
    if (day.year != _selected.year || day.month != _selected.month) {
      _selectDay(day, openSheet: false);
    }
    context.read<TaskProvider>().moveAllToDay(
      Selection.carried(context, task),
      day,
    );
  }

  /// The day's tasks, as both layouts draw them: under the grid in a pager
  /// on a phone, and on a desktop down the side, where none of the drags
  /// that move a phone's grid are passed.
  Widget _dayPanel(
    DateTime day,
    TaskProvider provider,
    SettingsProvider settings,
    EventsProvider? events, {
    bool moves = true,
  }) {
    return _DayPanel(
      date: day,
      tasks: provider.tasksForDay(day),
      holidays:
          provider.daysAround(settings.effectiveHolidayCountry, day)[day] ??
          const <Holiday>[],
      events: events?.on(day) ?? const [],
      lists: provider.lists,
      onDragStart: moves ? _onDragStart : null,
      onDrag: moves ? _onDrag : null,
      onDragEnd: moves ? _onDragEnd : null,
      onPull: moves ? _onPull : null,
      onPullStart: moves ? _onPullStart : null,
      onPullEnd: moves ? _onPullEnd : null,
      onScrolled: moves ? _onListScrolled : null,
      physics: moves ? _dayListPhysics : null,
      controller: moves ? _dayLists : null,
      onOpen: _openEditor,
      onToggle: (task) => tickOff(context, task),
      isLeaving: provider.isLeaving,
      isTicking: provider.isTicking,
      rearranging: provider.rearranging,
      onReorder: provider.reorder,
      carry: _carry,
      hidden: moves ? _panelHidden : null,
      hours: settings.dayAsHours,
      onHours: (on) => settings.update(dayAsHours: on),
    );
  }

  /// The desktop's grid and the selected day stand side by side, with the
  /// same day pane while the grid changes between week and month views.
  Widget _buildWide(
    AppPalette p,
    TaskProvider provider,
    SettingsProvider settings,
    EventsProvider? events,
    DateTime shownMonth,
  ) {
    final mondayFirst = settings.weekStartsMonday;
    final country = settings.effectiveHolidayCountry;
    return SelectionScope(
      child: UndoScope(
        child: AppScaffold(
          resizeToAvoidBottomInset: false,
          body: CarryArea<DateTime>(
            carry: _carry,
            onDrop: _onCarried,
            child: CarryMark<DateTime>(
              carry: _carry,
              mark: _cellOf,
              line: false,
              child: DragWithin(
                child: LayoutBuilder(
                  builder: (context, box) {
                    // The day keeps the form's width where there is room,
                    // so the form covers it and nothing else; in a narrow
                    // window it gives some of that to the month.
                    final side =
                        (box.maxWidth - 7 * _roomyDay - 2 * MonthLayout.inset)
                            .clamp(300.0, Desk.side);
                    final cell =
                        (box.maxWidth - side - 2 * MonthLayout.inset) / 7;
                    // Days too narrow for a desktop's titles keep a phone's.
                    final sizes = cell >= _roomyDay
                        ? MonthSizes.desk
                        : MonthSizes.phone;
                    return Row(
                      children: [
                        Expanded(
                          child: SurfaceBox(
                            colour: p.calendar,
                            surface: Surface.calendar,
                            child: Column(
                              children: [
                                _WideCalendarHeader(
                                  title: Dates.monthYear(
                                    _wideWeek ? _selected : shownMonth,
                                  ),
                                  view: _desktopView,
                                  onView: _selectDesktopView,
                                  onPrevious: () => _step(months: -1),
                                  onNext: () => _step(months: 1),
                                  onToday: _jumpToToday,
                                ),
                                WeekdayRow(
                                  mondayFirst: mondayFirst,
                                  expansion:
                                      _desktopView ==
                                          _DesktopCalendarView.expanded
                                      ? 1
                                      : 0,
                                  sizes: sizes,
                                ),
                                Expanded(
                                  child: _wideGrid(
                                    provider,
                                    events,
                                    shownMonth,
                                    sizes,
                                    mondayFirst: mondayFirst,
                                    country: country,
                                  ),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),
                        ),
                        Container(
                          width: side,
                          // Ruled off from the month: in the light theme
                          // the two grounds are one white.
                          decoration: BoxDecoration(
                            border: Border(left: BorderSide(color: p.border)),
                          ),
                          child: SurfaceBox(
                            surface: Surface.panel,
                            child: Material(
                              type: MaterialType.transparency,
                              child: Column(
                                children: [
                                  Expanded(
                                    child: Stack(
                                      children: [
                                        _dayPanel(
                                          _selected,
                                          provider,
                                          settings,
                                          events,
                                          moves: false,
                                        ),
                                        Positioned(
                                          left: 0,
                                          right: 0,
                                          bottom: 0,
                                          child: GroundFade(ground: p.panel),
                                        ),
                                      ],
                                    ),
                                  ),
                                  QuickAddBar(
                                    date: _selected,
                                    controller: _quickAdd,
                                    onSubmit: _addQuickTask,
                                    onFullForm: () => _openEditor(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _wideGrid(
    TaskProvider provider,
    EventsProvider? events,
    DateTime shownMonth,
    MonthSizes sizes, {
    required bool mondayFirst,
    required String? country,
  }) => LayoutBuilder(
    builder: (context, box) {
      final rows = _rowsOf(shownMonth, mondayFirst);
      final compactHeight = math.min(box.maxHeight, rows * 56.0);
      final expanded = _desktopView == _DesktopCalendarView.expanded;

      Widget grid(DateTime month, DateTime selected, {bool week = false}) =>
          MonthGrid(
            month: month,
            selected: selected,
            mondayFirst: mondayFirst,
            tasksByDay: provider.tasksByDay,
            holidaysByDay: provider.daysAround(country, month),
            eventsByDay: events?.byDay ?? const {},
            lists: provider.lists,
            expansion: expanded && !week ? 1 : 0,
            weekCollapse: week ? 1 : 0,
            sizes: sizes,
            onSelect: _selectDay,
            onOpen: _openFromMonth,
            onMove: _moveInMonth,
          );

      // Keep the hidden pager in step without laying out its day cells.
      // Switching the view then reveals the matching week or month.
      Widget pager({required bool hidden, required Widget child}) => Offstage(
        offstage: hidden,
        child: ExcludeFocus(excluding: hidden, child: child),
      );

      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          key: _grid,
          height: switch (_desktopView) {
            _DesktopCalendarView.week =>
              compactHeight / rows * MonthLayout.weekScale,
            _DesktopCalendarView.compact => compactHeight,
            _DesktopCalendarView.expanded => box.maxHeight,
          },
          child: Listener(
            onPointerSignal: _onWheel,
            child: Stack(
              fit: StackFit.expand,
              children: [
                pager(
                  hidden: _wideWeek,
                  child: PageView.builder(
                    key: const PageStorageKey('calendar-month'),
                    controller: _controller,
                    onPageChanged: _onMonthPageChanged,
                    itemBuilder: (context, i) => _wideWeek
                        ? const SizedBox.shrink()
                        : grid(_monthOfPage(i), _selected),
                  ),
                ),
                pager(
                  hidden: !_wideWeek,
                  child: PageView.builder(
                    key: const PageStorageKey('calendar-week'),
                    controller: _weekController,
                    onPageChanged: _onWeekPageChanged,
                    itemBuilder: (context, i) {
                      if (!_wideWeek) return const SizedBox.shrink();
                      final day = _dayOfWeekPage(i, mondayFirst);
                      return grid(
                        DateTime(day.year, day.month),
                        day,
                        week: true,
                      );
                    },
                  ),
                ),
                if (!_wideWeek)
                  IgnorePointer(
                    child: _EdgeHints(
                      carry: _carry,
                      edge: _edgeShown,
                      hold: _hold,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  /// The narrowest a day of the month is given a desktop's measures
  /// ([MonthSizes.desk]): room for ten letters of a title.
  static const _roomyDay = 72.0;

  /// A title clicked in the month: its task is opened, and its day picked,
  /// so the day down the side is the one the form is about.
  void _openFromMonth(Task task) {
    final day = task.dueDay;
    if (day != null) _selectDay(day, openSheet: false);
    _openEditor(task);
  }

  /// A title dragged to another day of the month. Offered back as a card
  /// put off is, in the day's add row.
  void _moveInMonth(Task task, DateTime day) => PutOff.move(
    _grid.currentContext ?? context,
    task,
    day,
    Icons.event_outlined,
  );

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    // The shell keeps Calendar mounted to remember its scroll position.
    // While it is hidden, Schedule edits do not need to rebuild its grids.
    // Showing Calendar reads the month and wakes it through monthRead.
    final active = TickerMode.getNotifier(context);
    context.select<TaskProvider, Object?>(
      (tasks) => active.value
          ? (tasks.tasksByDay, tasks.lists, tasks.specialDays)
          : null,
    );
    final provider = context.read<TaskProvider>();
    final settings = context.watch<SettingsProvider>();
    final mondayFirst = settings.weekStartsMonday;
    final country = settings.effectiveHolidayCountry;
    // Nullable so a screen pumped without the phone's calendars still draws.
    final events = eventsOnShow(context);
    final page = _controller.hasClients
        ? (_controller.page?.round() ?? _basePage)
        : _basePage;
    final shownMonth = _monthOfPage(page);
    if (_wide) return _buildWide(p, provider, settings, events, shownMonth);
    final monthOnGround = Look.current.calendarUsesGround(
      Theme.of(context).brightness,
    );
    final month = monthOnGround ? p.bg : p.calendar;
    // The tab bar's room at the foot of the screen, which the day runs on
    // under and the field rests in.
    final foot = BarRoom.of(context);
    final fadeMonth = monthOnGround && foot == 0
        ? SurfaceBox.groundColourOf(context)
        : month;
    final field = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const KeyboardNumbers(),
        QuickAddBar(
          date: _selected,
          controller: _quickAdd,
          onSubmit: _addQuickTask,
          onFullForm: () => _openEditor(),
        ),
      ],
    );

    return SelectionScope(
      child: UndoScope(
        child: AppScaffold(
          // The month keeps the height it had when the keyboard arrives; the add
          // field lifts over it instead of the body being shortened underneath.
          resizeToAvoidBottomInset: false,
          // The calendar's surface is drawn once, behind the whole screen:
          // the status bar, the header, the month and the strip under the
          // tab bar are one piece of it. Drawn in a box of its own each, a
          // colour or effects set for it left the status bar on the ground
          // and each box's effects ending at its edges. It is cut away
          // where the day stands, which is on the ground as on Schedule:
          // under a see-through panel the month's colour read through, and
          // the day and the month as one field.
          body: Stack(
            children: [
              Positioned.fill(
                child: ClipPath(
                  key: _backdrop,
                  clipper: _AroundPanel(
                    panel: _panel,
                    backdrop: _backdrop,
                    reclip: _expansion,
                  ),
                  child: SurfaceBox(
                    colour: p.calendar,
                    surface: Surface.calendar,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
              SafeArea(
                // The backdrop covers the status bar, and the header's
                // controls sit below it.
                left: false,
                right: false,
                bottom: false,
                child: Column(
                  children: [
                    Column(
                      children: [
                        _MonthBar(
                          title: Dates.monthTitle(shownMonth),
                          onToday: _jumpToToday,
                          onSearch: () => openSearch(context),
                        ),
                        AnimatedBuilder(
                          animation: _expansion,
                          builder: (context, _) => WeekdayRow(
                            mondayFirst: mondayFirst,
                            expansion: math.max(0.0, _expansion.value),
                          ),
                        ),
                      ],
                    ),
                    Expanded(
                      child: Stack(
                        children: [
                          // A card picked up in the day's list can be carried up onto
                          // the month and let go on another day. The calendar is its
                          // box rather than the list, and the day it would land on is
                          // outlined over everything, the card included.
                          CarryArea<DateTime>(
                            carry: _carry,
                            onDrop: _onCarried,
                            child: CarryMark<DateTime>(
                              carry: _carry,
                              mark: _cellOf,
                              line: false,
                              child: DragWithin(
                                child: LayoutBuilder(
                                  builder: (context, box) {
                                    // Three heights: one week, the compact month, and the month
                                    // opened to the whole area. Whatever the grid leaves goes to the
                                    // selected day's tasks.
                                    // The day runs on under the tab bar; the grid
                                    // is sized to what the bar leaves.
                                    final available = box.maxHeight - foot;
                                    // Enough height that a day can show a couple of lines under its
                                    // number, without taking the list's half of the screen.
                                    final month = (available * 0.52).clamp(
                                      240.0,
                                      340.0,
                                    );
                                    final rows = _rowsOf(
                                      shownMonth,
                                      mondayFirst,
                                    );
                                    final week =
                                        month / rows * MonthLayout.weekScale;
                                    final opened = available - _handleHeight;
                                    _rangeUp = (opened - month).clamp(
                                      1.0,
                                      double.infinity,
                                    );
                                    _rangeDown = (month - week).clamp(
                                      1.0,
                                      double.infinity,
                                    );
                                    final listHeight = math.max(
                                      0.0,
                                      available - month - _handleHeight,
                                    );
                                    _available = available;
                                    _monthHeight = month;
                                    _weekHeight = week;

                                    // Built here rather than in the builder below, so
                                    // the same widget is handed back on every frame and
                                    // the month is never rebuilt to follow the drag: it
                                    // follows `_expansion` itself (see MonthGrid).
                                    final monthPager = GestureDetector(
                                      // Vertical drags open the grid; the PageView keeps
                                      // the horizontal ones for changing month. Opaque,
                                      // so a drag that starts on the padding around a day
                                      // cell is caught too rather than falling through.
                                      behavior: HitTestBehavior.opaque,
                                      onVerticalDragStart: _onDragStart,
                                      onVerticalDragUpdate: _onDrag,
                                      onVerticalDragEnd: _onDragEnd,
                                      child: Listener(
                                        onPointerSignal: _onWheel,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            // Keep both pagers laid out while showing only
                                            // the one that owns the grid in this state.
                                            ValueListenableBuilder<bool>(
                                              valueListenable: _weekShown,
                                              builder:
                                                  (context, shown, pager) =>
                                                      Offstage(
                                                        offstage: shown,
                                                        child: pager,
                                                      ),
                                              child: PageView.builder(
                                                key: const PageStorageKey(
                                                  'calendar-month',
                                                ),
                                                controller: _controller,
                                                onPageChanged:
                                                    _onMonthPageChanged,
                                                itemBuilder: (context, i) =>
                                                    MonthGrid(
                                                      month: _monthOfPage(i),
                                                      selected: _selected,
                                                      mondayFirst: mondayFirst,
                                                      tasksByDay:
                                                          provider.tasksByDay,
                                                      holidaysByDay: provider
                                                          .daysAround(
                                                            country,
                                                            _monthOfPage(i),
                                                          ),
                                                      eventsByDay:
                                                          events?.byDay ??
                                                          const {},
                                                      lists: provider.lists,
                                                      animation: _expansion,
                                                      openHeight: opened,
                                                      compactHeight: month,
                                                      onSelect: _selectDay,
                                                    ),
                                              ),
                                            ),
                                            // Over the month while the grid rests on
                                            // the week, so a swipe there turns a week.
                                            // Kept in the tree when hidden, so it can be
                                            // driven to the selected week at any time.
                                            ValueListenableBuilder<bool>(
                                              valueListenable: _weekShown,
                                              builder:
                                                  (context, shown, pager) =>
                                                      Offstage(
                                                        offstage: !shown,
                                                        child: pager,
                                                      ),
                                              // Laid out at the week's height,
                                              // the only one it is shown at:
                                              // hidden it is still laid out, and
                                              // followed the grid's height on
                                              // every frame of opening.
                                              child: OverflowBox(
                                                alignment: Alignment.topCenter,
                                                minHeight: week,
                                                maxHeight: week,
                                                child: PageView.builder(
                                                  key: const PageStorageKey(
                                                    'calendar-week',
                                                  ),
                                                  controller: _weekController,
                                                  onPageChanged:
                                                      _onWeekPageChanged,
                                                  itemBuilder: (context, i) {
                                                    final day = _dayOfWeekPage(
                                                      i,
                                                      mondayFirst,
                                                    );
                                                    final shown = DateTime(
                                                      day.year,
                                                      day.month,
                                                    );
                                                    return MonthGrid(
                                                      month: shown,
                                                      selected: day,
                                                      mondayFirst: mondayFirst,
                                                      tasksByDay:
                                                          provider.tasksByDay,
                                                      holidaysByDay: provider
                                                          .daysAround(
                                                            country,
                                                            shown,
                                                          ),
                                                      eventsByDay:
                                                          events?.byDay ??
                                                          const {},
                                                      lists: provider.lists,
                                                      animation:
                                                          const AlwaysStoppedAnimation(
                                                            -1.0,
                                                          ),
                                                      openHeight: opened,
                                                      compactHeight: month,
                                                      onSelect: _selectDay,
                                                    );
                                                  },
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );

                                    return AnimatedBuilder(
                                      animation: _expansion,
                                      // Hoisted out of the rebuild: nothing inside the day
                                      // pager depends on how far the month is open, only the
                                      // box it is given. Left in the builder, every card of
                                      // every day was being rebuilt on every frame of the drag.
                                      child: PageView.builder(
                                        controller: _dayController,
                                        onPageChanged: _onDayPageChanged,
                                        itemBuilder: (context, i) => _dayPanel(
                                          _dayOfPage(i),
                                          provider,
                                          settings,
                                          events,
                                        ),
                                      ),
                                      builder: (context, pager) {
                                        final t = _expansion.value;
                                        final gridHeight = _gridAt(t);
                                        final panelVisible =
                                            (available -
                                                    gridHeight -
                                                    _handleHeight)
                                                .clamp(0.0, available);
                                        // The week's height all the way between
                                        // it and the month, which it is never
                                        // taller than: laid out at the height
                                        // it showed, the day's list was laid out
                                        // again on every frame of the drag.
                                        final panelLayout = t < 0
                                            ? math.max(listHeight, _weekPanel)
                                            : listHeight;
                                        _panelVisible = panelVisible;
                                        return Column(
                                          children: [
                                            // The grid and its grip stand on the
                                            // calendar's own ground, under the
                                            // whole screen; the day below sits on
                                            // a grey of its own, so the month and
                                            // the day it is showing read as two
                                            // surfaces rather than one dark field.
                                            Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Stack(
                                                  children: [
                                                    SizedBox(
                                                      key: _grid,
                                                      height: gridHeight,
                                                      child: monthPager,
                                                    ),
                                                    // Where holding a carried task turns the month.
                                                    Positioned.fill(
                                                      child: IgnorePointer(
                                                        child: _EdgeHints(
                                                          carry: _carry,
                                                          edge: _edgeShown,
                                                          hold: _hold,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                _DragHandle(
                                                  key: calendarHandleKey,
                                                  height: _handleHeight,
                                                  expansion: t.abs(),
                                                  onDragStart: _onDragStart,
                                                  onDrag: _onDrag,
                                                  onDragEnd: _onDragEnd,
                                                  onTap: _toggleExpansion,
                                                ),
                                              ],
                                            ),
                                            // Opening, the month's black runs on
                                            // down under the tab bar, and the day
                                            // slides away beneath it until it is
                                            // off the screen: the bar's strip
                                            // stands on whatever is really there.
                                            // A grey band left under an opened
                                            // month, or the foot recoloured
                                            // black over the day, were both
                                            // asked off.
                                            // Always there, if empty: put in
                                            // only once the month opened, it
                                            // took the day's place in the
                                            // column, and the day pager was
                                            // built anew on its first page —
                                            // the list below showed another
                                            // day than the one picked.
                                            SizedBox(
                                              height: foot * t.clamp(0.0, 1.0),
                                            ),
                                            // Laid out at the larger of its compact and visible
                                            // sizes, so it fills the extra room a week view leaves
                                            // and clips away instead of overflowing as it shrinks.
                                            // Taller by the bar's room, which it
                                            // runs on under.
                                            SizedBox(
                                              key: _panel,
                                              height:
                                                  panelVisible +
                                                  foot *
                                                      (1 - t.clamp(0.0, 1.0)),
                                              child: SurfaceBox(
                                                colour: p.panel,
                                                surface: Surface.panel,
                                                child: ClipRect(
                                                  child: OverflowBox(
                                                    alignment:
                                                        Alignment.topCenter,
                                                    minHeight:
                                                        panelLayout + foot,
                                                    maxHeight:
                                                        panelLayout + foot,
                                                    child: pager,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                          // With the tab bar, the field rests in the bar's room
                          // over the foot of the day, which runs on under the bar
                          // — the same as on Schedule — and stands on nothing.
                          if (foot > 0)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: BarRoom.gestureInsetOf(context),
                              child: FieldInBarRoom(child: field),
                            )
                          else
                            // Whatever is above the field fades into it rather than
                            // being sliced off square by it — the last card in a
                            // full day used to end in a straight cut across the
                            // middle of a word. The fade belongs to the field, so it
                            // goes up with it: left at the foot of the screen it
                            // would fade the day into a strip the keyboard is
                            // sitting on, and the field, now halfway up the panel,
                            // would be back to slicing cards in half.
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: KeyboardLift(
                                child: AnimatedBuilder(
                                  animation: Listenable.merge([
                                    _expansion,
                                    KeyboardGap.instance.covered,
                                  ]),
                                  builder: (context, _) {
                                    final lift = KeyboardGap.of(context);
                                    return GroundFade(
                                      ground: _groundUnderField(
                                        p.panel,
                                        fadeMonth,
                                        lift,
                                      ),
                                      strength: _fadeStrength(lift),
                                    );
                                  },
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    // The strip paints its own surface, including its alpha.
                    if (foot == 0)
                      KeyboardLift(
                        child: AnimatedBuilder(
                          animation: Listenable.merge([
                            _expansion,
                            KeyboardGap.instance.covered,
                          ]),
                          builder: (context, child) => SurfaceBox(
                            colour: _groundUnderField(
                              p.panel,
                              month,
                              KeyboardGap.of(context),
                            ),
                            child: child!,
                          ),
                          child: field,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The calendar's surface behind the whole screen but for where the day
/// panel stands, which shows the ground under the screen, as the day did on
/// a ground of its own. Read off the panel's box as laid out; again on
/// every frame the month opens or closes ([reclip]), and on every build.
class _AroundPanel extends CustomClipper<Path> {
  final GlobalKey panel;
  final GlobalKey backdrop;

  _AroundPanel({
    required this.panel,
    required this.backdrop,
    required super.reclip,
  });

  @override
  Path getClip(Size size) {
    final whole = Offset.zero & size;
    final day = panel.currentContext?.findRenderObject();
    final behind = backdrop.currentContext?.findRenderObject();
    final cut = day is RenderBox && behind is RenderBox && day.hasSize
        ? (day.localToGlobal(Offset.zero) - behind.localToGlobal(Offset.zero) &
                  day.size)
              .intersect(whole)
        : Rect.zero;
    // The panel's rect inside the screen's, even-odd: a hole.
    final path = Path()..addRect(whole);
    if (!cut.isEmpty) {
      path
        ..fillType = PathFillType.evenOdd
        ..addRect(cut);
    }
    return path;
  }

  @override
  bool shouldReclip(_AroundPanel old) => true;
}

/// Identifies the calendar's expand/collapse grip.
/// A snap from where the grid is to [to] that starts at the speed the finger
/// left it with and comes to rest exactly at [to], at a set time.
///
/// A cubic with the starting speed and a stop at the end. The starting speed
/// is held between the average and three times it: three is the slope at
/// which the curve only just stays short of the target, so nothing ever
/// overshoots, and a faster flick is eased down from rather than let
/// shorten the glide. At least the average so a tap, which has no speed of
/// its own, sets off at once — an ease in from a standstill reads as a
/// pause before anything happens. A short distance takes a little less time
/// than a whole step, never under half of it.
class _Glide extends Simulation {
  final double from;
  final double to;
  late final double _seconds;
  late final double _slope;

  _Glide({
    required this.from,
    required this.to,
    required double velocity,
    required Duration full,
  }) {
    final distance = (to - from).abs();
    final towards = velocity * (to - from).sign;
    _seconds =
        full.inMicroseconds /
        Duration.microsecondsPerSecond *
        (0.5 + 0.5 * math.min(1.0, distance));
    _slope = (towards * _seconds / distance).clamp(1.0, 3.0);
  }

  double _s(double time) => (time / _seconds).clamp(0.0, 1.0);

  @override
  double x(double time) {
    final s = _s(time);
    final eased =
        _slope * (s * s * s - 2 * s * s + s) + (3 * s * s - 2 * s * s * s);
    return from + (to - from) * eased;
  }

  @override
  double dx(double time) {
    final s = _s(time);
    final slope = _slope * (3 * s * s - 4 * s + 1) + (6 * s - 6 * s * s);
    return (to - from) * slope / _seconds;
  }

  @override
  bool isDone(double time) => time >= _seconds;
}

/// Scroll physics that can hold a list still, handing the whole of each drag
/// on as overscroll — which is what the day panel turns into a pull on the
/// grid — and throwing no fling after it.
class _HeldScrollPhysics extends ScrollPhysics {
  final bool Function() held;

  const _HeldScrollPhysics(this.held, {super.parent});

  @override
  _HeldScrollPhysics applyTo(ScrollPhysics? ancestor) => _HeldScrollPhysics(
    held,
    // Always scrollable, so a short list still reports the drags on it.
    parent: const AlwaysScrollableScrollPhysics().applyTo(ancestor),
  );

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) => held()
      ? value - position.pixels
      : super.applyBoundaryConditions(position, value);

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => held() ? null : super.createBallisticSimulation(position, velocity);
}

const calendarHandleKey = Key('calendar-handle');

/// The strip between the grid and the day's tasks. It draws nothing — the
/// month is dragged by the grid itself — but it keeps a band of its own for
/// drags and taps, so neither lands on the list by mistake.
class _DragHandle extends StatelessWidget {
  final double height;
  final double expansion;
  final ValueChanged<DragStartDetails> onDragStart;
  final ValueChanged<DragUpdateDetails> onDrag;
  final ValueChanged<DragEndDetails> onDragEnd;
  final VoidCallback onTap;

  const _DragHandle({
    super.key,
    required this.height,
    required this.expansion,
    required this.onDragStart,
    required this.onDrag,
    required this.onDragEnd,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onVerticalDragStart: onDragStart,
      onVerticalDragUpdate: onDrag,
      onVerticalDragEnd: onDragEnd,
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Semantics(
        button: true,
        label: expansion > 0.5
            ? S.of(context).collapseMonth
            : S.of(context).expandMonth,
        child: SizedBox(height: height, width: double.infinity),
      ),
    );
  }
}

/// Identifies the month name in the calendar header.
const monthTitleKey = Key('month-title');

/// The calendar's own header, in two rows: the controls across the top, and
/// the month name alone on the row under them. Sharing one row meant the name
/// had to be kept clear of whatever sat beside it, and it lost width on a
/// narrow phone to buttons it was nowhere near.
class _MonthBar extends StatelessWidget {
  final String title;
  final VoidCallback onToday;
  final VoidCallback onSearch;

  const _MonthBar({
    required this.title,
    required this.onToday,
    required this.onSearch,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      children: [
        SizedBox(
          height: 48,
          child: Row(
            children: [
              const Spacer(),
              IconButton(
                icon: Icon(Icons.search, color: p.muted),
                tooltip: S.of(context).search,
                onPressed: onSearch,
              ),
              TodayButton(onTap: onToday),
              const SizedBox(width: 6),
            ],
          ),
        ),
        // Between the controls and the month's name, where Schedule has it
        // under its own header, so it is in one place on both screens.
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 6),
          child: SizedBox(
            width: double.infinity,
            child: GroupChips(ground: AppTheme.of(context).calendar),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: Text(
            title,
            key: monthTitleKey,
            maxLines: 1,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ],
    );
  }
}

/// Desktop navigation and direct access to the three calendar views.
class _WideCalendarHeader extends StatelessWidget {
  final String title;
  final _DesktopCalendarView view;
  final ValueChanged<_DesktopCalendarView> onView;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onToday;

  const _WideCalendarHeader({
    required this.title,
    required this.view,
    required this.onView,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final week = view == _DesktopCalendarView.week;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 10, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  key: monthTitleKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                icon: Icon(Icons.chevron_left, color: p.muted),
                tooltip: week ? s.previousWeek : s.previousMonth,
                onPressed: onPrevious,
              ),
              TodayButton(onTap: onToday),
              IconButton(
                icon: Icon(Icons.chevron_right, color: p.muted),
                tooltip: week ? s.nextWeek : s.nextMonth,
                onPressed: onNext,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Island(
            child: IslandRow(
              children: [
                for (final (option, label) in [
                  (_DesktopCalendarView.week, s.calendarWeek),
                  (_DesktopCalendarView.compact, s.calendarCompactMonth),
                  (_DesktopCalendarView.expanded, s.calendarExpandedMonth),
                ])
                  IslandTab(
                    label: label,
                    selected: option == view,
                    onTap: () => onView(option),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One day under the grid: its bar and its tasks. The days sit side by side
/// in a pager, so changing the day slides the next one in from the edge
/// rather than swapping the list out where it stands — and the days can be
/// swiped through directly.
class _DayPanel extends StatelessWidget {
  final DateTime date;
  final List<Task> tasks;
  final List<Holiday> holidays;
  final List<CalendarEvent> events;
  final List<TaskList> lists;

  /// The drags that move the grid, taken by the bar and by an empty day.
  /// All of these down to [controller] are null in a desktop's wide window,
  /// where the grid does not move and the day is only a list.
  final ValueChanged<DragStartDetails>? onDragStart;
  final ValueChanged<DragUpdateDetails>? onDrag;
  final ValueChanged<DragEndDetails>? onDragEnd;

  /// Pulling the day's list past either of its ends drives the grid. The
  /// panel is most of the screen, and a swipe on it that had nowhere else to
  /// go should open or close the month rather than do nothing at all.
  final void Function(double delta)? onPull;
  final VoidCallback? onPullStart;
  final ValueChanged<DragEndDetails?>? onPullEnd;

  /// The list moving under a finger, which makes the rest of that drag a
  /// scroll and no pull on the grid.
  final VoidCallback? onScrolled;

  /// Keeps the list still while the grid is above its week (see
  /// `_listHeld`), so every drag on it reaches [onPull].
  final ScrollPhysics? physics;
  final ScrollController? controller;
  final ValueChanged<Task> onOpen;
  final ValueChanged<Task> onToggle;
  final bool Function(Task) isLeaving;
  final bool Function(Task) isTicking;
  final Listenable rearranging;
  final ValueChanged<List<Task>> onReorder;
  final Carry<DateTime> carry;

  /// How much of the panel is cut off under what shows (`_panelHidden`).
  final ValueListenable<double>? hidden;

  /// Whether the day is drawn as hours rather than as a list, and the
  /// switch on the bar that changes it.
  final bool hours;
  final ValueChanged<bool> onHours;

  const _DayPanel({
    required this.date,
    required this.tasks,
    required this.holidays,
    required this.events,
    required this.lists,
    this.onDragStart,
    this.onDrag,
    this.onDragEnd,
    this.onPull,
    this.onPullStart,
    this.onPullEnd,
    this.onScrolled,
    this.physics,
    this.controller,
    required this.onOpen,
    required this.onToggle,
    required this.isLeaving,
    required this.isTicking,
    required this.rearranging,
    required this.onReorder,
    required this.carry,
    this.hidden,
    required this.hours,
    required this.onHours,
  });

  static final _none = ValueNotifier<double>(0);

  TaskList? _listOf(Task task) {
    for (final list in lists) {
      if (list.id == task.listId) return list;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // The bar takes vertical drags too: from the week view the grid is a
        // thin strip, and this is the obvious thing to pull on. The pager
        // around it keeps the horizontal ones for changing day.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: onDragStart,
          onVerticalDragUpdate: onDrag,
          onVerticalDragEnd: onDragEnd,
          child: _DayBar(date: date, hours: hours, onHours: onHours),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              // Only a finger's drag: a fling or the list being put back at
              // its top is no pull, and ending one used to settle the grid.
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                onPullStart?.call();
              }
              if (notification is ScrollUpdateNotification &&
                  notification.dragDetails != null &&
                  notification.scrollDelta != 0) {
                onScrolled?.call();
              }
              if (notification is ScrollEndNotification) {
                onPullEnd?.call(notification.dragDetails);
              }
              // A held list (or a short one, which cannot scroll at all)
              // passes every drag on as overscroll; in the week a long one
              // does once it is back at its top — which only pulls the grid
              // if this drag has not scrolled it there.
              if (notification is OverscrollNotification &&
                  notification.dragDetails != null) {
                onPull?.call(-notification.overscroll);
              }
              return false;
            },
            // An empty day has no list to pull past its ends, so the whole
            // panel takes the drag itself, as the bar above it does. Before,
            // only the placeholder's own little scroll view answered — most
            // of the panel did nothing, and a drag on the words moved the
            // grid a few points and left it stuck between states.
            child: hours
                ? DayHours(
                    date: date,
                    tasks: tasks,
                    holidays: holidays,
                    events: events,
                    lists: lists,
                    onOpen: onOpen,
                    onToggle: onToggle,
                    isTicking: isTicking,
                    isLeaving: isLeaving,
                  )
                : tasks.isEmpty && holidays.isEmpty && events.isEmpty
                ? GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart: onDragStart,
                    onVerticalDragUpdate: onDrag,
                    onVerticalDragEnd: onDragEnd,
                    // Centred in what the tab bar leaves of the panel, of
                    // what shows of it.
                    child: ValueListenableBuilder<double>(
                      valueListenable: hidden ?? _none,
                      builder: (context, hidden, words) => Padding(
                        padding: EdgeInsets.only(
                          bottom: BarRoom.of(context) + hidden,
                        ),
                        child: words,
                      ),
                      child: EmptyState(
                        icon: Icons.event_available_outlined,
                        title: S.of(context).nothingOnDay,
                        message: S.of(context).addOneBelow,
                        scrolls: false,
                      ),
                    ),
                  )
                : ReorderableTaskList(
                    // Room to scroll the last of the day clear of the tab
                    // bar, which it runs on under.
                    padding: EdgeInsets.only(
                      top: 4,
                      bottom: 8 + BarRoom.of(context),
                    ),
                    physics: physics,
                    controller: controller,
                    ground: AppTheme.of(context).panel,
                    holidays: holidays,
                    events: events,
                    day: date,
                    tasks: tasks,
                    listOf: _listOf,
                    onOpen: onOpen,
                    onToggle: onToggle,
                    isLeaving: isLeaving,
                    isTicking: isTicking,
                    rearranging: rearranging,
                    scope: 'calendar',
                    onReorder: onReorder,
                    carry: carry,
                    // Held inside the calendar instead, grid and all: the
                    // month above is where it can be carried to.
                    penned: false,
                    // A finger's gesture; a desktop's right click has the
                    // same in a menu.
                    swipes: !Desk.wideOf(context),
                  ),
          ),
        ),
      ],
    );
  }
}

/// The bar between the grid and the day's task list: the day it is showing,
/// and the switch between the day as a list and as hours. The count and the
/// full-form button that were once beside it were noise on a bar whose job
/// is to say which day is below it; the switch is about that day.
///
/// It sits on the same ground as the day below it. A shade of its own made a
/// band across the screen and cut the day in two — the date and the things on
/// that date are one panel, and the bar is only the top of it.
class _DayBar extends StatelessWidget {
  final DateTime date;
  final bool hours;
  final ValueChanged<bool> onHours;

  const _DayBar({
    required this.date,
    required this.hours,
    required this.onHours,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            '${date.day}',
            style: TextStyle(
              color: p.text,
              fontSize: 26,
              height: 1,
              fontWeight: FontWeight.w700,
              // Digits are laid out in boxes of one width so columns of them
              // line up, which at this size leaves a hole between the ones of
              // an 11. Nothing here is in a column, so the space is pulled
              // back out.
              letterSpacing: -1.6,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            Dates.weekdayShort(date),
            style: TextStyle(
              color: p.muted,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
            ),
          ),
          const Spacer(),
          _ViewSwitch(hours: hours, onChanged: onHours),
        ],
      ),
    );
  }
}

/// The day as a list or as hours: two icons in one pill, the one in force
/// lifted. Neutral, as the app's other controls are.
class _ViewSwitch extends StatelessWidget {
  final bool hours;
  final ValueChanged<bool> onChanged;

  const _ViewSwitch({required this.hours, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    Widget half(IconData icon, String label, bool on, bool value) => Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: on,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(value),
          // As tall as the date beside it, so the bar keeps its height.
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(
              width: 38,
              height: 24,
              child: Icon(icon, size: 16, color: on ? p.text : p.faint),
            ),
          ),
        ),
      ),
    );
    return SurfaceBox(
      surface: Surface.pills,
      colour: p.field,
      radius: BorderRadius.circular(13),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: controlMotionOf(context),
                curve: Curves.easeOutCubic,
                alignment: hours
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.panelHi,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const SizedBox(width: 38, height: 24),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                half(Icons.view_agenda_outlined, s.dayAsList, !hours, false),
                half(Icons.schedule, s.dayAsHours, hours, true),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What says a carried task can be taken to another month: a small tab at
/// the middle of each side of the grid, with a chevron in it.
///
/// Both show the moment a task is carried over the month — the turning is
/// otherwise invisible until it happens, and nobody holds a card against the
/// edge of the screen on the off chance. The side the finger is at widens a
/// little and fills from the bottom over the hold ([hold]), its chevron
/// brightening and nudging outwards, so waiting there reads as the month
/// being about to go. They are in the carried tile's own terms — the add
/// field's grey, a light rim, round corners — where the first try, a
/// gradient down the whole height of each side, read as a shadow fallen
/// across the days.
class _EdgeHints extends StatelessWidget {
  final Carry<DateTime> carry;
  final ValueListenable<int> edge;
  final Animation<double> hold;

  const _EdgeHints({
    required this.carry,
    required this.edge,
    required this.hold,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([carry, edge]),
      builder: (context, _) => AnimatedOpacity(
        // Only while the card is over the month, which is when it is a tile.
        opacity: carry.shrink == null ? 0 : 1,
        duration: const Duration(milliseconds: 160),
        child: AnimatedBuilder(
          animation: hold,
          builder: (context, _) => Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [_tab(p, -1), const Spacer(), _tab(p, 1)],
          ),
        ),
      ),
    );
  }

  Widget _tab(AppPalette p, int side) {
    final held = edge.value == side;
    final fill = held ? Curves.easeOut.transform(hold.value) : 0.0;
    const height = 58.0;
    final radius = BorderRadius.circular(12);
    return Padding(
      // Narrow and close to the edge, so it stays clear of the numbers of the
      // outer days even widened — held, it covered the 18 beside it.
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        width: held ? 24 : 20,
        height: height,
        decoration: BoxDecoration(
          color: p.field,
          borderRadius: radius,
          border: Border.all(
            color: Colors.white.withValues(alpha: held ? 0.4 : 0.16),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // The hold, filling from the bottom: full is the month turning.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: height * fill,
                child: ColoredBox(color: p.text.withValues(alpha: 0.18)),
              ),
              Transform.translate(
                // Out towards the month it will turn to, a little further the
                // longer it is held.
                offset: Offset(side * 2.5 * fill, 0),
                child: Icon(
                  side < 0
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                  size: 20,
                  color: held ? p.text : p.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
