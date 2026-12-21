import 'dart:async';

import 'package:supabase/supabase.dart';

/// A chat's private channel, `chat:<id>`: what the worker says as it
/// happens comes on it, and typed input goes on it ahead of its row.
class ChatLine {
  final SupabaseClient client;
  final RealtimeChannel channel;
  int holders = 0;
  bool joined = false;

  ChatLine(this.client, String chat)
    : channel = client.channel(
        'chat:$chat',
        opts: const RealtimeChannelConfig(private: true),
      );

  /// Joined once: broadcasts need no binding at the join, so the feeds
  /// holding it add theirs after. What is cast before waits for it.
  void join() {
    if (joined) return;
    joined = true;
    channel.subscribe();
  }

  /// Input heard by the worker at once — a copy: the client writes its own
  /// keys into the map it is given.
  void cast(Map<String, dynamic> input) => unawaited(
    channel
        .sendBroadcastMessage(event: 'in', payload: {...input})
        .then((_) {}, onError: (Object _) {}),
  );
}

/// A broadcast's own payload, whether or not it comes wrapped.
Map<String, dynamic> chatBroadcastPayload(Map<String, dynamic> message) =>
    message['payload'] is Map
    ? Map<String, dynamic>.from(message['payload'] as Map)
    : message;
