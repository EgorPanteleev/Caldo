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

/// A date independent of the device's timezone. Project it into local time
/// only when drawing a calendar cell or choosing when to set an alarm.
final class CivilDate implements Comparable<CivilDate> {
  final int year;
  final int month;
  final int day;

  const CivilDate._(this.year, this.month, this.day);

  factory CivilDate.of(DateTime date) =>
      CivilDate._(date.year, date.month, date.day);

  static final _iso = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static CivilDate? tryParse(Object? value) {
    if (value is! String || value.length != 10 || !_iso.hasMatch(value)) {
      return null;
    }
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

  DateTime get local => atLocal();

  DateTime atLocal({int days = 0, int minutes = 0}) =>
      DateTime(year, month, day + days, 0, minutes);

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
DateTime dayOf(DateTime date) => DateTime(date.year, date.month, date.day);

/// The day [days] calendar days after [day]'s (before it, if negative), at
/// its midnight.
DateTime addDays(DateTime day, int days) =>
    DateTime(day.year, day.month, day.day + days);

/// Whole calendar days from [from]'s day to [to]'s. Counted in UTC, so the
/// hour a daylight saving change adds or drops cannot round a day away.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
