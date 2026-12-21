import 'package:supabase/supabase.dart';

import '../utils/chat_title.dart';
import 'chat_list_history.dart';

class ChatListSource {
  final SupabaseClient _client;

  ChatListSource(this._client);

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

  Future<List<ChatListRow>> readHistory(List<String> ids) =>
      readWithFirstMessage(
        (excerpt) async => _client
            .from('chats')
            .select('$_chatColumns$excerpt')
            .inFilter('id', ids)
            .limit(1, referencedTable: 'chat_pulls'),
      );

  Future<List<ChatListRow>> _readPage({
    required int limit,
    ChatListKey? before,
    ChatListKey? until,
    bool open = false,
    String? project,
  }) => readWithFirstMessage((excerpt) async {
    var query = _client.from('chats').select('$_chatColumns$excerpt');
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
