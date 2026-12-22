/// The words the app, the worker and the database share for a chat: its
/// states, the kinds of input the app leaves it, and the kinds of item its
/// transcript is made of.
///
/// They are written as strings in the app (`services/agents.dart`), the
/// worker (`worker.dart`, `talk.dart`, `chat_tools.dart`) and the check
/// constraints of `supabase/migrations`, and a word one of them used that
/// another did not know cost a day: `chat_items_kind_check` refused a kind
/// the worker began to post, and held back every later item of the chat.
/// The wire tests compare these lists and the migrated PostgreSQL constraints
/// to the same fixture and verify how the app reads each state.
library;

abstract final class Wire {
  /// `chats.state`, from asked for to ended.
  static const chatStates = {
    'new',
    'waiting',
    'running',
    'asking',
    'idle',
    'finished',
    'your_turn',
    'limited',
    'ended',
    'failed',
  };

  /// `chat_in.kind`: what the app leaves for a chat's worker.
  static const inputKinds = {
    'keys',
    'line',
    'size',
    'stop',
    'start',
    'answer',
    'interrupt',
    'mode',
    'settings',
    'clear',
    'compact',
    'picture',
    'edit',
  };

  /// `chat_items.kind`: what a chat's transcript is made of.
  static const itemKinds = {'user', 'text', 'thinking', 'tool', 'ask', 'note'};

  /// Rows counted by the unread RPC and its older-server query fallback.
  static const unreadItemKinds = ['text', 'ask'];

  /// The key a chat's first message is shown under in the app while the
  /// chat is not begun: once its worker says it, its item — `u` and the
  /// key, as each of the user's messages is — takes that one's place.
  static const openingKey = 'opening';

  /// Data on a Stop that may preempt a launch still being prepared.
  static const startupStop = 'startup';

  static String stopStartupOf(String startKey) => '$startupStop/$startKey';

  static String? startupStopTarget(Object? data) {
    const prefix = '$startupStop/';
    return data is String && data.startsWith(prefix)
        ? data.substring(prefix.length)
        : null;
  }
}
