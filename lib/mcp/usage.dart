import 'dart:math';

/// What a chat has spent and where it stands, in one shape for every
/// agent: kept by the worker as the chat's `usage` (a JSON object) and said
/// on its channel as it changes; drawn by the app over the chat.
///
/// A talk reports two sorts of figure ([merged]): those that are as they
/// are now (the model, how full its context is, the account's limits),
/// laid over what was known; and those of one turn or one request (tokens,
/// cost, time), added to the chat's totals. Its program's own totals start
/// again with each program, and a chat outlives its programs; so the
/// totals are the chat's, and the program only says what it adds.
class ChatUsage {
  final String? model;

  /// Tokens the latest request took in and gave out: how full the context
  /// is.
  final int? context;

  /// How many the model's context holds, when the agent says.
  final int? window;

  /// The chat's tokens: taken in fresh, given out, read from the cache,
  /// written to it.
  final int input;
  final int output;
  final int cacheRead;
  final int cacheWrite;

  /// In US dollars, at the API's list price, as Claude reckons it; null
  /// for an agent that does not say (Codex).
  final double? cost;

  /// Turns answered, and how long the agent worked on them.
  final int turns;
  final Duration working;

  /// The account's limits, as last heard: the same for every chat with that
  /// agent on that account.
  final List<UsageLimit> limits;

  /// Whether the account may go on: `allowed`, `allowed_warning`,
  /// `rejected` (Claude's words).
  final String? limited;

  /// When the limits were heard.
  final DateTime? limitsAt;

  const ChatUsage({
    this.model,
    this.context,
    this.window,
    this.input = 0,
    this.output = 0,
    this.cacheRead = 0,
    this.cacheWrite = 0,
    this.cost,
    this.turns = 0,
    this.working = Duration.zero,
    this.limits = const [],
    this.limited,
    this.limitsAt,
  });

  /// The share of the context in use, 0–1, when both are known.
  double? get filled {
    final context = this.context, window = this.window;
    if (context == null || window == null || window <= 0) return null;
    return (context / window).clamp(0.0, 1.0);
  }

  int get tokens => input + output + cacheRead + cacheWrite;

  /// This chat's figures with the limits of [account] in place of its own:
  /// a chat's copy is as old as its last turn, its account's as new as the
  /// worker's last look (`agent_accounts`).
  ChatUsage withLimitsOf(ChatUsage? account) =>
      account == null || account.limitsAt == null
      ? this
      : ChatUsage(
          model: model,
          context: context,
          window: window,
          input: input,
          output: output,
          cacheRead: cacheRead,
          cacheWrite: cacheWrite,
          cost: cost,
          turns: turns,
          working: working,
          limits: account.limits,
          limited: account.limited,
          limitsAt: account.limitsAt,
        );

  bool get isEmpty =>
      context == null && limits.isEmpty && turns == 0 && tokens == 0;

  /// Null for anything not an object, as a server without the column
  /// gives.
  static ChatUsage? of(Object? json) {
    if (json is! Map) return null;
    int? whole(Object? n) => n is num ? n.round() : null;
    final limits = [
      if (json['limits'] case final List rows)
        for (final row in rows) ?UsageLimit.of(row),
    ];
    // Older workers kept the old secondary week when Codex moved the
    // account's weekly allowance into the primary slot.
    const week = 7 * 24 * 60;
    if (limits.any((limit) => limit.name == 'primary' && limit.span == week)) {
      limits.removeWhere(
        (limit) => limit.name == 'secondary' && limit.span == week,
      );
    }
    final at = whole(json['limitsAt']);
    return ChatUsage(
      model: json['model'] is String ? json['model'] as String : null,
      context: whole(json['context']),
      window: whole(json['window']),
      input: whole(json['input']) ?? 0,
      output: whole(json['output']) ?? 0,
      cacheRead: whole(json['cacheRead']) ?? 0,
      cacheWrite: whole(json['cacheWrite']) ?? 0,
      cost: json['cost'] is num ? (json['cost'] as num).toDouble() : null,
      turns: whole(json['turns']) ?? 0,
      working: Duration(milliseconds: whole(json['working']) ?? 0),
      limits: limits,
      limited: json['limited'] is String ? json['limited'] as String : null,
      limitsAt: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
    );
  }

  /// The figures [add] sums into the totals.
  static const summed = {
    'input',
    'output',
    'cacheRead',
    'cacheWrite',
    'cost',
    'turns',
    'working',
  };

  /// [was] with [set] laid over it and [add] summed into it: what the
  /// worker keeps.
  static Map<String, Object?> merged(
    Map? was, {
    Map<String, Object?> set = const {},
    Map<String, num> add = const {},
  }) {
    final now = <String, Object?>{
      if (was != null)
        for (final MapEntry(:key, :value) in was.entries) '$key': value,
    };
    for (final MapEntry(:key, :value) in set.entries) {
      if (value == null) continue;
      now[key] = value;
    }
    for (final MapEntry(:key, :value) in add.entries) {
      if (!summed.contains(key) || value == 0) continue;
      final had = now[key];
      now[key] = (had is num ? had : 0) + value;
    }
    return now;
  }
}

