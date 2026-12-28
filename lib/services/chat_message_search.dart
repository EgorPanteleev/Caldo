import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart' show ChatItem;
import 'package:supabase/supabase.dart';

import '../presentation/transcript_layout.dart';

typedef MessageHit = ({Map<String, dynamic> chat, ChatItem item});

/// Read only messages, including those outside the loaded list and history.
/// Keep the list's older-chat cursor independent of message paging.
class ChatMessageSearch {
  static const pageSize = 30;
  final SupabaseClient client;
  final String? user;
  final String query;
  final String? project;
  final void Function() changed;

  final hits = <MessageHit>[];
  final _seen = <(String, String)>{};
  int _offset = 0;
  bool loading = true;
  bool failed = false;
  bool more = false;
  Timer? _timer;
  bool _closed = false;

  ChatMessageSearch(this.client, this.query, this.project, this.changed)
    : user = client.auth.currentUser?.id {
    _timer = Timer(const Duration(milliseconds: 300), _read);
  }

  bool get current => !_closed && user == client.auth.currentUser?.id;

  void dispose() {
    _closed = true;
    _timer?.cancel();
  }

  void loadMore() {
    if (!current || loading || !(more || failed)) return;
    loading = true;
    failed = false;
    changed();
    unawaited(_read());
  }

  Future<void> _read() async {
    if (!current) return;
    try {
      // PostgreSQL's ***= prefix treats the rest as literal text, including
      // punctuation that would be wildcards in a PostgREST ilike filter.
      var rows = client
          .from('chat_items')
          .select(
            'id,seq,at,kind,body,chats!inner(id,agent,title,first_message_excerpt,'
            'project_id,updated_at)',
          )
          .inFilter('kind', ['user', 'text'])
          .isFilter('body->>edit', null)
          .imatchRegex('body->>text', '***=$query');
      if (project != null) rows = rows.eq('chats.project_id', project!);
      final page = await rows
          .order('at', ascending: false)
          .order('chat_id')
          .order('seq', ascending: false)
          .order('id')
          .range(_offset, _offset + pageSize);
      if (!current) return;
      for (final row in page.take(pageSize)) {
        final chat = row['chats'] as Map<String, dynamic>;
        final item = ChatItem.fromJson(row);
        if (TranscriptLayout.isMessage(item) &&
            _seen.add((chat['id'] as String, item.id))) {
          hits.add((chat: chat, item: item));
        }
      }
      more = page.length > pageSize;
      _offset += pageSize;
    } catch (_) {
      if (!current) return;
      failed = true;
    }
    loading = false;
    changed();
  }
}
