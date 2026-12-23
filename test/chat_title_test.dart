import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/agents.dart' show Chat;
import 'package:caldo_worker/utils/chat_title.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase/supabase.dart';

void main() {
  final fixtures =
      jsonDecode(File('test/fixtures/chat_titles.json').readAsStringSync())
          as List<dynamic>;
  for (final fixture in fixtures.cast<Map<String, dynamic>>()) {
    test(fixture['name'] as String, () {
      final row = fixture['row'] as Map<String, dynamic>;
      final expected = fixture['expected'] as String;
      expect(chatTitleFromRow(row), expected);
      expect(
        Chat.fromJson({
          'id': 'chat',
          'agent': 'codex',
          'updated_at': '2026-12-01T00:00:00Z',
          ...row,
        }).name,
        expected,
      );
    });
  }

  test('older servers can still return their chat rows', () async {
    final columns = <String>[];
    final result = await readWithFirstMessage((excerpt) async {
      columns.add(excerpt);
      if (excerpt.isEmpty) return 'legacy row';
      throw const PostgrestException(
        message: 'column chats.first_message_excerpt does not exist',
        code: '42703',
      );
    });
    expect(result, 'legacy row');
    expect(columns, [', first_message_excerpt', '']);
  });
}
