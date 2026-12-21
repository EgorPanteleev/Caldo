import 'dart:math';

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
