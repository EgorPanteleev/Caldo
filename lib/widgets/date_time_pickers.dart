import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart' show addDays, dayOf;
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import 'background_surface.dart';
import 'desk.dart';
import 'month_grid.dart';
import 'surface_places.dart';
import 'popups.dart';

/// Asks for a date with the app's own calendar instead of the Material
/// dialog. Returns null when the sheet is dismissed.
Future<DateTime?> showAppDatePicker({
  required BuildContext context,
  DateTime? initial,
  DateTime? firstDate,
  DateTime? lastDate,
}) {
  final now = dayOf(DateTime.now());
  return showAppSheet<DateTime>(
    context,
    child: _DateSheet(
      initial: initial ?? now,
      firstDate: firstDate ?? DateTime(now.year - 5),
      lastDate: lastDate ?? DateTime(now.year + 10),
    ),
  );
}

/// Asks for a time of day on scroll wheels instead of the Material clock
/// dial. Returns null when the sheet is dismissed.
Future<TimeOfDay?> showAppTimePicker({
  required BuildContext context,
  TimeOfDay? initial,
}) {
  return showAppSheet<TimeOfDay>(
    context,
    child: _TimeSheet(initial: initial ?? const TimeOfDay(hour: 9, minute: 0)),
  );
}

/// Asks for something the way the app asks: in a sheet from the foot of a
/// phone's screen ([PickerSheet]), and in the wide layout in a panel in the
/// middle of the window — a sheet the width of a monitor, rising from its
/// foot to offer three choices, was a phone's gesture a long way from the
/// thing that was clicked.
///
/// [maxHeight] holds a sheet that can be long, as a list of countries is.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required Widget child,
  double? maxHeight,
  bool avoidKeyboard = false,
}) {
  if (Desk.isWide(context)) {
    return showAppDialog<T>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (_) => _SheetDialog(child: child),
    );
  }
  return showDimmedSheet<T>(
    context: context,
    isScrollControlled: true,
    constraints: maxHeight == null
        ? null
        : BoxConstraints(maxHeight: maxHeight),
    builder: (context) => Padding(
      padding: EdgeInsets.only(
        bottom: avoidKeyboard ? MediaQuery.viewInsetsOf(context).bottom : 0,
      ),
      child: PickerSheet(child: child),
    ),
  );
}

/// What a sheet is in the wide layout: the same ground and the same
/// contents, rimmed all the way round and no wider than a sheet on a phone.
class _SheetDialog extends StatelessWidget {
  final Widget child;

