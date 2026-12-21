import 'package:caldo_chat/caldo_chat.dart' show limitRow;

export 'package:caldo_chat/caldo_chat.dart'
    show
        CarryOn,
        ChatUsage,
        CutOff,
        UsageLimit,
        liftedOf,
        limitRow,
        mergeAccountLimits;

/// The limits in Claude's answer for an account's usage (`/api/oauth/usage`,
/// as `/usage` reads it): each window's percent used and when it starts
/// again. Only the windows Claude's own chats name; the rest of the answer
/// is offers and code names.
List<Map<String, Object?>> claudeLimitRows(Map answer) => [
  for (final name in const [
    'five_hour',
    'seven_day',
    'seven_day_opus',
    'seven_day_sonnet',
  ])
    if (answer[name] case {'utilization': final num used} && final window)
      limitRow(
        name,
        used / 100,
        resets: switch (DateTime.tryParse('${window['resets_at']}')) {
          final at? => at.millisecondsSinceEpoch / 1000,
          null => null,
        },
      ),
];

/// The limits in Codex's word on them (`account/rateLimits/*`): up to two
/// windows, each a percent used and when it starts again.
List<Map<String, Object?>> codexLimitRows(Map limits) => [
  for (final name in const ['primary', 'secondary'])
    if (limits[name] case final Map window when window['usedPercent'] is num)
      limitRow(
        name,
        (window['usedPercent'] as num) / 100,
        resets: window['resetsAt'] as num?,
        minutes: window['windowDurationMins'] as num?,
      ),
];

/// When a limit's own words say it is lifted, in this computer's time —
/// Claude's "You've hit your limit · resets 11pm (Europe/Berlin)", an
/// older "limit reached|1795380000", Codex's "try again at 8:05 PM" or
/// "… at Nov 30th, 2026 8:05 PM"; null if they don't say. A time with no
/// day is the next one to come.
DateTime? liftsFrom(String words, DateTime now) {
  if (RegExp(r'\|(\d{10})\b').firstMatch(words) case final m?) {
    return DateTime.fromMillisecondsSinceEpoch(int.parse(m[1]!) * 1000);
  }
  final told = RegExp(
    r'\b(?:resets|again at)\s+(?:on\s+)?(.{0,48})',
    caseSensitive: false,
  ).firstMatch(words);
  if (told == null) return null;
  final rest = told[1]!;
  final time = RegExp(
    r'\b(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m\b|\b(\d{1,2}):(\d{2})\b',
    caseSensitive: false,
  ).firstMatch(rest);
  if (time == null) return null;
  final int hour;
  final int minute;
  if (time[3] case final half?) {
    final h = int.parse(time[1]!);
    if (h < 1 || h > 12) return null;
    hour = h % 12 + (half.toLowerCase() == 'p' ? 12 : 0);
    minute = int.parse(time[2] ?? '0');
  } else {
    hour = int.parse(time[4]!);
    minute = int.parse(time[5]!);
  }
  if (hour > 23 || minute > 59) return null;
  final date = RegExp(
    r'\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+'
    r'(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?',
    caseSensitive: false,
  ).firstMatch(rest);
  if (date != null) {
    const months = 'janfebmaraprmayjunjulaugsepoctnovdec';
    final month = months.indexOf(date[1]!.toLowerCase()) ~/ 3 + 1;
    final day = int.parse(date[2]!);
    final year = int.tryParse(date[3] ?? '');
    var at = DateTime(year ?? now.year, month, day, hour, minute);
    // "Jan 2" said on the 31st of December is next year's.
    if (year == null && at.isBefore(now.subtract(const Duration(days: 1)))) {
      at = DateTime(now.year + 1, month, day, hour, minute);
    }
    return at;
  }
  final today = DateTime(now.year, now.month, now.day, hour, minute);
  return today.isAfter(now)
      ? today
      : DateTime(now.year, now.month, now.day + 1, hour, minute);
}
