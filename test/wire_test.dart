import 'dart:io';

import 'package:caldo/services/agents.dart';
import 'package:caldo_chat/caldo_chat.dart' show Wire;
import 'package:flutter_test/flutter_test.dart';

/// The values [constraint] allows, as the latest migration to set it says.
Set<String> _allowed(String constraint, String table, String column) {
  final files =
      Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.sql'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  Set<String>? last;
  final named = RegExp(
    'add constraint $constraint\\s+check \\($column in \\(([^)]*)\\)\\)',
  );
  final inline = RegExp(
    'create table public\\.$table \\(.*?\\b$column text[^,]*?'
    'check \\($column in \\(([^)]*)\\)\\)',
    dotAll: true,
  );
  for (final file in files) {
    final sql = file.readAsStringSync();
    for (final m in [...inline.allMatches(sql), ...named.allMatches(sql)]) {
      last = {for (final w in RegExp(r"'([a-z_]+)'").allMatches(m[1]!)) w[1]!};
    }
  }
  return last ?? const {};
}

void main() {
  test('the database allows the words and no others', () {
    expect(_allowed('chats_state_check', 'chats', 'state'), Wire.chatStates);
    expect(_allowed('chat_in_kind_check', 'chat_in', 'kind'), Wire.inputKinds);
    expect(
      _allowed('chat_items_kind_check', 'chat_items', 'kind'),
      Wire.itemKinds,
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
