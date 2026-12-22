import 'dart:async';

import 'package:caldo/mcp/transcript_writer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase/supabase.dart' show PostgrestException;

TranscriptRow row(String id, String text) => {'id': id, 'text': text};

void main() {
  const refused = PostgrestException(message: 'Invalid item', code: '23514');
  final unavailable = StateError('Session unavailable');

  test('a failed batch retries the newest version of each item', () async {
    final started = Completer<void>();
    final first = Completer<void>();
    final batches = <List<TranscriptRow>>[];
    final writer = TranscriptWriter(
      writeBatch: (rows) async {
        batches.add(rows);
        if (batches.length == 1) {
          started.complete();
          await first.future;
        }
      },
      writeItem: (_) async => fail('A retryable failure stays batched'),
      log: (_) {},
      retryDelay: Duration.zero,
    );
    final old = row('tool', 'Running');
    final latest = row('tool', 'Finished');
    final earlier = row('earlier', 'Keep its place');
    final reply = row('answer', 'Done');
    final pending = writer.add(earlier);
    final drain = writer.add(old);
    await started.future;
    final updated = writer.add(latest);
    final more = writer.add(reply);
    first.completeError(unavailable);
    await Future.wait([pending, drain, updated, more]);
    expect(batches, [
      [earlier, old],
      [earlier, latest, reply],
    ]);
  });

  test(
    'a refused item leaves its neighbors recoverable after a failed fallback',
    () async {
      final first = row('first', 'Stored');
      final bad = row('invalid', 'Refused');
      final later = row('later', 'Retry');
      final last = row('last', 'Keep');
      final batches = <List<TranscriptRow>>[];
      final tried = <TranscriptRow>[];
      final log = <String>[];
      final writer = TranscriptWriter(
        writeBatch: (rows) async {
          batches.add(rows);
          if (batches.length == 1) throw refused;
        },
        writeItem: (row) async {
          tried.add(row);
          if (identical(row, bad)) throw refused;
          if (identical(row, later)) throw unavailable;
        },
        log: log.add,
        retryDelay: Duration.zero,
      );
      await Future.wait([
        for (final row in [first, bad, later, last]) writer.add(row),
      ]);
      expect(tried, [first, bad, later]);
      expect(batches, [
        [first, bad, later, last],
        [later, last],
      ]);
      expect(log, [
        startsWith('item invalid refused:'),
        startsWith('items not sent:'),
      ]);
    },
  );

  test('removing a chat discards queued writes and skips retry', () async {
    final started = Completer<void>();
    final first = Completer<void>();
    final batches = <List<TranscriptRow>>[];
    final writer = TranscriptWriter(
      writeBatch: (rows) {
        batches.add(rows);
        started.complete();
        return first.future;
      },
      writeItem: (_) async => fail('A removed chat should not write'),
      log: (_) {},
      retryDelay: Duration.zero,
    );
    final sent = row('first', 'In flight');
    final drain = writer.add(sent);
    await started.future;
    final queued = writer.add(row('second', 'Queued'));
    writer.discard();
    first.completeError(unavailable);
    await Future.wait([drain, queued, writer.add(row('late', 'Ignored'))]);
    expect(batches, [
      [sent],
    ]);
  });
}
