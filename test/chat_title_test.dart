import 'package:caldo/utils/chat_title.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase/supabase.dart';

void main() {
  test('an automatic title uses at most the first six words', () {
    expect(
      chatTitleFromMessage('  One  two\nthree four five\tsix seven  '),
      'One two three four five six',
    );
    expect(chatTitleFromMessage(' \t\n'), '');
    expect(
      chatTitleFromMessage('Первая строка\nещё слова'),
      'Первая строка ещё слова',
    );
    expect(chatTitleFromMessage('🗓' * 61), '🗓' * 60);
    expect(chatTitleFromMessage('Short ${'a' * 61}'), 'Short');
  });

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
