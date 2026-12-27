import 'dart:async';

import 'package:caldo/services/chat_cache.dart';

// The route closes under the widget test clock. Let SQLite finish those
// queued writes in the real I/O zone in which the cache was opened.
class WidgetChatCache extends ChatHistoryCache {
  WidgetChatCache(String path) : super(root: Future.value(path));

  final _io = Zone.current;

  @override
  Future<void> rememberPlace(String owner, String chat, ChatPlace? place) =>
      _io.run(() => super.rememberPlace(owner, chat, place));
}
