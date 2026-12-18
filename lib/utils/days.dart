/// Calendar days, counted as days rather than as 24 hours each.
///
/// `add(const Duration(days: 1))` on a local date adds 24 hours, and on the
/// day a daylight saving change makes 23 or 25 hours long that lands an
/// hour either side of midnight — in autumn, on the day before. A month
/// grid built that way showed the 25th of October twice and every day after
/// it a day early; in spring its days came out at one in the morning and
/// matched none of the tasks kept by their midnight. Everything that steps
/// from one day to another goes through here.
library;

/// A date independent of the device's timezone.
final class CivilDate implements Comparable<CivilDate> {
  final int year;
  final int month;
  final int day;

  const CivilDate._(this.year, this.month, this.day);

  factory CivilDate.of(DateTime date) =>
      CivilDate._(date.year, date.month, date.day);

  static final _iso = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Whether a string has the bare date form, including invalid dates.
  static bool hasIsoShape(String value) =>
      value.length == 10 && _iso.hasMatch(value);

  static CivilDate? tryParse(Object? value) {
    if (value is! String || !hasIsoShape(value)) return null;
    final date = DateTime.parse('${value}T00:00:00Z');
    final day = CivilDate.of(date);
    return day.toString() == value ? day : null;
  }

  /// Older rows omitted the originating zone. Keep the date they would show
  /// in the zone where they are first upgraded, restored, or read.
  static CivilDate fromLegacy(int epochMillis) =>
      CivilDate.of(DateTime.fromMillisecondsSinceEpoch(epochMillis));

  /// UTC is used as a calendar for arithmetic, never as this date's due time.
  DateTime get asUtc => DateTime.utc(year, month, day);

  /// A day for calendar keys and formatting. Pass its components to the
  /// timezone when choosing an actual wall-clock time.
  DateTime get calendar => calendarDay(year, month, day);

  DateTime atLocal({int minutes = 0}) => DateTime(year, month, day, 0, minutes);

  @override
  int compareTo(CivilDate other) => asUtc.compareTo(other.asUtc);

  @override
  bool operator ==(Object other) =>
      other is CivilDate &&
      year == other.year &&
      month == other.month &&
      day == other.day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() =>
      "${year.toString().padLeft(4, '0')}-"
      "${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}";
}

/// Strips the time from [date], giving the calendar day it belongs to.
DateTime dayOf(DateTime date) => calendarDay(date.year, date.month, date.day);

/// The day [days] calendar days after [day]'s (before it, if negative), at
/// its calendar key.
DateTime addDays(DateTime day, int days) =>
    calendarDay(day.year, day.month, day.day + days);

/// A calendar key from date fields, with the usual month and day overflow.
DateTime calendarDay(int year, int month, [int day = 1]) {
  final local = DateTime(year, month, day);
  if (local.year == year && local.month == month && local.day == day) {
    return local;
  }
  // Normalize month/day overflow in the calendar first. A timezone can skip
  // a whole day (Apia lost 30 Dec 2011), so use UTC to carry that date's fields.
  final civil = DateTime.utc(year, month, day);
  return local.year == civil.year &&
          local.month == civil.month &&
          local.day == civil.day
      ? local
      : civil;
}

/// Whole calendar days from [from]'s day to [to]'s. Counted in UTC, so the
/// hour a daylight saving change adds or drops cannot round a day away.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
