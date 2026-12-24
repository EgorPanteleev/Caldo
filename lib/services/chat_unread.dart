import 'dart:async';
import 'dart:convert';

import 'package:caldo_worker/caldo_chat.dart' show Wire;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import 'agents.dart' show Chat, ChatState;

/// Where the user last read a chat on this device: through an item, or,
/// for a chat never opened here, everything said before [ChatUnread]
/// began counting.
typedef ChatSeen = ({int? seq, DateTime? since});

typedef _UnreadRequest = ({Chat chat, int read, int? seq});

/// How many of the agent's words and questions in each chat have come
/// since the user last read it on this device, for the list's badges.
///
/// A count is read again from the server only when its chat's row has
/// changed since it was counted — saving a reply or question stamps it —
/// or, while the chat is running, as the list is read afresh. A batch
/// carries this device's own read point for each chat. Counts are kept on
/// the device too, so the badges are there as soon as the list is.
class ChatUnread extends ChangeNotifier {
  ChatUnread([VoidCallback? told]) {
    if (told != null) addListener(told);
  }

  bool _telling = false;

  /// The list told after what is under way: a chat is opened and left
  /// while widgets are built and taken down, when the list can't be.
  void _changed() {
    if (_telling) return;
    _telling = true;
    scheduleMicrotask(() {
      _telling = false;
      notifyListeners();
    });
  }

  /// The item read through, by chat, as the conversation keeps it.
  static String seenKey(String chat) => 'chatSeen.$chat';

  /// When counting began on this device: a chat never opened here counts
  /// only what was said after, or every old chat would be all unread.
  static const _sinceKey = 'chatSeenSince';
  static const _keptKey = 'chatUnread';

  final _counts = <String, int>{};

  /// Each chat's row as it stood when counted (its `updated_at`).
  final _stamps = <String, String>{};

  /// Bumped as a chat is read, so a count asked for before is not laid
  /// over the newer one.
  final _reads = <String, int>{};
  final _asking = <String>{};
  Future<void>? _ready;
  SharedPreferences? _prefs;
  DateTime? _since;
  List<Chat> _latest = const [];
  SupabaseClient? _client;
  bool _legacy = false;
  static const _batchSize = 100;

  /// Chats open in a conversation now, by how many times: beside the
  /// list, wide, a chat being read shows no count.
  final _open = <String, int>{};

  int of(String chat) => _open.containsKey(chat) ? 0 : _counts[chat] ?? 0;

  /// What [chat] had unread before it was opened, whether shown or not.
  int unreadOf(String chat) => _counts[chat] ?? 0;

  void opened(String chat) {
    final before = of(chat);
    _open.update(chat, (n) => n + 1, ifAbsent: () => 1);
    if (before != of(chat)) _changed();
  }

  void closed(String chat) {
    final before = of(chat);
    final n = (_open[chat] ?? 1) - 1;
    n > 0 ? _open[chat] = n : _open.remove(chat);
    if (before != of(chat)) _changed();
  }

  /// Where [chat] was last read on this device.
  static Future<ChatSeen> seenOf(String chat) async {
    final prefs = await SharedPreferences.getInstance();
    return (seq: prefs.getInt(seenKey(chat)), since: await _sinceOf(prefs));
  }

  /// The list has usually loaded the device markers before a chat opens.
  /// Read the current preference so a quick reopen includes the last exit.
  ChatSeen? knownSeen(String chat) => _prefs == null
      ? null
      : (seq: _prefs!.getInt(seenKey(chat)), since: _since);

  static Future<DateTime> _sinceOf(SharedPreferences prefs) async {
    final kept = DateTime.tryParse(prefs.getString(_sinceKey) ?? '');
    if (kept != null) return kept;
    final now = DateTime.now().toUtc();
    await prefs.setString(_sinceKey, now.toIso8601String());
    return now;
  }

  Future<void> _readKept() async {
    final prefs = await SharedPreferences.getInstance();
    _since = await _sinceOf(prefs);
    _prefs = prefs;
    try {
      final kept = jsonDecode(prefs.getString(_keptKey) ?? '{}') as Map;
      for (final MapEntry(key: id, value: v) in kept.entries) {
        if (id is! String || v is! List || v.length != 2) continue;
        if (v[0] case final int count) _counts.putIfAbsent(id, () => count);
        if (v[1] case final String stamp) _stamps.putIfAbsent(id, () => stamp);
      }
    } catch (_) {
      // Unreadable: each chat is counted afresh.
    }
    if (_counts.isNotEmpty) _changed();
  }

  Future<void>? _keeping;
  bool _keepAgain = false;
  int _cacheRevision = 0;

  Future<void> _keep() {
    _keepAgain = true;
    return _keeping ??= _writeKept();
  }

