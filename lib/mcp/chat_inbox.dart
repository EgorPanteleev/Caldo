import 'package:caldo_chat/caldo_chat.dart' show Wire;
import 'package:supabase/supabase.dart';

import 'book.dart' show newUuid;

typedef ChatCommand = Map<String, dynamic>;
typedef BeginDelivery = Future<void> Function();
typedef ApplyCommand =
    Future<void> Function(ChatCommand command, BeginDelivery begin);
typedef ReportDelivery =
    Future<void> Function(ChatCommand command, String issue);

/// Preparation discovered that this command can never be sent as written.
class UndeliverableCommand implements Exception {
  const UndeliverableCommand(this.message);

  final String message;
}

/// A worker's command reader. Realtime wakes it, and only the persisted
/// inbox is read. A claim can be recovered right up to the handoff to the
/// program. After that boundary, a crash can leave delivery uncertain.
class ChatInbox {
  ChatInbox(
    this.worker, {
    required this.apply,
    required this.report,
    required this.log,
  });

  final String worker;
  final ApplyCommand apply;
  final ReportDelivery report;
  final void Function(String) log;
  final _run = newUuid();
  final _settled = <int, ({ChatCommand row, String? issue})>{};
  DateTime? _checkAgain;
  bool _open = false;

  Map<String, Object?> get _owner => {'p_worker': worker, 'p_run': _run};

  static const _uncertain =
      'Delivery could not be confirmed. Check what the agent received before sending again.';
  static const _withoutProgram = ['start', 'mode', 'settings', 'size', 'stop'];

  Future<({bool more, DateTime? next})> read(
    SupabaseClient db,
    Set<String> live,
  ) async {
    if (_legacyDone.isNotEmpty) {
      await db.from('chat_in').delete().inFilter('id', _legacyDone.toList());
      _legacyDone.clear();
    }
    if (!await _ready(db)) return _legacy(db, live);
    for (final entry in _settled.entries.toList()) {
      await _finish(db, entry.key, entry.value);
    }
    final scope = {..._owner, 'p_live': live.toList()};
    final schedule = await db.rpc<Map<String, dynamic>>(
      'chat_inbox_schedule',
      params: scope,
    );
    final scheduled = schedule['next_at'] as String?;
    final rows = await db.rpc<List<dynamic>>('chat_inbox_claim', params: scope);
    final more = await Future.wait([
      for (final row in rows) _deliver(db, row as ChatCommand),
    ]);
    return (
      more: more.any((delivered) => delivered),
      next: scheduled == null ? null : DateTime.parse(scheduled),
    );
  }

  Future<bool> _ready(SupabaseClient db) async {
    if (_open) return true;
    final now = DateTime.now();
    if (_checkAgain case final at? when now.isBefore(at)) return false;
    try {
      _open = await db.rpc<bool>('chat_inbox_open', params: _owner);
      if (!_open) throw StateError('The worker has no chat inbox.');
      return true;
    } on PostgrestException catch (error) {
      // A server can be upgraded independently. Continue using its table
      // until the functions have reached the schema cache.
      if (error.code != 'PGRST202') rethrow;
      _checkAgain = now.add(const Duration(seconds: 30));
      return false;
    }
  }

  Future<bool> _deliver(SupabaseClient db, ChatCommand row) async {
    final id = row['id'] as int;
    var began = row['delivery_started'] == true;
    String? issue;
    if (began) {
      issue = _uncertain;
    } else {
      try {
        await apply(row, () async {
          if (began) return;
          final started = await db.rpc<bool>(
            'chat_inbox_begin',
            params: {..._owner, 'p_command': id},
          );
          if (!started) throw StateError('The chat command claim changed.');
          began = true;
        });
      } on UndeliverableCommand catch (error) {
        issue = began ? _uncertain : error.message;
      } catch (error) {
        log('chat input $id: $error');
        if (!began) {
          await _resolve(db, id, retry: true);
          return false;
        }
        issue = _uncertain;
      }
    }
    final outcome = _settled[id] = (row: row, issue: issue);
    await _finish(db, id, outcome);
    return true;
  }

