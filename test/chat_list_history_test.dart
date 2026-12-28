import 'package:caldo/services/chat_list_history.dart';
import 'package:flutter_test/flutter_test.dart';

ChatListRow _row(String id, int microsecond) => {
  'id': id,
  'updated_at': DateTime.utc(
    2026,
    12,
    21,
    12,
    0,
    0,
    0,
    microsecond,
  ).toIso8601String(),
};

List<ChatListRow> _recent(int newest) => [
  for (var i = 0; i < ChatListHistory.recentLimit; i++)
    _row('chat-${newest - i}', newest - i),
];

void main() {
  test('a failed page can retry with the full timestamp cursor', () {
    final history = ChatListHistory();
    final recent = _recent(350);
    history.advanceHead(recent);

    final first = history.begin('project')!;
    expect(first.before, chatListKey(recent.last));
    expect(first.before.updatedAt, endsWith('.000151Z'));
    expect(history.begin(null), isNull);

    history.finish(first);
    final retry = history.begin('project')!;
    expect(retry.before, first.before);
    history.accept(retry, []);
    history.finish(retry);

    expect(history.hasOlder('project'), isFalse);
    expect(history.hasOlder(null), isTrue);
  });

  test('a move reopens only the destination, even during an older read', () {
    final history = ChatListHistory()..advanceHead(_recent(350));
    for (final id in ['work', 'other']) {
      final page = history.begin(id)!;
      history.accept(page, []);
      history.finish(page);
    }
    expect(history.hasOlder('work'), isFalse);
    history.reopen('work');
    final pending = history.begin('work')!;
    history.reopen('work');
    history.accept(pending, []);
    history.finish(pending);
    expect(history.hasOlder('work'), isTrue);
    expect(history.hasOlder('other'), isFalse);
  });

  test('a project can exhaust a gap before the all-projects walk', () {
    final history = ChatListHistory();
    final previous = _recent(350);
    history.advanceHead(previous);

    final initial = history.begin(null)!;
    final older = [for (var i = 0; i <= 100; i++) _row('older-$i', 150 - i)];
    history.accept(initial, older);
    history.finish(initial);

    final recent = _recent(600);
    history.advanceHead(recent);
    final filtered = history.begin('project')!;
    expect(filtered.before, chatListKey(recent.last));
    expect(filtered.until, chatListKey(previous.first));
    history.accept(filtered, []);
    history.finish(filtered);

    final allProjects = history.begin(null)!;
    expect(allProjects.before, filtered.before);
    expect(allProjects.until, filtered.until);
    history.accept(allProjects, []);
    history.finish(allProjects);

    final resume = history.begin(null)!;
    expect(resume.before, chatListKey(older[ChatListHistory.pageSize - 1]));
    expect(resume.until, isNull);
  });

  test('a pending page keeps realtime patches and deletions', () {
    final history = ChatListHistory()..advanceHead(_recent(350));
    final request = history.begin(null)!;
    final changed = _row('one', 5);
    final deleted = _row('two', 4);
    history.changed('one', {'title': 'Renamed'});
    history.changed('one', {'updated_at': '2026-12-21T12:00:00.000006Z'});
    history.forget('two');

    final rows = history.accept(request, [changed, deleted]);
    expect(request.reconcile(rows.first), {
      'id': 'one',
      'title': 'Renamed',
      'updated_at': '2026-12-21T12:00:00.000006Z',
    });
    expect(request.reconcile(rows.last), isNull);
  });
}
