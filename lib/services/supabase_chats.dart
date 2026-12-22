import 'package:caldo_chat/caldo_chat.dart' show ChatInput;
import 'package:supabase/supabase.dart';

import '../utils/chat_title.dart' show readWithFirstMessage;

/// Chat queries on the caller's existing client. The app supplies its paging
/// filters and the CLI supplies its smaller projection.
class SupabaseChats {
  final SupabaseClient _client;

  const SupabaseChats(this._client);

  Future<void> enqueue(ChatInput input) =>
      _client.from('chat_in').insert(input.toJson());

  Future<PostgrestList> readList(
    String columns,
    Future<PostgrestList> Function(PostgrestFilterBuilder<PostgrestList>) read,
  ) => readWithFirstMessage(
    (excerpt) => read(_client.from('chats').select('$columns$excerpt')),
  );
}