  const _SheetDialog({required this.child});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 420,
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Material(
            color: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: p.border),
            ),
            clipBehavior: Clip.antiAlias,
            elevation: 12,
            shadowColor: Colors.black,
            child: SurfaceBox(
              surface: Surface.popups,
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 10),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The rounded panel every picker sits in, with a drag handle on top — and
/// the sheet a group is made in, which sits beside them.
class PickerSheet extends StatelessWidget {
  final Widget child;
  const PickerSheet({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Container(
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SurfaceBox(
        surface: Surface.popups,
        radius: const BorderRadius.vertical(top: Radius.circular(19)),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Scrollable, so a small screen or a large font scale can never
              // overflow the sheet — it just scrolls.
              Flexible(child: SingleChildScrollView(child: child)),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- Date -----------------------------------------------------------------

class _DateSheet extends StatefulWidget {
  final DateTime initial;
  final DateTime firstDate;
  final DateTime lastDate;

  const _DateSheet({
    required this.initial,
    required this.firstDate,
    required this.lastDate,
  });

  @override
  State<_DateSheet> createState() => _DateSheetState();
}

class _DateSheetState extends State<_DateSheet> {
  static const _basePage = 6000;

  late final DateTime _baseMonth;
  late final PageController _controller;
  late DateTime _shown;

  @override
  void initState() {
    super.initState();
    _baseMonth = DateTime(widget.initial.year, widget.initial.month);
    _shown = _baseMonth;
    _controller = PageController(initialPage: _basePage);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  DateTime _monthOfPage(int page) =>
      DateTime(_baseMonth.year, _baseMonth.month + (page - _basePage));

  void _step(int by) {
    final page = (_controller.page?.round() ?? _basePage) + by;
    _controller.animateToPage(
      page,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final mondayFirst = context.watch<SettingsProvider>().weekStartsMonday;
    final today = dayOf(DateTime.now());

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SheetHeader(
          title: Dates.monthTitle(_shown),
          onPrevious: () => _step(-1),
          onNext: () => _step(1),
        ),
        WeekdayRow(mondayFirst: mondayFirst),
        SizedBox(
          height: 290,
          child: PageView.builder(
            controller: _controller,
            onPageChanged: (i) => setState(() => _shown = _monthOfPage(i)),
            itemBuilder: (context, i) => MonthGrid(
              month: _monthOfPage(i),
              selected: widget.initial,
              mondayFirst: mondayFirst,
              firstDate: widget.firstDate,
              lastDate: widget.lastDate,
              onSelect: (day) => Navigator.of(context).pop(day),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              QuickChip(
                label: S.of(context).today,
                onTap: () => Navigator.of(context).pop(today),
              ),
              QuickChip(
                label: S.of(context).tomorrow,
                onTap: () => Navigator.of(context).pop(addDays(today, 1)),
              ),
              QuickChip(
                label: S.of(context).nextWeek,
                onTap: () => Navigator.of(context).pop(addDays(today, 7)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---- Time -----------------------------------------------------------------

/// A time as it is typed at a keyboard: "9", "930", "9:30", "21.15",
/// "9:30 pm", "9p". Null for anything that is not one.
///
/// With no AM or PM said the hour is taken as written, so "15" is three in
/// the afternoon and "9" nine in the morning on either clock.
TimeOfDay? parseClock(String text) {
  final match = RegExp(
    r'^\s*(\d{1,2})(?:\s*[:.]?\s*(\d{2}))?\s*(?:([ap])\.?m?\.?)?\s*$',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return null;
  var hour = int.parse(match[1]!);
  final minute = int.parse(match[2] ?? '0');
  final half = match[3]?.toLowerCase();
  if (half != null) {
    if (hour < 1 || hour > 12) return null;
    hour = hour % 12 + (half == 'p' ? 12 : 0);
  }
  if (hour > 23 || minute > 59) return null;
  return TimeOfDay(hour: hour, minute: minute);
}

/// The field a time can be typed into, over the wheels.
const timeFieldKey = Key('time-field');

/// The height of one row of a wheel, and of the whole drum.
const _itemExtent = 56.0;
const _wheelHeight = 224.0;

/// Where the window down the middle of the mask starts and stops: one row's
/// worth, centred, so it lines up exactly with the value a wheel parks on.
const _bandTop = (_wheelHeight - _itemExtent) / 2 / _wheelHeight;
const _bandBottom = 1 - _bandTop;

class _TimeSheet extends StatefulWidget {
  final TimeOfDay initial;
  const _TimeSheet({required this.initial});

  @override
  State<_TimeSheet> createState() => _TimeSheetState();
}

class _TimeSheetState extends State<_TimeSheet> {
  late int _hour = widget.initial.hour;
  late int _minute = widget.initial.minute;

  /// The hour as the wheel shows it: 1 to 12, with midnight and noon as 12.
  int get _hour12 => _hour % 12 == 0 ? 12 : _hour % 12;
  bool get _isPm => _hour >= 12;

  /// On a 24-hour clock there is no AM/PM wheel, and the hour wheel runs
  /// 00 to 23 — the same clock every other time in the app is written on.
  late final bool _h24 = MediaQuery.alwaysUse24HourFormatOf(context);

  /// The row of the hour wheel [hour] is on.
  int _hourItem(int hour) =>
      _h24 ? hour : (hour % 12 == 0 ? 12 : hour % 12) - 1;

  late final FixedExtentScrollController _hours = FixedExtentScrollController(
    initialItem: _hourItem(_hour),
  );
  late final FixedExtentScrollController _minutes = FixedExtentScrollController(
    initialItem: _minute,
  );
  late final FixedExtentScrollController _meridiem =
      FixedExtentScrollController(initialItem: _isPm ? 1 : 0);

  /// Four points through the day, one tap away and a single row wide.
  static const _presets = [
    TimeOfDay(hour: 9, minute: 0),
    TimeOfDay(hour: 12, minute: 0),
    TimeOfDay(hour: 15, minute: 0),
    TimeOfDay(hour: 18, minute: 0),
  ];

  @override
  void dispose() {
    _hours.dispose();
    _minutes.dispose();
    _meridiem.dispose();
    super.dispose();
  }

  /// Puts the three wheels back together into a 24-hour clock.
  void _set({int? hour12, int? minute, bool? pm}) {
    final h = hour12 ?? _hour12;
    final afternoon = pm ?? _isPm;
    setState(() {
      _hour = (h % 12) + (afternoon ? 12 : 0);
      if (minute != null) _minute = minute;
    });
  }

  void _apply(TimeOfDay time) {
    setState(() {
      _hour = time.hour;
      _minute = time.minute;
    });
    const duration = Duration(milliseconds: 240);
    _hours.animateToItem(
      _hourItem(_hour),
      duration: duration,
      curve: Curves.easeOut,
    );
    _minutes.animateToItem(_minute, duration: duration, curve: Curves.easeOut);
    if (!_h24) {
      _meridiem.animateToItem(
        _isPm ? 1 : 0,
        duration: duration,
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final current = TimeOfDay(hour: _hour, minute: _minute);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
          child: Text(
            S.of(context).selectTime,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
            ),
          ),
        ),
        // At a keyboard a time is typed. The wheels follow what is typed
        // as it becomes a time, and Enter takes it; they are still there
        // to be turned by the wheel of the mouse or dragged.
        if (onDesktop)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: SizedBox(
              width: 150,
              child: FieldSurface(
                child: TextField(
                  key: timeFieldKey,
                  autofocus: true,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.datetime,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: Dates.clock(current, h24: _h24),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: (text) {
                    final typed = parseClock(text);
                    if (typed != null) _apply(typed);
                  },
                  onSubmitted: (_) => Navigator.of(context).pop(current),
                ),
              ),
            ),
          ),
        SizedBox(
          height: _wheelHeight,
          // The band down the middle is nothing but a window in the mask — no
          // fill, no outline. Inside it the numbers are drawn at full strength
          // and outside at a fraction of it, and because that is done to the
          // pixels rather than to each number, one halfway across the edge
          // comes out bright above the line and dim below it. That split is
          // what shows a wheel standing between two values.
          child: _WheelMask(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _Wheel(
                  controller: _hours,
                  count: _h24 ? 24 : 12,
                  width: 62,
                  label: (i) =>
                      _h24 ? i.toString().padLeft(2, '0') : '${i + 1}',
                  onChanged: (i) =>
                      _h24 ? setState(() => _hour = i) : _set(hour12: i + 1),
                ),
                SizedBox(
                  width: 24,
                  child: Text(
                    ':',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: p.text,
                      fontSize: 30,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _Wheel(
                  controller: _minutes,
                  count: 60,
                  width: 62,
                  label: (i) => i.toString().padLeft(2, '0'),
                  onChanged: (i) => _set(minute: i),
                ),
                if (!_h24) ...[
                  const SizedBox(width: 10),
                  _Wheel(
                    controller: _meridiem,
                    count: 2,
                    width: 64,
                    looping: false,
                    label: (i) => i == 0 ? 'AM' : 'PM',
                    onChanged: (i) => _set(pm: i == 1),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final preset in _presets)
                QuickChip(
                  label: Dates.clock(preset, h24: _h24),
                  selected: preset.hour == _hour && preset.minute == _minute,
                  onTap: () => _apply(preset),
                ),
            ],
          ),
        ),
        // Two words, no boxes. A filled button and an outlined one either side
        // of a sheet this plain were the only heavy things in it, and they
        // were arguing over which of the two was the one to press.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
          child: Row(
            // Drawn in towards the middle rather than pushed out to the two
            // corners: pinned to the edges they read as one control at each
            // end of the sheet instead of as a pair to choose between.
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              SheetAction(
                label: S.of(context).cancel,
                onTap: () => Navigator.of(context).pop(),
              ),
              SheetAction(
                label: S.of(context).save,
                onTap: () => Navigator.of(context).pop(current),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One number wheel. The row in the middle is the bright, large, heavy one and
/// the rest are small and dim — the only thing saying which value is picked,
/// now that there is no band behind it.
///
/// One wheel of the clock. Every number on it is drawn the same size, weight
/// and colour — what marks the one the wheel is parked on is the mask over the
/// lot of them, which is bright down the middle and dim outside it.
///
/// The whole wheel goes over to the accent while a finger is on it, and back
/// to plain the moment the finger lifts — not when the spinning stops. The
/// colour is there to say what is being touched, so it leaves with the touch
/// and lets a flung wheel come to rest in plain white.
class _Wheel extends StatefulWidget {
  final FixedExtentScrollController controller;
  final int count;
  final double width;
  final String Function(int) label;
  final ValueChanged<int> onChanged;

  /// Hours and minutes run round; AM/PM has two values and an end to it.
  final bool looping;

  /// Smaller for words — a month's name — than for numbers.
  final double fontSize;

  const _Wheel({
    required this.controller,
    required this.count,
    required this.width,
    required this.label,
    required this.onChanged,
    this.looping = true,
    this.fontSize = 30,
  });

  @override
  State<_Wheel> createState() => _WheelState();
}

class _WheelState extends State<_Wheel> {
  bool _touched = false;

  void _setTouched(bool touched) {
    if (touched != _touched) setState(() => _touched = touched);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(
      color: _touched ? AppTheme.accentOf(context).color : p.text,
      fontSize: widget.fontSize,
      height: 1,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final children = [
      for (var i = 0; i < widget.count; i++)
        Center(
          child: Text(
            widget.label(i),
            style: style,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
          ),
        ),
    ];

    return Listener(
      onPointerDown: (_) => _setTouched(true),
      onPointerUp: (_) => _setTouched(false),
      onPointerCancel: (_) => _setTouched(false),
      child: SizedBox(
        width: widget.width,
        child: ListWheelScrollView.useDelegate(
          controller: widget.controller,
          itemExtent: _itemExtent,
          // Flat: a drum curls the numbers away from the eye, and the band is
          // already saying which of them is the one.
          diameterRatio: 100,
          perspective: 0.00001,
          physics: const FixedExtentScrollPhysics(),
          onSelectedItemChanged: (i) {
            HapticFeedback.selectionClick();
            widget.onChanged(i % widget.count);
          },
          childDelegate: widget.looping
              ? ListWheelChildLoopingListDelegate(children: children)
              : ListWheelChildListDelegate(children: children),
        ),
      ),
    );
  }
}

/// The mask over a set of wheels: bright in one row's height down the
/// middle, a third of that outside it, fading out at the ends.
class _WheelMask extends StatelessWidget {
  final Widget child;

  const _WheelMask({required this.child});

  @override
  Widget build(BuildContext context) => ShaderMask(
    shaderCallback: (rect) => const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0x00FFFFFF),
        Color(0x52FFFFFF),
        Color(0x52FFFFFF),
        Color(0xFFFFFFFF),
        Color(0xFFFFFFFF),
        Color(0x52FFFFFF),
        Color(0x52FFFFFF),
        Color(0x00FFFFFF),
      ],
      stops: [
        0.0,
        0.14,
        _bandTop,
        _bandTop,
        _bandBottom,
        _bandBottom,
        0.86,
        1.0,
      ],
    ).createShader(rect),
    blendMode: BlendMode.dstIn,
    child: child,
  );
}

// ---- A day of the year ----------------------------------------------------

/// A day of the year on the clock's wheels — the day, the month and a year
/// that may be left unsaid ("—", its last row), for a birthday whose year
/// is not known.
class DayWheels extends StatefulWidget {
  final int month;
  final int day;
  final int? year;
  final void Function(int month, int day, int? year) onChanged;

  const DayWheels({
    super.key,
    required this.month,
    required this.day,
    this.year,
    required this.onChanged,
  });

  /// The earliest year the wheel offers.
  static const firstYear = 1900;

  @override
  State<DayWheels> createState() => _DayWheelsState();
}

class _DayWheelsState extends State<DayWheels> {
  late int _month = widget.month;
  late int _day = widget.day;
  late int? _year = widget.year;

  /// Years run up the wheel to this one, as the days and months do, and
  /// "—" comes after it: the wheel starts there for a new day, the recent
  /// years nearest, and a drag down goes back through them.
  final _thisYear = DateTime.now().year;
  int get _years => _thisYear - DayWheels.firstYear + 1;
  int _yearItem(int? year) =>
      year == null ? _years : year - DayWheels.firstYear;

  late final _days = FixedExtentScrollController(initialItem: _day - 1);
  late final _months = FixedExtentScrollController(initialItem: _month - 1);
  late final _yearWheel = FixedExtentScrollController(
    initialItem: _yearItem(_year),
  );

  @override
  void dispose() {
    _days.dispose();
    _months.dispose();
    _yearWheel.dispose();
    super.dispose();
  }

  void _changed() => widget.onChanged(_month, _day, _year);

  @override
  Widget build(BuildContext context) {
    final code = S.of(context).code;
    final months = DateFormat.MMM(code);
    return SizedBox(
      height: _wheelHeight,
      child: _WheelMask(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Wheel(
              controller: _days,
              count: 31,
              width: 62,
              label: (i) => '${i + 1}',
              onChanged: (i) {
                _day = i + 1;
                _changed();
              },
            ),
            _Wheel(
              controller: _months,
              count: 12,
              width: 112,
              fontSize: 24,
              // Months by name, as short as the language writes them:
              // a number beside the day's would leave which is which to
              // the reader's habits.
              label: (i) => months.format(DateTime(2000, i + 1)),
              onChanged: (i) {
                _month = i + 1;
                _changed();
              },
            ),
            _Wheel(
              controller: _yearWheel,
              count: _years + 1,
              width: 96,
              looping: false,
              label: (i) => i == _years ? '—' : '${DayWheels.firstYear + i}',
              onChanged: (i) {
                _year = i == _years ? null : DayWheels.firstYear + i;
                _changed();
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ---- Shared pieces --------------------------------------------------------

/// A word at the foot of a sheet that does something: no fill, no outline, and
/// the same weight as its opposite number, since neither is more the answer
/// than the other until the user has decided.
class SheetAction extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;

  const SheetAction({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Text(
            label,
            style: TextStyle(
              color: onTap == null ? p.muted : p.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

/// A sheet header with the title between two step arrows.
class _SheetHeader extends StatelessWidget {
  final String title;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  const _SheetHeader({
    required this.title,
    required this.onPrevious,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            icon: Icon(Icons.chevron_left, color: p.muted),
            tooltip: S.of(context).previousMonth,
            onPressed: onPrevious,
          ),
          Expanded(
            child: Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 1,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            icon: Icon(Icons.chevron_right, color: p.muted),
            tooltip: S.of(context).nextMonth,
            onPressed: onNext,
          ),
        ],
      ),
    );
  }
}

/// A small pill shortcut inside a picker sheet.
class QuickChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const QuickChip({
    super.key,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: SurfaceBox(
          surface: Surface.pills,
          colour: selected ? p.panelHi : p.panel,
          radius: BorderRadius.circular(20),
          rim: BorderSide(color: selected ? p.muted : p.border),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Text(
              label,
              style: TextStyle(
                color: p.text,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