  Future<void> _finish(
    SupabaseClient db,
    int id,
    ({ChatCommand row, String? issue}) outcome,
  ) async {
    // Record a message in the transcript first. A failed acknowledgement
    // retries this idempotent write, never the command itself.
    if (outcome.issue case final issue?) await report(outcome.row, issue);
    await _resolve(db, id, issue: outcome.issue);
    _settled.remove(id);
  }

  Future<void> _resolve(
    SupabaseClient db,
    int id, {
    bool retry = false,
    String? issue,
  }) async {
    await db.rpc<bool>(
      'chat_inbox_finish',
      params: {..._owner, 'p_command': id, 'p_retry': retry, 'p_issue': issue},
    );
  }

  final _legacyDone = <int>{};

  /// An older server provides the queue but has no durable handoff marker.
  /// A single reader still preserves order and remembers a failed delete
  /// while it is running.
  Future<({bool more, DateTime? next})> _legacy(
    SupabaseClient db,
    Set<String> live,
  ) async {
    final (bookingsMore, next) = await _promoteLegacy(db, live);
    final read = db
        .from('chat_in')
        .select('*, chats!inner(worker_id, state)')
        .eq('chats.worker_id', worker)
        .not('chats.state', 'in', '(new,waiting)');
    final commands =
        await (live.isEmpty
                ? read.inFilter('kind', _withoutProgram)
                : read.or(
                    'chat_id.in.(${live.join(',')}),kind.in.(${_withoutProgram.join(',')})',
                  ))
            .order('id', ascending: true)
            .limit(128);
    final blocked = <String>{};
    var more = false;
    for (final row in commands) {
      final id = row['id'] as int;
      final chat = row['chat_id'] as String;
      if (row['kind'] == 'stop' && row['delivery_issue'] == Wire.startupStop) {
        continue;
      }
      if (blocked.contains(chat)) continue;
      var began = false;
      try {
        if (!_legacyDone.contains(id)) {
          try {
            await apply(row, () async => began = true);
          } on UndeliverableCommand catch (error) {
            await report(row, began ? _uncertain : error.message);
          }
          _legacyDone.add(id);
        }
        await db.from('chat_in').delete().eq('id', id);
        _legacyDone.remove(id);
        more = true;
      } catch (error) {
        log('chat input $id: $error');
        blocked.add(chat);
        if (began) {
          _legacyDone.add(id);
          await report(row, _uncertain);
        }
      }
    }

    return (more: more || bookingsMore, next: next);
  }

  /// Copy first on a server that has no transaction for moving a booking.
  /// If the worker stops between the writes, it checks for that key before
  /// copying again. Bookings are dealt with before reading the inbox.
  Future<(bool, DateTime?)> _promoteLegacy(
    SupabaseClient db,
    Set<String> live,
  ) async {
    if (live.isEmpty) return (false, null);
    final scheduled = await db
        .from('chat_later')
        .select('*, chats!inner(worker_id)')
        .eq('chats.worker_id', worker)
        .inFilter('chat_id', live.toList())
        .order('send_at', ascending: true)
        .order('id', ascending: true)
        .limit(32);
    final now = DateTime.now();
    for (final booking in scheduled) {
      final at = DateTime.parse(booking['send_at'] as String);
      if (at.isAfter(now)) return (false, at);
      final chat = booking['chat_id'] as String;
      final key = booking['key'] as String;
      final existing = await db
          .from('chat_in')
          .select('id')
          .eq('chat_id', chat)
          .eq('key', key)
          .limit(1);
      final copied =
          existing.firstOrNull ??
          await db
              .from('chat_in')
              .insert({
                'chat_id': chat,
                'kind': 'line',
                'data': booking['data'],
                'key': key,
                if (booking['files'] != null) 'files': booking['files'],
              })
              .select('id')
              .single();
      final taken = await db
          .from('chat_later')
          .delete()
          .eq('id', booking['id'] as int)
          .select('id');
      if (taken.isEmpty) {
        await db.from('chat_in').delete().eq('id', copied['id'] as int);
      }
    }
    return (scheduled.length == 32, null);
  }
}
