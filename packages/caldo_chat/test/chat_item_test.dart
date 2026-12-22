import 'package:caldo_chat/caldo_chat.dart';
import 'package:test/test.dart';

void main() {
  test('only agent messages and questions count as unread', () {
    final kinds = [
      for (final kind in [...Wire.itemKinds, 'future'])
        if (ChatItem(
          id: kind,
          seq: 1,
          kind: kind,
          body: const {},
        ).countsAsUnread)
          kind,
    ];
    expect(kinds, unorderedEquals(['text', 'ask']));
  });

  test('a worker broadcast decodes with the original transcript row shape', () {
    const body = {
      'text': 'Look here',
      'files': [
        {'key': 'chat/photo.jpg', 'mime': 'image/jpeg'},
      ],
    };
    final row = ChatItem.workerRow(
      chatId: 'chat',
      id: 'uopening',
      seq: 3,
      kind: 'user',
      body: body,
    );
    expect(row, {
      'chat_id': 'chat',
      'id': 'uopening',
      'seq': 3,
      'kind': 'user',
      'body': body,
    });

    final item = ChatItem.fromJson(row);
    expect(item.id, 'uopening');
    expect(item.seq, 3);
    expect(item.kind, 'user');
    expect(item.text, 'Look here');
    expect(item.body, body);
    expect(item.at, isNull);
    expect(item.reaction, isNull);
  });

  test('history reads the same row after the server adds its fields', () {
    final row = ChatItem.workerRow(
      chatId: 'chat',
      id: 'reply',
      seq: 4,
      kind: 'text',
      body: {'text': 'Ready.'},
    );
    final live = ChatItem.fromJson(row);
    final persisted = ChatItem.fromJson({
      ...row,
      'at': '2026-11-25T10:00:00Z',
      'reaction': null,
      'reaction_version': 2,
    });

    expect(persisted.id, live.id);
    expect(persisted.seq, live.seq);
    expect(persisted.kind, live.kind);
    expect(persisted.body, live.body);
    expect(persisted.at?.toUtc(), DateTime.utc(2026, 11, 25, 10));
    expect(persisted.reaction, (emoji: null, version: 2));
  });
}
