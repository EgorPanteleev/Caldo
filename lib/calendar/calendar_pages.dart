import 'package:caldo_worker/utils/days.dart';

/// Maps the calendar's three pagers onto civil dates.
class CalendarPages {
  final DateTime baseDay;

  const CalendarPages(this.baseDay);

  static const basePage = 6000;

  DateTime monthAt(int page) =>
      calendarDay(baseDay.year, baseDay.month + (page - basePage));

  int monthPageOf(DateTime day) =>
      basePage + (day.year - baseDay.year) * 12 + day.month - baseDay.month;

  int dayPageOf(DateTime day, {required DateTime anchor}) =>
      basePage + daysBetween(anchor, day);

  DateTime dayAt(int page, {required DateTime anchor}) =>
      addDays(anchor, page - basePage);

  /// For a move farther than a month grid, bring the target in one page
  /// away and let the view hold the leaving page until the slide finishes.
  ({int page, DateTime? anchor}) daySlide(
    DateTime day, {
    required int current,
    required int target,
  }) {
    if ((current - target).abs() <= 42) return (page: target, anchor: null);
    final page = current + (target > current ? 1 : -1);
    return (page: page, anchor: addDays(day, -(page - basePage)));
  }

  static DateTime _weekStart(DateTime day, bool mondayFirst) =>
      addDays(day, -(mondayFirst ? day.weekday - 1 : day.weekday % 7));

  int weekPageOf(DateTime day, {required bool mondayFirst}) =>
      basePage +
      daysBetween(
            _weekStart(baseDay, mondayFirst),
            _weekStart(day, mondayFirst),
          ) ~/
          7;

  /// A week swipe keeps the selected weekday in the arriving week.
  DateTime weekDayAt(
    int page, {
    required DateTime selected,
    required bool mondayFirst,
  }) {
    final start = _weekStart(baseDay, mondayFirst);
    final weekday = daysBetween(_weekStart(selected, mondayFirst), selected);
    return addDays(start, (page - basePage) * 7 + weekday);
  }

  static bool _sameMonth(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month;

  static DateTime selectionForMonth(
    DateTime month, {
    required DateTime selected,
    required DateTime today,
  }) {
    if (_sameMonth(month, selected)) return selected;
    return _sameMonth(month, today) ? today : month;
  }
}
