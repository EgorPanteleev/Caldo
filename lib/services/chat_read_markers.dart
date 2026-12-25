import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import 'chat_cache.dart';

/// Local progress survives a failed write. Comparing it with each list row
/// on refresh also imports positions saved before the server knew about them.
class ChatReadMarkers {
  ChatReadMarkers(this.client)
    : owner = chatCacheOwner(client),
      user = client?.auth.currentUser?.id;

  final SupabaseClient? client;
  final String? owner;
  final String? user;
  final _server = <String, int>{};
  final _pending = <String, int>{};
  bool _sending = false;
  bool _started = false;
  bool _missing = false;

  bool matches(SupabaseClient? other) =>
      identical(client, other) && user == other?.auth.currentUser?.id;

  String key(String name) => owner == null ? name : '$name.$owner';

  late final SharedPreferences prefs;
  late DateTime since;

  Future<void> load() async {
    prefs = await SharedPreferences.getInstance();
    const name = 'chatSeenSince';
    since =
        DateTime.tryParse(
          prefs.getString(key(name)) ?? prefs.getString(name) ?? '',
        ) ??
        DateTime.now().toUtc();
    if (!prefs.containsKey(key(name))) {
      await prefs.setString(key(name), since.toUtc().toIso8601String());
    }
  }

  int? seq(String chat) => prefs.getInt(key('chatSeen.$chat'));

  /// Only claim a legacy, unscoped UUID once it appears in this user's list.
  void observe(String chat, int? remote) {
    final oldKey = 'chatSeen.$chat';
    if (prefs.getInt(oldKey) case final int old when owner != null) {
      if (old > (seq(chat) ?? -1)) unawaited(save(chat, old));
      unawaited(prefs.remove(oldKey));
    }
    if (remote == null || user == null) return;
    _missing = false;
    _merge(chat, remote);
    final local = seq(chat);
    if (local != null && local > _server[chat]!) _pending[chat] = local;
  }

  Future<bool> save(String chat, int through) {
    if (user != null && through > (_server[chat] ?? -1)) {
      _pending[chat] = through;
    }
    return prefs.setInt(key('chatSeen.$chat'), through);
  }

  bool _merge(String chat, int remote) {
    if (remote < (_server[chat] ?? -1)) return false;
    _server[chat] = remote;
    if (remote >= (_pending[chat] ?? -1)) _pending.remove(chat);
    if (remote <= (seq(chat) ?? -1)) return false;
    unawaited(prefs.setInt(key('chatSeen.$chat'), remote));
    return true;
  }

  /// Send only advances, coalescing any made while a write is in flight.
  /// A stale writer can learn a later position even if it missed Realtime.
  Future<void> sync(bool Function() current, void Function() recount) async {
    if (user == null || _missing || _sending) return;
    _sending = true;
    try {
      while (current() && (!_started || _pending.isNotEmpty)) {
        final batch = _pending.entries.take(100).toList();
        final result = await client!.rpc<Map<String, dynamic>>(
          'sync_chat_reads',
          params: {
            'p_user': user,
            'p_since': since.toUtc().toIso8601String(),
            'p_reads': [
              for (final entry in batch)
                {'chat_id': entry.key, 'seq': entry.value},
            ],
          },
        );
        if (!current()) return;
        final start = DateTime.parse(result['since'] as String);
        final positions = result['reads'] as Map;
        _started = true;
        var changed = false;
        if (!start.isAtSameMomentAs(since)) {
          since = start;
          unawaited(
            prefs.setString(
              key('chatSeenSince'),
              start.toUtc().toIso8601String(),
            ),
          );
          changed = true;
        }
        for (final entry in batch) {
          // A deleted chat is absent. Leave newer local reads queued.
          if (_pending[entry.key] == entry.value) _pending.remove(entry.key);
          if (positions[entry.key] case final int remote) {
            changed |= _merge(entry.key, remote);
          }
        }
        if (changed) recount();
      }
    } on PostgrestException catch (error) {
      // A list row with read_seq will signal a later server upgrade.
      _missing = error.code == 'PGRST202';
    } catch (_) {
      // Retry from local progress on the next list refresh or read.
    } finally {
      _sending = false;
    }
  }
}
