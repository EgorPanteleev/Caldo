import 'package:supabase/supabase.dart';

import 'chat_list_history.dart';
import 'package:caldo_worker/services/supabase_chats.dart';

class ChatListSource {
  final SupabaseClient _client;
  final SupabaseChats _chats;

  ChatListSource(this._client) : _chats = SupabaseChats(_client);

  // Only a server response can be a baseline. The list also holds local
  // edits and Realtime patches, neither of which carries a matching tag.
  String? _owner;
  var _snapshot = <String, ({String tag, ChatListRow row})>{};
  bool _legacy = false;

  Future<List<ChatListRow>?> _refresh(String owner) async {
    if (_owner != owner) {
      _owner = owner;
      _snapshot = {};
    }
    final base = _snapshot;
    final PostgrestMap result;
    try {
      result = await _client.rpc<PostgrestMap>(
        'chat_list_head',
        params: {'p_known': base.map((id, entry) => MapEntry(id, entry.tag))},
      );
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202') rethrow;
      _legacy = true;
      return null;
    }
    if (_client.auth.currentUser?.id != owner) {
      throw StateError('Account changed while reading chats');
    }
    final next = <String, ({String tag, ChatListRow row})>{};
    for (final item in result['rows'] as List) {
      if (item is String) {
        next[item] = base[item]!;
      } else {
        final row = item['row'] as ChatListRow;
        next[row['id'] as String] = (tag: item['tag'] as String, row: row);
      }
    }
    // A later concurrent read may have already replaced this baseline.
    if (identical(_snapshot, base)) _snapshot = next;
    return [
      for (final entry in next.values) {...entry.row},
    ];
  }

  /// The chats' columns the app reads. The project a chat began in is
  /// kept whole in its row, its info and instructions too — tens of
  /// kilobytes a chat, nineteen in twenty of what reading every column
  /// brought, each time the tab was opened — of which the list shows only
  /// the name and colour.
  static const _chatColumns =
      'id, worker_id, agent, title, model, effort, dir, permission, plugins, '
      'skills, rules, prompt, preface, task_uuid, state, note, cols, rows, '
      'session, created_at, updated_at, mode, usage, account, pinned_at, muted, '
      'carry_on, project_id, project_name:project->>name, '
      'project_colour:project->>colour, parent_id, context, notes, '
      'allow_sets, roles, chat_pulls(chat_id)';

  Future<({List<ChatListRow> recent, List<ChatListRow> open})>
  readHead() async {
    const limit = ChatListHistory.recentLimit;
    final owner = _client.auth.currentUser?.id;
    if (!_legacy && owner != null) {
      final rows = await _refresh(owner);
      if (rows != null) {
        return (
          recent: rows.take(limit).toList(),
          open: rows.skip(limit).toList(),
        );
      }
    }
    final recent = await _readPage(limit: limit);
    // Keep an extra page for older live chats in the first screenful of data.
    final open = recent.length < limit
        ? const <ChatListRow>[]
        : await _readPage(
            limit: limit,
            before: chatListKey(recent.last),
            open: true,
          );
    return (recent: recent, open: open);
  }

  Future<List<ChatListRow>> readOlder(OlderChatPage page) => _readPage(
    limit: ChatListHistory.pageSize + 1,
    before: page.before,
    until: page.until,
    project: page.project,
  );

  Future<PostgrestList> _read(
    Future<PostgrestList> Function(PostgrestFilterBuilder<PostgrestList>) query,
  ) async {
    try {
      return await _chats.readList('$_chatColumns, read_seq', query);
    } on PostgrestException catch (error) {
      if (error.code != '42703' || !error.message.contains('read_seq')) {
        rethrow;
      }
      return _chats.readList(_chatColumns, query);
    }
  }

  Future<List<ChatListRow>> readHistory(List<String> ids) => _read(
    (query) async =>
        query.inFilter('id', ids).limit(1, referencedTable: 'chat_pulls'),
  );

  Future<List<ChatListRow>> _readPage({
    required int limit,
    ChatListKey? before,
    ChatListKey? until,
    bool open = false,
    String? project,
  }) => _read((rows) async {
    var query = rows;
    if (open) query = query.not('state', 'in', '(ended,failed)');
    if (project != null) query = query.eq('project_id', project);
    if (before != null) {
      final older =
          'updated_at.lt.${before.updatedAt},'
          'and(updated_at.eq.${before.updatedAt},id.gt.${before.id})';
      if (until == null) {
        query = query.or(older);
      } else {
        final newer =
            'updated_at.gt.${until.updatedAt},'
            'and(updated_at.eq.${until.updatedAt},id.lt.${until.id})';
        query = query.or('and(or($older),or($newer))');
      }
    }
    return await query
        .order('updated_at', ascending: false)
        .order('id', ascending: true)
        .limit(1, referencedTable: 'chat_pulls')
        .limit(limit);
  });
}
