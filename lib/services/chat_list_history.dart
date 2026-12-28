/// A key retains the server's full timestamp when used as a query boundary.
typedef ChatListKey = ({String updatedAt, String id});

typedef ChatListRow = Map<String, dynamic>;

ChatListKey chatListKey(ChatListRow row) =>
    (updatedAt: row['updated_at'] as String, id: row['id'] as String);

class OlderChatPage {
  final String? project;
  final ChatListKey before;
  final _HistoryGap? _gap;
  bool _reopened = false;
  final _changes = <String, ChatListRow?>{};

  OlderChatPage._(this.project, this.before, this._gap);

  ChatListKey? get until => _gap?.end;

  ChatListRow? reconcile(ChatListRow row) {
    final id = row['id'] as String;
    if (!_changes.containsKey(id)) return row;
    final change = _changes[id];
    return change == null ? null : {...row, ...change};
  }
}

/// Tracks the loaded history and keeps project-filtered cursors independent.
class ChatListHistory {
  static const recentLimit = 200;
  static const pageSize = 100;

  ChatListKey? _start;
  ChatListKey? _recentNewest;
  final _gaps = <_HistoryGap>[];
  // A null cursor here means that this filter's history was exhausted.
  final _after = <String?, ChatListKey?>{};
  final _visited = <String>{};
  var _recent = <String>{};
  OlderChatPage? _pending;

  bool get loading => _pending != null;
  Iterable<String> get visited => _visited;
  Iterable<String> get nextRefresh => _visited.take(pageSize);

  _HistoryGap? _nextGap(String? project) =>
      _gaps.where((gap) => gap.next(project) != null).firstOrNull;

  bool hasOlder(String? project) =>
      _nextGap(project) != null ||
      (_start != null &&
          (!_after.containsKey(null) || _after[null] != null) &&
          (!_after.containsKey(project) || _after[project] != null));

  /// A moved chat can be older than a project's exhausted cursor.
  /// Leave the global cursor and unrelated projects alone.
  void reopen(String project) {
    _after.remove(project);
    for (final gap in _gaps) {
      gap.after.remove(project);
    }
    if (_pending?.project == project) _pending!._reopened = true;
  }

  OlderChatPage? begin(String? project) {
    if (loading || !hasOlder(project)) return null;
    final gap = _nextGap(project);
    final before = gap?.next(project) ?? _after[project] ?? _start!;
    return _pending = OlderChatPage._(project, before, gap);
  }

  bool isPending(OlderChatPage page) => identical(_pending, page);

  void finish(OlderChatPage page) {
    if (isPending(page)) _pending = null;
  }

  Iterable<ChatListRow> accept(OlderChatPage request, List<ChatListRow> rows) {
    final page = rows.take(pageSize);
    if (request._reopened) return page;
    final next = rows.length > pageSize ? chatListKey(page.last) : null;
    final gap = request._gap;
    if (gap == null) {
      _after[request.project] = next;
    } else if (request.project == null && next == null) {
      _gaps.remove(gap);
    } else {
      gap.after[request.project] = next;
    }
    return page;
  }

  void visit(String id) => _visited.add(id);

  void revisit(String id) {
    _visited
      ..remove(id)
      ..add(id);
  }

  void changed(String id, ChatListRow row) {
    final changes = _pending?._changes;
    if (changes != null) changes[id] = {...?changes[id], ...row};
  }

  void forget(String id) {
    _pending?._changes[id] = null;
    _visited.remove(id);
    _recent.remove(id);
  }

  void advanceHead(List<ChatListRow> recent) {
    final tail = recent.length == recentLimit ? chatListKey(recent.last) : null;
    if (_after.isEmpty && !loading && _gaps.isEmpty) {
      _start = tail;
    } else {
      // A reconnect can skip unseen chats between the two recent windows.
      final previous = _recentNewest;
      if (tail != null && previous != null && _newerThan(tail, previous)) {
        _gaps.insert(0, _HistoryGap(tail, previous));
      }
      _visited.addAll(_recent);
    }
    _recentNewest = recent.isEmpty ? null : chatListKey(recent.first);
    _recent = {for (final row in recent) row['id'] as String};
    _visited.removeAll(_recent);
  }

  static bool _newerThan(ChatListKey a, ChatListKey b) {
    final time = DateTime.parse(
      a.updatedAt,
    ).compareTo(DateTime.parse(b.updatedAt));
    return time > 0 || (time == 0 && a.id.compareTo(b.id) < 0);
  }
}

/// Walk a skipped span before resuming the saved cursor for older pages.
class _HistoryGap {
  final ChatListKey start;
  final ChatListKey end;
  final after = <String?, ChatListKey?>{};

  _HistoryGap(this.start, this.end);

  ChatListKey? next(String? project) =>
      after.containsKey(project) ? after[project] : after[null] ?? start;
}
