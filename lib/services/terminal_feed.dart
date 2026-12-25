import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:supabase/supabase.dart';

import 'chat_line.dart' show chatBroadcastPayload;
import 'terminal_order.dart';

/// A chat's output as it is read back and comes in.
class ChatFeed {
  final SupabaseClient _client;
  final String chat;
  final TermOrder _order;
  final VoidCallback _release;

  RealtimeChannel? _channel;

  /// Rows heard while the past is read wait in [_early].
  bool _caughtUp = false;
  final _early = <Map<String, dynamic>>[];
  bool _closed = false;
  Timer? _poll;
  VoidCallback? _detach;

  ChatFeed(
    this._client,
    this.chat,
    void Function(String data) onData,
    RealtimeChannel line,
    this._release, {
    VoidCallback Function(void Function(Map<String, dynamic>))? local,
  }) : _order = TermOrder(onData) {
    _detach = local?.call(_order.piece);
    line.onBroadcast(
      event: 'out',
      callback: (message) {
        if (!_closed) _order.piece(chatBroadcastPayload(message));
      },
    );
    _channel = _client
        .channel('caldo-chat-$chat')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'chat_out',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) => _heard(change.newRecord),
        )
        .subscribe();
    unawaited(_catchUp());
    // Realtime can drop a piece, or the channel; a read now and then
    // fills the gap.
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _fill());
  }

  Future<void> _catchUp() async {
    final snaps = await _client
        .from('chat_out')
        .select('seq')
        .eq('chat_id', chat)
        .eq('snap', true)
        .order('seq', ascending: false)
        .limit(1);
    final from = snaps.isEmpty ? 0 : snaps.first['seq'] as int;
    await _read(from, snapsToo: true);
    _caughtUp = true;
    final early = [..._early]..sort((a, b) => _seq(a).compareTo(_seq(b)));
    _early.clear();
    for (final row in early) {
      _heard(row);
    }
  }

  Future<void> _read(int from, {bool snapsToo = false}) async {
    var next = from;
    while (!_closed) {
      final rows = await _client
          .from('chat_out')
          .select('seq, data, snap')
          .eq('chat_id', chat)
          .gte('seq', next)
          .order('seq', ascending: true)
          .limit(200);
      for (final row in rows) {
        _hand(row, snapsToo: snapsToo && _order.last < 0);
      }
      if (rows.length < 200) break;
      next = _seq(rows.last) + 1;
    }
  }

  void _heard(Map<String, dynamic> row) {
    if (_closed) return;
    if (!_caughtUp) {
      _early.add(row);
      return;
    }
    if (_seq(row) > _order.last + 1) {
      // One missed: read from where it was, which brings this one too.
      unawaited(_fill());
      return;
    }
    _hand(row);
  }

  bool _filling = false;

  Future<void> _fill() async {
    if (!_caughtUp || _filling || _closed) return;
    _filling = true;
    try {
      await _read(_order.last + 1);
    } catch (_) {
      // Offline; the next poll tries again.
    } finally {
      _filling = false;
    }
  }

  void _hand(Map<String, dynamic> row, {bool snapsToo = false}) {
    if (_closed) return;
    _order.row(
      _seq(row),
      row['data'] as String,
      snap: row['snap'] == true,
      snapsToo: snapsToo,
    );
  }

  static int _seq(Map row) => row['seq'] as int;

  void close() {
    if (_closed) return;
    _closed = true;
    _poll?.cancel();
    _detach?.call();
    final channel = _channel;
    if (channel != null) unawaited(_client.removeChannel(channel));
    _release();
  }
}
