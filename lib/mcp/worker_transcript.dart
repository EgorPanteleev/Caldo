import 'dart:convert';
import 'dart:math';

import 'package:caldo_chat/caldo_chat.dart' show ChatItem;
import 'package:supabase/supabase.dart';

import 'scoped_worker.dart';
import 'transcript_writer.dart';

/// One worker's positions and durable writes for a chat's transcript.
class WorkerTranscript {
  final String chat;
  final Future<SupabaseClient> Function() _connect;
  final ScopedWorker? _scoped;
  final void Function(TranscriptRow) _publish;
  final Map<String, int> _positions;
  int _next;
  bool _discarded = false;
  late final TranscriptWriter _writer;

  WorkerTranscript({
    required this.chat,
    required Map<String, int> positions,
    required Future<SupabaseClient> Function() connect,
    required ScopedWorker? scoped,
    required void Function(TranscriptRow) publish,
    required void Function(String) log,
    Duration retryDelay = const Duration(seconds: 2),
  }) : _connect = connect,
       _scoped = scoped,
       _publish = publish,
       _positions = Map.of(positions),
       _next = positions.values.fold(-1, max) + 1 {
    _writer = TranscriptWriter(
      writeBatch: _writeBatch,
      writeItem: _writeItem,
      log: log,
      retryDelay: retryDelay,
    );
  }

  static Future<Map<String, int>> readPositions(
    SupabaseClient db,
    String chat,
  ) async {
    // Older histories can share positions. Page by the unique item ID
    // so a duplicate sequence cannot hide an item at the page boundary.
    final positions = <String, int>{};
    String? after;
    while (true) {
      var query = db.from('chat_items').select('id, seq').eq('chat_id', chat);
      if (after != null) query = query.gt('id', after);
      final page = await query.order('id', ascending: true).limit(1000);
      if (page.isEmpty) return positions;
      for (final item in page) {
        positions[item['id'] as String] = item['seq'] as int;
      }
      after = page.last['id'] as String;
    }
  }

  TranscriptRow row(String id, String kind, Map<String, Object?> body) =>
      ChatItem.workerRow(
        chatId: chat,
        id: id,
        seq: _positions[id] ??= _next++,
        kind: kind,
        body: withoutNul(body) as Map,
      );

  Future<void> enqueue(TranscriptRow row) => _writer.add(row);

  /// Inbox acknowledgements wait for these writes outside the retry queue.
  Future<void> saveRequired(
    String id,
    String kind,
    Map<String, Object?> body, {
    SupabaseClient? client,
    bool insertOnly = true,
  }) async {
    final db = client ?? await _connect();
    await db
        .from('chat_items')
        .upsert(row(id, kind, body), ignoreDuplicates: insertOnly);
  }

  Future<void> savePicture(String id, Map<String, Object?> body) async {
    final picture = row(id, 'text', body);
    if (_scoped != null) {
      await _writeItems([picture], insertOnly: true);
      return;
    }
    final db = await _connect();
    await db.from('chat_items').upsert(picture, ignoreDuplicates: true);
    _publish(picture);
  }

  bool _scopedReply(TranscriptRow row) =>
      _scoped != null && ScopedWorker.supports(row);

  Future<void> _writeBatch(List<TranscriptRow> rows) async {
    if (!rows.any(_scopedReply)) return _writeItems(rows);
    final ordinary = <TranscriptRow>[];
    for (final row in rows) {
      if (!_scopedReply(row)) {
        ordinary.add(row);
        continue;
      }
      if (ordinary.isNotEmpty) {
        await _writeItems(ordinary);
        ordinary.clear();
      }
      await _writeItem(row);
    }
    if (ordinary.isNotEmpty) await _writeItems(ordinary);
  }

  Future<void> _writeItem(TranscriptRow row) async {
    if (!_scopedReply(row)) return _writeItems([row]);
    final seq = await _scoped!.saveReply(row);
    _confirm(row, seq);
  }

  void _confirm(TranscriptRow row, int seq) {
    _positions[row['id'] as String] = seq;
    _next = max(_next, seq + 1);
    if (!_discarded && jsonEncode(row['body']).length < 100000) {
      _publish({...row, 'seq': seq});
    }
  }

  Future<void> _writeItems(
    List<TranscriptRow> rows, {
    bool insertOnly = false,
  }) async {
    final db = await _connect();
    final write = db
        .from('chat_items')
        .upsert(rows, ignoreDuplicates: insertOnly);
    if (_scoped == null) {
      await write;
      return;
    }
    final confirmed = await write.select('id, seq');
    final positions = {
      for (final item in confirmed) item['id']: item['seq'] as int,
    };
    for (final row in rows) {
      if (positions[row['id']] case final seq?) _confirm(row, seq);
    }
  }

  void discard() {
    _discarded = true;
    _writer.discard();
  }
}

/// [value] with every NUL taken out of its strings, at any depth: Postgres
/// refuses one in text or JSON (22P05), and a refused row was tried again
/// every 2s for ever, holding back each item of its chat after it. What has
/// none is handed back as it is.
Object? withoutNul(Object? value) => switch (value) {
  String s when s.contains('\u0000') => s.replaceAll('\u0000', ''),
  Map m when _holdsNul(m) => {
    for (final MapEntry(:key, :value) in m.entries) key: withoutNul(value),
  },
  List l when _holdsNul(l) => [for (final v in l) withoutNul(v)],
  _ => value,
};

bool _holdsNul(Object? value) => switch (value) {
  String s => s.contains('\u0000'),
  Map m => m.values.any(_holdsNul),
  List l => l.any(_holdsNul),
  _ => false,
};