  Future<void> _writeKept() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      while (_keepAgain) {
        _keepAgain = false;
        // Before the list is read, keep every chat counted so far.
        final there = _latest.isEmpty ? _stamps.keys : _latest.map((c) => c.id);
        await prefs.setString(
          _keptKey,
          jsonEncode({
            for (final id in there)
              if (_stamps[id] case final stamp?) id: [_counts[id] ?? 0, stamp],
          }),
        );
      }
    } finally {
      _keeping = null;
    }
  }

  final _pending = <String, Chat?>{};
  bool _allPending = false;
  bool _livePending = false;

  /// [chats] as the list now has them: those changed since counted are
  /// counted again; with [live], those running too, for servers that
  /// don't yet stamp the chat when saving a reply.
  Future<void> update(
    SupabaseClient? client,
    List<Chat> chats, {
    bool live = false,
    Map<String, Chat?>? changed,
  }) async {
    if (!identical(client, _client)) {
      _client = client;
      _asking.clear();
      _pending.clear();
      _allPending = false;
      _livePending = false;
      _legacy = false;
    }
    if (changed == null) {
      _allPending = true;
      _pending.clear();
    } else {
      _pending.addAll(changed);
    }
    _livePending |= live;
    _latest = chats;
    if (client == null) return;
    await (_ready ??= _readKept());
    final prefs = await SharedPreferences.getInstance();
    if (!identical(client, _client) || !identical(chats, _latest)) return;
    final liveRefresh = _livePending;
    final candidates = _allPending ? chats : _pending.values.nonNulls;
    final due = [
      for (final chat in candidates)
        if (!_asking.contains(chat.id) &&
            (_stamps[chat.id] != _stampOf(chat) ||
                (liveRefresh && chat.state == ChatState.running)))
          chat,
    ];
    _allPending = false;
    _livePending = false;
    _pending.clear();
    if (due.isEmpty) return;
    _asking.addAll(due.map((c) => c.id));
    final requests = [
      for (final chat in due)
        (
          chat: chat,
          read: _reads[chat.id] ?? 0,
          seq: prefs.getInt(seenKey(chat.id)),
        ),
    ];
    final cacheRevision = _cacheRevision;
    var badgesChanged = false;
    try {
      // The next full refresh can discover a migration installed while
      // this device stayed signed in.
      if (liveRefresh) _legacy = false;
      for (var start = 0; start < requests.length; start += _batchSize) {
        if (!identical(client, _client)) return;
        final end = (start + _batchSize).clamp(0, requests.length);
        badgesChanged |= await _countBatch(
          client,
          requests.sublist(start, end),
        );
      }
    } finally {
      if (identical(client, _client)) _asking.removeAll(due.map((c) => c.id));
    }
    if (!identical(client, _client)) return;
    if (badgesChanged) _changed();
    // Keep successful stamps even when none of the counts changed.
    if (cacheRevision != _cacheRevision) unawaited(_keep());
    // A change heard while its chat was being counted is counted now. One
    // that could not be counted waits for its next change, or the next
    // read of the list: asked again at once, it would be asked forever.
    if (identical(chats, _latest)) return;
    final askedAt = {for (final c in due) c.id: c.updatedAt};
    final changedWhileCounting = {
      for (final c in _latest)
        if (askedAt.containsKey(c.id) && askedAt[c.id] != c.updatedAt) c.id: c,
    };
    if (changedWhileCounting.isNotEmpty) {
      unawaited(update(client, _latest, changed: changedWhileCounting));
    }
  }

  static String _stampOf(Chat chat) => chat.updatedAt.toIso8601String();

  Future<bool> _countBatch(
    SupabaseClient client,
    List<_UnreadRequest> requests,
  ) async {
    if (!_legacy) {
      try {
        final rows = await client.rpc<List<dynamic>>(
          'chat_unread_counts',
          params: {
            'p_anchors': [
              for (final request in requests)
                {
                  'chat_id': request.chat.id,
                  if (request.seq case final seq?)
                    'after_seq': seq
                  else
                    'after_at': _since!.toUtc().toIso8601String(),
                },
            ],
          },
        );
        final counts = {
          for (final row in rows.cast<Map<String, dynamic>>())
            row['chat_id'] as String: (row['unread'] as num).toInt(),
        };
        var changed = false;
        for (final request in requests) {
          if (counts[request.chat.id] case final count?) {
            changed |= _apply(client, request, count);
          }
        }
        return changed;
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST202' || !identical(client, _client)) {
          return false;
        }
        _legacy = true;
      } catch (_) {
        // Counted again with the next change, or the next read of the list.
        return false;
      }
    }

    var changed = false;
    var at = 0;
    Future<void> worker() async {
      while (at < requests.length && identical(client, _client)) {
        final request = requests[at++];
        try {
          var query = client
              .from('chat_items')
              .count()
              .eq('chat_id', request.chat.id)
              .inFilter('kind', Wire.unreadItemKinds);
          final seq = request.seq;
          query = seq != null
              ? query.gt('seq', seq)
              : query.gt('at', _since!.toUtc().toIso8601String());
          changed |= _apply(client, request, await query);
        } catch (_) {
          // A legacy count can fail without holding up the others.
        }
      }
    }

    await [for (var i = 0; i < 4; i++) worker()].wait;
    return changed;
  }

  /// A conversation read while this request was in flight owns its count.
  bool _apply(SupabaseClient client, _UnreadRequest request, int count) {
    final chat = request.chat;
    if ((_reads[chat.id] ?? 0) != request.read || !identical(client, _client)) {
      return false;
    }
    final stamp = _stampOf(chat);
    if (_stamps[chat.id] != stamp || _counts[chat.id] != count) {
      _cacheRevision++;
    }
    _stamps[chat.id] = stamp;
    final before = of(chat.id);
    _counts[chat.id] = count;
    return before != of(chat.id);
  }

  /// [chat] read through [seq] in its conversation, [left] still unread
  /// below it.
  Future<void> read(String chat, int seq, {int left = 0}) async {
    _reads[chat] = (_reads[chat] ?? 0) + 1;
    final before = of(chat);
    _counts[chat] = left;
    if (before != of(chat)) _changed();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(seenKey(chat), seq);
    await _keep();
  }

  /// Counts as they would be heard, for a test without a server.
  @visibleForTesting
  void set(String chat, int count) {
    final before = of(chat);
    _counts[chat] = count;
    if (before != of(chat)) _changed();
  }
}