/// One of the account's limits: how much of it is used, 0–1, and when it
/// starts again.
class UsageLimit {
  /// `five_hour`, `seven_day`, `seven_day_opus`… as Claude names them;
  /// `primary` or `secondary` for Codex, which says the window's length
  /// instead ([minutes]).
  final String name;
  final double used;
  final DateTime? resets;
  final int? minutes;

  const UsageLimit({
    required this.name,
    required this.used,
    this.resets,
    this.minutes,
  });

  /// What is used now: nothing once its window has started again, though
  /// nobody has looked since.
  double get usedNow => passed ? 0 : used;

  /// Its window has started again since it was heard.
  bool get passed => resets?.isBefore(DateTime.now()) ?? false;

  static UsageLimit? of(Object? json) {
    if (json is! Map || json['name'] is! String || json['used'] is! num) {
      return null;
    }
    final resets = json['resets'];
    return UsageLimit(
      name: json['name'] as String,
      used: (json['used'] as num).toDouble(),
      resets: resets is num
          ? DateTime.fromMillisecondsSinceEpoch((resets * 1000).round())
          : null,
      minutes: json['minutes'] is num ? (json['minutes'] as num).round() : null,
    );
  }

  /// How long the window is, by its length or by Claude's name for it.
  int? get span =>
      minutes ??
      switch (name) {
        'five_hour' => 300,
        _ when name.startsWith('seven_day') => 7 * 24 * 60,
        _ => null,
      };

  /// What it is about beyond its window, as Claude names a limit of one
  /// model's: `opus` of `seven_day_opus`.
  String? get only {
    for (final window in const ['seven_day_', 'five_hour_']) {
      if (name.startsWith(window)) return name.substring(window.length);
    }
    return null;
  }
}

/// One limit as it is kept: [used] 0–1, [resets] in seconds since the
/// epoch, as both agents say it.
Map<String, Object?> limitRow(
  String name,
  num used, {
  num? resets,
  num? minutes,
}) => {'name': name, 'used': used, 'resets': ?resets, 'minutes': ?minutes};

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

/// Codex reports the whole bucket. Claude can report one window at a time.
List<Map> mergeAccountLimits(String agent, Object? known, List heard) {
  if (agent == 'codex') return heard.whereType<Map>().toList();
  return {
    for (final row in [if (known is List) ...known, ...heard])
      if (row is Map) row['name']: row,
  }.values.toList();
}

/// A chat stopped at the account's limit carries on only if the user asks:
/// the worker puts a note in the chat marked `limit` (its body's `resets`
/// in milliseconds since the epoch, if said), drawn with a switch —
/// a note, as the server takes no kind of item it doesn't know — and
/// turning it on leaves [words] for later under a key starting [key] — one a
/// chat, which a turn going through first takes back.
abstract final class CarryOn {
  static const words =
      'The usage limit has been lifted. Carry on from where you stopped.';
  static const key = 'limit';

  /// Whether [kind] and [body], a chat's item, are a stop at the limit.
  static bool stops(String kind, Map body) =>
      kind == 'note' && body['limit'] == true;

  /// When it is said: a minute after the limit is lifted, a quarter hour
  /// on if that wasn't said, and at once if it is already past. Said
  /// [tries] times already and refused each time, the wait doubles, up to
  /// two hours, and a reset gone by is no longer taken at its word: a
  /// carrying on refused at once was said again at once.
  static DateTime at(DateTime? resets, DateTime now, {int tries = 0}) {
    if (resets != null) {
      final at = resets.add(const Duration(minutes: 1));
      if (at.isAfter(now)) return at;
      if (tries == 0) return now;
    }
    return now.add(Duration(minutes: min(15 << min(tries, 3), 120)));
  }
}

/// When the limits an account was last read with ([limitRow]s) are
/// lifted: the latest reset of the windows used up, if any is to come.
/// What a turn refused falls back on when it said nothing itself — a
/// program started after the limit was reached, which had not heard it.
DateTime? liftedOf(Object? limits, DateTime now) {
  DateTime? at;
  for (final row in limits is List ? limits : const []) {
    if (row case {
      'used': final num used,
      'resets': final num resets,
    } when used >= 0.995) {
      final when = DateTime.fromMillisecondsSinceEpoch((resets * 1000).round());
      if (when.isAfter(now) && (at == null || when.isAfter(at))) at = when;
    }
  }
  return at;
}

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

/// A chat whose program was cut off in the middle of a turn — the
/// computer restarted, or its memory ran out (`Cut`) — carries on by
/// itself, told [words]: the worker's doing, not the user's, and drawn as
/// such. Only so many times before a turn goes through ([most]); then the
/// user is asked to.
abstract final class CutOff {
  static const words =
      'Your last turn was cut off before it finished. '
      'Carry on from where you stopped.';

  /// How many times in a row a chat carries on by itself.
  static const most = 2;
}
