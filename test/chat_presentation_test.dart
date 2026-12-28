import 'package:caldo/presentation/chat_family_rows.dart';
import 'package:caldo/presentation/transcript_layout.dart';
import 'package:caldo_worker/caldo_chat.dart' show CarryOn, ChatItem;
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatItem item(int seq, String kind, {DateTime? at}) =>
      ChatItem(id: 'item-$seq', seq: seq, kind: kind, body: const {}, at: at);

  TranscriptLayout<DateTime> layout(
    List<ChatItem> items, {
    bool working = false,
    int? seen,
    int? end,
    Set<String> closed = const {},
    Set<int> gapsBefore = const {},
    List<DateTime> marks = const [],
    bool Function(ChatItem)? mustOpen,
  }) => TranscriptLayout.of(
    items,
    working: working,
    seen: seen,
    end: end ?? items.last.seq,
    openRuns: const {},
    shutRuns: closed,
    gapsBefore: gapsBefore,
    marks: marks,
    markTime: (mark) => mark,
    mustOpen: mustOpen ?? (_) => false,
  );

  test('the latest reply collects edits across progress and folded runs', () {
    ChatItem edit(int seq, String path) => ChatItem(
      id: 'tool-$seq',
      seq: seq,
      kind: 'tool',
      body: {
        'name': 'Edit',
        'done': true,
        'line': path,
        'detail': '@@ -1 +1 @@\n-old\n+new',
      },
    );
    final items = [
      item(0, 'user'),
      edit(1, 'a'),
      item(2, 'tool'),
      item(3, 'text'),
      edit(4, 'b'),
      edit(5, 'a'),
      item(6, 'text'),
      item(7, 'user'),
      item(8, 'text'),
    ];
    final table = layout(items);
    expect(table.editsAt(3), isEmpty);
    expect(table.editsAt(6).map((e) => e.path), ['a', 'b', 'a']);
    expect(table.editsAt(8), isEmpty);
    final split = layout(items, gapsBefore: {4});
    expect(split.editsAt(3).single.path, 'a');
    expect(split.editsAt(6).map((e) => e.path), ['b', 'a']);
    expect(layout(items, gapsBefore: {6}).editsAt(6), isEmpty);
  });

  test('only adjacent messages with a shared edge join', () {
    final day = DateTime(2026, 12, 21, 12);
    final later = DateTime(2026, 12, 21, 13);
    final night = DateTime(2026, 12, 22);
    final pair = [item(0, 'text', at: day), item(1, 'text', at: later)];
    void check(TranscriptLayout<DateTime> table, bool joined) {
      expect(table.groupAt(0, streaming: false).last, !joined);
      expect(table.groupAt(1, streaming: false).first, !joined);
    }

    check(layout(pair), true);
    check(layout(pair, gapsBefore: {1}), false);
    check(layout(pair, marks: [day]), false);
    check(layout(pair, seen: 0), false);
    check(layout([pair.first, item(1, 'text', at: night)]), false);
    for (final kind in ['tool', 'user', 'thinking', 'note']) {
      check(layout([pair.first, item(1, kind)]), false);
    }
    for (final body in [
      {'text': CarryOn.words},
      {'edit': 'old'},
      {
        'sender': {'chat': 'other'},
      },
    ]) {
      final card = ChatItem(id: 'card', seq: 1, kind: 'user', body: body);
      check(layout([item(0, 'user'), card]), false);
      check(layout([card, item(2, 'user')]), false);
    }
    final marked = layout(pair, marks: [night]);
    expect(marked.groupAt(1, streaming: true).last, isTrue);
    expect(marked.streamGroup(0, 1).first, isTrue);
  });

  test(
    'a run shares both edges with incoming messages, including streaming',
    () {
      final items = [
        item(0, 'text'),
        item(1, 'thinking'),
        item(2, 'tool'),
        item(3, 'tool'),
      ];
      final table = layout([...items, item(4, 'text')]);
      expect(table.groupAt(0, streaming: false).last, isFalse);
      expect(table.groupAt(1, streaming: false).first, isFalse);
      expect(table.groupAt(1, streaming: false).last, isFalse);
      expect(table.groupAt(4, streaming: false).first, isFalse);
      for (final open in [true, false]) {
        final tail = layout(items, working: open);
        expect(tail.hidden(3), !open);
        expect(tail.groupAt(1, streaming: false).last, isTrue);
        expect(tail.groupAt(1, streaming: true).last, isFalse);
        expect(tail.streamGroup(0, 1).first, isFalse);
      }
      final separated = layout([...items, item(4, 'user')], gapsBefore: {1});
      expect(separated.groupAt(0, streaming: false).last, isTrue);
      expect(separated.groupAt(1, streaming: false).first, isTrue);
      expect(separated.groupAt(1, streaming: false).last, isTrue);
      expect(separated.groupAt(4, streaming: false).first, isTrue);
    },
  );

  test('a folded run keeps its unread position and intervening marks', () {
    final night = DateTime(2026, 12, 21, 23);
    final midnight = DateTime(2026, 12, 22);
    final later = DateTime(2026, 12, 22, 1);
    final table = layout(
      [
        item(0, 'user', at: night),
        item(1, 'thinking', at: night),
        item(2, 'tool', at: night),
        item(3, 'tool', at: midnight),
        item(4, 'text', at: midnight),
        item(5, 'ask', at: later),
      ],
      seen: 1,
      end: 4,
      marks: [later, night],
    );

    expect(table.runOf[3], same(table.runOf[1]));
    expect(table.hidden(1), isFalse);
    expect(table.hidden(3), isTrue);
    expect(table.rowIndices(moving: (_) => false), [0, 1, 4, 5]);
    expect(table.rowIndices(moving: (id) => id == 'item-1'), [
      0,
      1,
      2,
      3,
      4,
      5,
    ]);
    expect(table.dayAt, {0: night, 4: midnight});
    expect(table.marksAt, {
      1: [night],
    });
    expect(table.footMarks, [later]);
    expect((table.newAt, table.newCount), (1, 1));
    expect(table.answered(0), isTrue);
  });

  test('a history gap stays visible between collapsed tool runs', () {
    final table = layout(
      [item(1, 'tool'), item(2, 'tool'), item(91, 'tool'), item(92, 'tool')],
      gapsBefore: {2},
    );
    expect(table.runOf[0]?.end, 1);
    expect(table.runOf[2]?.start, 2);
    expect(table.hidden(2), isFalse);
    expect(table.rowIndices(moving: (_) => false), [0, 2]);
  });

  test('a pending decision keeps a manually shut tool run visible', () {
    final items = [item(0, 'tool'), item(1, 'tool')];
    expect(layout(items, working: true).hidden(1), isFalse);
    expect(layout(items, working: true, closed: {'item-0'}).hidden(1), isTrue);
    expect(
      layout(
        items,
        closed: {'item-0'},
        mustOpen: (item) => item.seq == 1,
      ).hidden(1),
      isFalse,
    );
    expect(layout([item(0, 'thinking'), item(1, 'tool')]).runOf, [null, null]);
  });

  test('a long transcript retains its run and unread indices', () {
    final table = layout([
      for (var i = 0; i < 900; i++) ...[
        item(i * 3, 'tool'),
        item(i * 3 + 1, 'tool'),
        item(i * 3 + 2, 'text'),
      ],
    ], seen: 2695);
    expect(table.runOf[2698]?.start, 2697);
    expect(table.runOf[2699], isNull);
    expect((table.newAt, table.newCount), (2696, 2));
  });

  ChatFamilyMember<String> member(
    String id,
    int depth, [
    ChatFamilyAttention attention = ChatFamilyAttention.none,
  ]) => (item: id, id: id, depth: depth, attention: attention);

  test('folds omit their descendants and retain the strongest attention', () {
    final members = [
      member('root', 0),
      member('first', 1, ChatFamilyAttention.failed),
      member('nested', 2, ChatFamilyAttention.needsInput),
      member('next', 1, ChatFamilyAttention.limited),
      member('other', 0),
    ];
    final whole = ChatFamilyRows(members, {});
    expect(whole.rows[1].through?.depth, 1);
    expect(whole.rows[2].through?.depth, 1);
    expect(whole.rows[3].through?.depth, 0);

    final childFolded = ChatFamilyRows(members, {'first'});
    expect(childFolded.indices, {'root': 0, 'first': 1, 'next': 2, 'other': 3});
    final child = childFolded.rows[1];
    expect((child.descendants, child.opens), (1, false));
    expect(child.foldedAttention, ChatFamilyAttention.needsInput);

    final rootFolded = ChatFamilyRows(members, {'root', 'first'});
    expect(rootFolded.rows.map((row) => row.item), ['root', 'other']);
    expect(rootFolded.rows.first.descendants, 3);
    expect(
      rootFolded.rows.first.foldedAttention,
      ChatFamilyAttention.needsInput,
    );
  });
}
