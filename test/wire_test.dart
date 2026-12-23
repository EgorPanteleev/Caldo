import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/agents.dart';
import 'package:caldo_worker/caldo_chat.dart' show Wire;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dart matches the vocabulary checked by the database test', () {
    final sql = File(
      'supabase/tests/chat_wire_vocabulary_test.sql',
    ).readAsStringSync();
    final sections = sql.split(r'$vocabulary$');
    expect(sections, hasLength(3));
    final vocabulary = jsonDecode(sections[1]) as Map<String, dynamic>;
    expect(
      vocabulary.map(
        (field, words) => MapEntry(field, (words as List).toSet()),
      ),
      {
        'chats.state': Wire.chatStates,
        'chat_in.kind': Wire.inputKinds,
        'chat_items.kind': Wire.itemKinds,
      },
    );
  });

  test('unread item kinds match the server count and activity queries', () {
    const migrations = [
      '20261228000000_chat_unread_activity.sql',
      '20270102004000_chat_list_reads.sql',
    ];
    final condition = RegExp(
      r"\bkind\s+in\s*\(([^)]*)\)",
      caseSensitive: false,
    );
    for (final migration in migrations) {
      final sql = File('supabase/migrations/$migration').readAsStringSync();
      final matches = condition.allMatches(sql);
      expect(matches, isNotEmpty, reason: migration);
      for (final match in matches) {
        final allowed = RegExp(r"'([a-z_]+)'").allMatches(match[1]!);
        expect(
          allowed.map((kind) => kind[1]),
          unorderedEquals(Wire.unreadItemKinds),
          reason: migration,
        );
      }
    }
  });

  test('the app maps each wire state to the matching chat state', () {
    const states = {
      'new': ChatState.asked,
      'waiting': ChatState.waiting,
      'running': ChatState.running,
      'asking': ChatState.asking,
      'idle': ChatState.idle,
      'finished': ChatState.finished,
      'your_turn': ChatState.yourTurn,
      'limited': ChatState.limited,
      'ended': ChatState.ended,
      'failed': ChatState.failed,
    };
    expect(states.keys.toSet(), Wire.chatStates);
    for (final MapEntry(key: wire, value: state) in states.entries) {
      final chat = Chat.fromJson({
        'id': 'c',
        'agent': 'claude',
        'state': wire,
        'updated_at': '2026-11-26T10:00:00Z',
      });
      expect(chat.state, state, reason: wire);
    }
  });
}
