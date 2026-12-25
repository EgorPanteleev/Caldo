import 'dart:async';
import 'dart:convert';

import 'package:caldo_worker/caldo_chat.dart' show Wire;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import 'agents.dart' show Chat, ChatState;
import 'chat_read_markers.dart';

/// Through a confirmed item, or since counting began for unopened chats.
typedef ChatSeen = ({int? seq, DateTime? since});

typedef _Stamp = ({int activity, int anchor});
typedef _UnreadRequest = ({Chat chat, int? seq, _Stamp stamp});

/// Count replies and questions again when activity or the read position
/// changes. Keep the last counts available while the list reconnects.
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

  /// Legacy preference imported on the first list read for this account.
  @visibleForTesting
  static String seenKey(String chat) => 'chatSeen.$chat';

  ChatReadMarkers _markers = ChatReadMarkers(null);
  String? get owner => _markers.owner;

  final _counts = <String, int>{};

  /// Activity time and read point used for the last count.
  final _stamps = <String, _Stamp>{};

  /// A local read already supplies the count below the last visible item.
  final _localReads = <String, int>{};
  final _asking = <String>{};
  Future<void>? _ready;
  bool _loaded = false;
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

  ChatSeen? knownSeen(String chat) =>
      !_loaded ? null : (seq: _markers.seq(chat), since: _markers.since);

  Future<ChatSeen> seen(String chat) async {
    final markers = _markers;
    await (_ready ??= _readKept(markers));
    return (seq: markers.seq(chat), since: markers.since);
  }

  /// Retire the previous account before showing even the offline chat list.
  void bind(SupabaseClient? client) {
    if (_markers.matches(client)) return;
    _markers = ChatReadMarkers(client);
    _client = client;
    _ready = null;
    _loaded = false;
    _latest = const [];
    _asking.clear();
    _pending.clear();
    _localReads.clear();
    _stamps.clear();
    _open.clear();
    _allPending = false;
    _livePending = false;
    _legacy = false;
    _keepAgain = false;
    if (_counts.isNotEmpty) {
      _counts.clear();
      _changed();
    }
  }

  bool _current(ChatReadMarkers markers) =>
      identical(markers, _markers) && markers.matches(_client);

  void _sync(ChatReadMarkers markers) {
    unawaited(
      markers.sync(() => _current(markers), () {
        if (_open.isNotEmpty) _changed();
        unawaited(update(_client, _latest));
      }),
    );
  }

  Future<void> _readKept(ChatReadMarkers markers) async {
    await markers.load();
    if (!_current(markers)) return;
    _loaded = true;
    try {
      final kept =
          jsonDecode(markers.prefs.getString(markers.key('chatUnread')) ?? '{}')
              as Map;
      for (final MapEntry(key: id, value: v) in kept.entries) {
        if (id is String && v is List && v.length == 3) {
          _counts[id] = v[0] as int;
          _stamps[id] = (activity: v[1] as int, anchor: v[2] as int);
        }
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
          _markers.key('chatUnread'),
          jsonEncode({
            for (final id in there)
              if (_stamps[id] case final stamp?)
                id: [_counts[id] ?? 0, stamp.activity, stamp.anchor],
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
    bind(client);
    final markers = _markers;
    if (changed == null) {
      _allPending = true;
      _pending.clear();
    } else {
      _pending.addAll(changed);
    }
    _livePending |= live;
    _latest = chats;
    if (client == null) return;
    await (_ready ??= _readKept(markers));
    if (!_current(markers) || !identical(chats, _latest)) return;
    final liveRefresh = _livePending;
    final candidates = _allPending ? chats : _pending.values.nonNulls;
    for (final chat in candidates) {
      final before = markers.seq(chat.id);
      markers.observe(chat.id, chat.readSeq);
      if (_open.containsKey(chat.id) && before != markers.seq(chat.id)) {
        _changed();
      }
    }
    // Establish the account baseline even if the first chat is yet to come.
    _sync(markers);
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
        (chat: chat, seq: markers.seq(chat.id), stamp: _stampOf(chat)),
    ];
    final cacheRevision = _cacheRevision;
    var badgesChanged = false;
    try {
      // The next full refresh can discover a migration installed while
      // this device stayed signed in.
      if (liveRefresh) _legacy = false;
      for (var start = 0; start < requests.length; start += _batchSize) {
        if (!_current(markers)) return;
        final end = (start + _batchSize).clamp(0, requests.length);
        badgesChanged |= await _countBatch(
          markers,
          requests.sublist(start, end),
        );
      }
    } finally {
      if (_current(markers)) _asking.removeAll(due.map((c) => c.id));
    }
    if (!_current(markers)) return;
    if (badgesChanged) _changed();
    // Keep successful stamps even when none of the counts changed.
    if (cacheRevision != _cacheRevision) unawaited(_keep());
    // A change heard while its chat was being counted is counted now. One
    // that could not be counted waits for its next change, or the next
    // read of the list: asked again at once, it would be asked forever.
    final asked = {for (final request in requests) request.chat.id: request};
    final changedWhileCounting = <String, Chat>{};
    for (final chat in _latest) {
      final request = asked[chat.id];
      if (request == null) continue;
      final now = _stampOf(chat);
      if (now.activity != request.stamp.activity ||
          (now.anchor != request.stamp.anchor &&
              now.anchor != _localReads[chat.id])) {
        changedWhileCounting[chat.id] = chat;
      }
    }
    if (changedWhileCounting.isNotEmpty) {
      unawaited(update(client, _latest, changed: changedWhileCounting));
    }
  }

  _Stamp _stampOf(Chat chat) => (
    activity: chat.updatedAt.microsecondsSinceEpoch,
    anchor: _markers.seq(chat.id) ?? _markers.since.microsecondsSinceEpoch,
  );

  Future<bool> _countBatch(
    ChatReadMarkers markers,
    List<_UnreadRequest> requests,
  ) async {
    final client = markers.client!;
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
                    'after_at': markers.since.toUtc().toIso8601String(),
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
            changed |= _apply(markers, request, count);
          }
        }
        return changed;
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST202' || !_current(markers)) {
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
      while (at < requests.length && _current(markers)) {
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
              : query.gt('at', markers.since.toUtc().toIso8601String());
          changed |= _apply(markers, request, await query);
        } catch (_) {
          // A legacy count can fail without holding up the others.
        }
      }
    }

    await [for (var i = 0; i < 4; i++) worker()].wait;
    return changed;
  }

  /// A conversation read while this request was in flight owns its count.
  bool _apply(ChatReadMarkers markers, _UnreadRequest request, int count) {
    final chat = request.chat;
    if (!_current(markers) || request.stamp != _stampOf(chat)) {
      return false;
    }
    final stamp = request.stamp;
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
    final markers = _markers;
    if (!_loaded) await (_ready ??= _readKept(markers));
    if (!_current(markers) || seq <= (markers.seq(chat) ?? -1)) return;
    _localReads[chat] = seq;
    final before = of(chat);
    _counts[chat] = left;
    if (before != of(chat)) _changed();
    final saved = markers.save(chat, seq);
    if (_stamps[chat] case final stamp?) {
      _stamps[chat] = (activity: stamp.activity, anchor: seq);
    }
    _sync(markers);
    await saved;
    if (!_current(markers)) return;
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
