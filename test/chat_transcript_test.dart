import 'package:caldo/mcp/wire.dart';
import 'package:caldo/services/chat_transcript.dart';
import 'package:flutter_test/flutter_test.dart';

ChatItem item(
  String id,
  int seq,
  String text, {
  String kind = 'text',
  DateTime? at,
}) => ChatItem(id: id, seq: seq, kind: kind, body: {'text': text}, at: at);

void main() {
  test('a reopened transcript keeps only confirmed and queued sends', () {
    final acknowledgements = <String>[];
    final now = DateTime(2026, 12, 18, 12);
    final original = ChatTranscript(now: () => now)
      ..take([item('later', 9, 'Latest'), item('earliest', 2, 'Earlier')])
      ..said('On its way', 'sent', files: const [])
      ..queued('sent')
      ..said('Still sending', 'unsent', files: const [])
      ..opening('First message', files: const []);
    expect(original.latestConfirmedSeq, 9);
    expect(original.items.map((row) => row.text), [
      'Earlier',
      'Latest',
      'First message',
      'On its way',
      'Still sending',
    ]);

    final reopened = ChatTranscript(acknowledge: acknowledgements.add)
      ..restoreRecent(original.recent(1));
    expect(reopened.hasOpening, isTrue);
    expect(reopened.items.map((row) => row.text), [
      'Latest',
      'First message',
      'On its way',
    ]);
    final echo = item('usent', 10, 'On its way', kind: 'user');
    expect(reopened.take([echo]), isTrue);
    expect(reopened.take([echo]), isFalse);
    expect(reopened.unsaid('sent'), isFalse);
    expect(reopened.latestConfirmedSeq, 10);
    expect(reopened.items.map((row) => row.id), [
      'later',
      'usent',
      'u${Wire.openingKey}',
    ]);
    expect(reopened.items[1].at, now);
    expect(acknowledgements, ['sent', 'sent']);
  });

  test('a persisted answer settles live text and provides its anchor', () {
    final heard = DateTime(2026, 12, 18, 12);
    final persisted = heard.subtract(const Duration(seconds: 1));
    final transcript = ChatTranscript(now: () => heard)
      ..take([item('historic', 1, 'Before stamps')], history: true)
      ..piece('answer', 0, 'Hel')
      ..piece('answer', 0, 'Hel')
      ..piece('answer', 2, 'llo')
      ..piece('answer', 6, '!');
    expect(transcript.pieces, {'answer': 'Hello'});

    expect(transcript.take([item('answer', 2, 'Hello!')]), isTrue);
    expect(transcript.pieces, isEmpty);
    expect(transcript.timeAt(1), isNull);
    expect(transcript.timeAt(2), heard);
    expect(
      transcript.take([
        item('answer', 2, 'Hello!', at: persisted),
      ], history: true),
      isTrue,
    );
    transcript.piece('answer', 0, 'Late piece');
    expect(transcript.timeAt(2), persisted);
    expect(transcript.pieces, isEmpty);
    expect(transcript.latestConfirmedSeq, 2);
  });

  test('reaction versions survive live echoes, old pages and edits', () {
    ChatItem reply(
      String words, {
      String? emoji,
      int? version,
    }) => ChatItem.fromJson({
      'id': 'reply',
      'seq': 2,
      'kind': 'text',
      'body': {'text': words},
      if (version != null) ...{'reaction': emoji, 'reaction_version': version},
    });

    final transcript = ChatTranscript()
      ..take([reply('First version', emoji: '👍', version: 1)])
      ..take([reply('Edited in a worker broadcast')])
      ..reacted('reply', (emoji: null, version: 2));
    expect(transcript.items.single.text, 'Edited in a worker broadcast');
    expect(transcript.items.single.reaction, (emoji: null, version: 2));

    transcript.take([reply('Refetched', emoji: '👍', version: 1)]);
    final reopened = ChatTranscript()..restoreRecent(transcript.recent(1));
    expect(reopened.items.single.reaction, (emoji: null, version: 2));
    expect(reopened.reacted('reply', (emoji: '😂', version: 3)), isTrue);
    expect(reopened.reacted('reply', (emoji: '👍', version: 1)), isFalse);
    expect(reopened.items.single.reaction, (emoji: '😂', version: 3));
  });
}
