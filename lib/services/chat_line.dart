import 'dart:async';

import 'package:supabase/supabase.dart';

import 'local_chat.dart';

/// A chat's private channel, `chat:<id>`: what the worker says as it
/// happens comes on it, and committed input wakes the worker on it.
class ChatLine {
  final SupabaseClient client;
  final RealtimeChannel channel;
  late final String? _owner;
  late final LocalChat local;
  int holders = 0;
  bool joined = false;

  ChatLine(
    this.client,
    String chat, {
    bool Function()? current,
    bool shell = false,
  }) : channel = client.channel(
         'chat:$chat',
         opts: const RealtimeChannelConfig(private: true),
       ) {
    _owner = client.auth.currentUser?.id;
    local = LocalChat(
      shell: shell,
      active: () =>
          (current?.call() ?? true) &&
          sameAccount &&
          client.auth.currentSession?.isExpired == false &&
          channel.canPush,
      request: (nonce) => unawaited(
        channel
            .sendBroadcastMessage(
              event: 'local_request_v1',
              payload: {'nonce': nonce},
            )
            .then((_) {}, onError: (Object _) {}),
      ),
    );
    channel.onBroadcast(
      event: 'out',
      callback: (message) {
        if (_terminals.isEmpty) return;
        final piece = chatBroadcastPayload(message);
        for (final output in _terminals.toList()) {
          output(piece);
        }
      },
    );
    channel.onBroadcast(
      event: 'local_offer_v1',
      callback: (message) {
        unawaited(local.offer(chatBroadcastPayload(message)));
      },
    );
  }

  // A prepared shell can outlive several terminal views. Keep just one
  // broadcast handler on the channel and detach each view on close.
  final _terminals = <void Function(Map<String, dynamic>)>{};

  void Function() terminal(void Function(Map<String, dynamic>) output) {
    _terminals.add(output);
    final detach = local.listen(output);
    return () {
      detach();
      _terminals.remove(output);
    };
  }

  bool get sameAccount =>
      _owner != null && client.auth.currentUser?.id == _owner;

  void close() {
    _terminals.clear();
    local.close();
    unawaited(client.removeChannel(channel));
  }

  /// Joined once: broadcasts need no binding at the join, so the feeds
  /// holding it add theirs after. What is cast before waits for it.
  void join() {
    if (joined) return;
    joined = true;
    local.joining();
    channel.subscribe((status, _) {
      local.subscribed(status == RealtimeSubscribeStatus.subscribed);
    });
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
