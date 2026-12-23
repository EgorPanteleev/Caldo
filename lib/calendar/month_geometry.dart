import 'package:caldo_worker/utils/days.dart';

/// The civil days covered by the month grid, including its leading and
/// trailing days. The calendar screen and date picker use the same rows.
class MonthDays {
  final DateTime month;
  final bool mondayFirst;

  MonthDays(this.month, {required this.mondayFirst});

  late final DateTime first = calendarDay(month.year, month.month);

  // Sunday is weekday 7 in Dart, so it needs folding back to column 0.
  late final int lead = mondayFirst ? first.weekday - 1 : first.weekday % 7;

  late final int rows =
      ((lead + DateTime.utc(month.year, month.month + 1, 0).day) / 7).ceil();

  DateTime dayOfCell(int row, int col) => addDays(first, row * 7 + col - lead);

  int? indexOf(DateTime day) {
    final index = daysBetween(dayOfCell(0, 0), day);
    return index >= 0 && index < rows * 7 ? index : null;
  }
}

/// Shared placement for painting month rows and finding the day under a
/// carried task. Coordinates include the grid's horizontal inset.
class MonthGeometry extends MonthDays {
  final DateTime? selected;
  final double weekCollapse;
  final double width;
  final double height;

  static const inset = 8.0;

  MonthGeometry({
    required DateTime month,
    required bool mondayFirst,
    required this.selected,
    required this.weekCollapse,
    required this.width,
    required this.height,
  }) : super(month, mondayFirst: mondayFirst);

  /// The row that moves to the top as the grid closes to its selected week.
  late final int selectedRow =
      (selected == null ? 0 : indexOf(selected!) ?? 0) ~/ 7;

  /// How much taller the week view's one row is than a row of the compact
  /// month.
  ///
  /// Every row is carried from its place in the month to its place in the
  /// week, and the week's rows are this much taller, so as the month closes
  /// the rows below the selected one draw apart from it and stay behind
  /// while the day panel comes up over them. All moving up as one block at
  /// one row's height, a week in the middle of the month looked as if it
  /// were trailing the panel — "laggy when the date is not in the first or
  /// last row". Measured off the calendar this was matched to: its week row
  /// is 79–82 points where its month rows are 68.
  static const weekScale = 1.2;

  /// Read the compact row height back out of the interpolated viewport.
  late final double _monthRow =
      height / (rows * (1 - weekCollapse) + weekScale * weekCollapse);

  late final double rowHeight =
      _monthRow * (1 - weekCollapse + weekScale * weekCollapse);

  late final double travel = selectedRow * _monthRow * weekScale * weekCollapse;

  double get cellWidth => (width - 2 * inset) / 7;

  double rowTop(int row) => row * rowHeight - travel;

  DateTime? dayAtPoint(double x, double y) {
    if (y < 0 || y >= height || cellWidth <= 0) return null;
    final col = ((x - inset) / cellWidth).floor();
    final row = ((y + travel) / rowHeight).floor();
    if (col < 0 || col > 6 || row < 0 || row >= rows) return null;
    return dayOfCell(row, col);
  }

  ({double left, double top})? cellOrigin(DateTime day) {
    final index = indexOf(day);
    if (index == null) return null;
    return (left: inset + index % 7 * cellWidth, top: rowTop(index ~/ 7));
  }
}
