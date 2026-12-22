import 'package:supabase/supabase.dart' show PostgrestException;

typedef TranscriptRow = Map<String, Object?>;

abstract interface class TranscriptWriteFailure implements Exception {
  bool get permanent;
}

/// Serializes ordinary transcript writes, keeping only the latest queued
/// version of each item while a write is in flight. Commands that need a durable
/// acknowledgement write their item directly before acknowledging the inbox.
class TranscriptWriter {
  final Future<void> Function(List<TranscriptRow>) _writeBatch;
  final Future<void> Function(TranscriptRow) _writeItem;
  final void Function(String) _log;
  final Duration _retryDelay;
  final _queue = <String, TranscriptRow>{};
  Future<void>? _draining;
  bool _discarded = false;

  TranscriptWriter({
    required Future<void> Function(List<TranscriptRow>) writeBatch,
    required Future<void> Function(TranscriptRow) writeItem,
    required void Function(String) log,
    Duration retryDelay = const Duration(seconds: 2),
  }) : _writeBatch = writeBatch,
       _writeItem = writeItem,
       _log = log,
       _retryDelay = retryDelay;

  Future<void> add(TranscriptRow row) {
    if (_discarded) return Future.value();
    _queue[row['id'] as String] = row;
    return _draining ??= Future<void>.microtask(_drain);
  }

  /// A removed chat has nowhere to write its remaining items.
  void discard() {
    _discarded = true;
    _queue.clear();
  }

  Future<void> _drain() async {
    try {
      while (_queue.isNotEmpty && !_discarded) {
        final rows = _queue.values.toList();
        _queue.clear();
        try {
          await _writeBatch(rows);
        } catch (error) {
          if (_permanent(error)) {
            await _writeEach(rows);
          } else {
            await _retry(rows, error);
          }
        }
      }
    } finally {
      _draining = null;
    }
  }

  /// A schema or constraint rejection still fails on retry. Try the batch
  /// row by row to let its other items reach the transcript.
  static bool _permanent(Object error) => switch (error) {
    TranscriptWriteFailure(:final permanent) => permanent,
    PostgrestException(:final code) =>
      (code?.startsWith('23') ?? false) || (code?.startsWith('22') ?? false),
    _ => false,
  };

  Future<void> _writeEach(List<TranscriptRow> rows) async {
    for (final (index, row) in rows.indexed) {
      if (_discarded) return;
      try {
        await _writeItem(row);
      } catch (error) {
        if (_permanent(error)) {
          _log('item ${row['id']} refused: $error');
          continue;
        }
        await _retry(rows.skip(index), error);
        return;
      }
    }
  }

  Future<void> _retry(Iterable<TranscriptRow> rows, Object error) async {
    if (_discarded) return;
    _log('items not sent: $error');
    final waiting = {
      for (final row in rows) row['id'] as String: row,
      ..._queue,
    };
    _queue
      ..clear()
      ..addAll(waiting);
    await Future<void>.delayed(_retryDelay);
  }
}
