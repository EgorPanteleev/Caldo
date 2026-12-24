import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/services/supabase_chats.dart';
import 'talk_feed.dart';

enum ChatSendStatus { sending, queued }

typedef ChatStatusMark = ({
  Object state,
  DateTime updatedAt,
  String title,
  String? note,
});

extension ChatStatusUpdates on ChatStatusMark {
  // The server also touches updated_at on rename.
  bool reportsStateAfter(ChatStatusMark before) =>
      state != before.state ||
      updatedAt.isAfter(before.updatedAt) &&
          (title == before.title || note != before.note);
}

typedef _Owner = (SupabaseClient, String?, String);
typedef _Files = List<Map<String, Object?>>;
typedef PrepareChatFiles =
    Future<List<Map<String, Object?>>> Function(ValueChanged<int> uploaded);
typedef ChatUpload = ({int completed, int total});

class _Outgoing {
  final _Owner owner;
  final String text;
  final at = DateTime.now();
  _Files files;
  bool queued = false;
  int completed = 0;

  _Outgoing(this.owner, this.text, this.files);

  void show(TalkFeed feed, String key) {
    feed.said(text, key, files: files, at: at);
    // Only inbox rows belong in the feed's cache. An upload may still fail.
    if (queued) feed.queued(key);
  }
}

class _FirstMessageTitle {
  final pending = <String, String>{};
  String? sent;

  String? get text => sent ?? pending.values.firstOrNull;
}

/// Owns ordered submission, optimistic echoes and send status. A UI feed
/// can disappear while a send is pending, then replay an unacknowledged line.
class ChatSendQueue {
  final SupabaseClient? Function() currentClient;
  final Future<void> Function(String) ready;
  final Iterable<TalkFeed> Function(String) openFeeds;
  final void Function(String) firstTitleChanged;
  final void Function(String)? firstTitleSaved;

  ChatSendQueue({
    required this.currentClient,
    required this.ready,
    required this.openFeeds,
    required this.firstTitleChanged,
    this.firstTitleSaved,
  });

  final _sends = <String, Future<void>>{};
  final _saving = <_Owner, int>{};
  // Echoes confirm the message. The chat row confirms the turn.
  final _awaitingTurn = <_Owner, Map<String, ChatStatusMark>>{};
  final _firstTitles = <_Owner, _FirstMessageTitle>{};
  final _changes = ValueNotifier(0);
  final _unheard = <String, Map<String, _Outgoing>>{};

  Listenable get changes => _changes;

  ChatUpload? uploadOf(String chat) {
    final lines = _unheard[chat];
    if (lines == null) return null;
    final client = currentClient();
    if (client == null) return null;
    final owner = (client, client.auth.currentUser?.id, chat);
    for (final line in lines.values) {
      if (line.owner == owner && !line.queued && line.files.isNotEmpty) {
        return (completed: line.completed, total: line.files.length);
      }
    }
    return null;
  }

  String? firstTitle(String chat, {bool savedOnly = false}) {
    final client = currentClient();
    if (client == null) return null;
    final title = _firstTitles[(client, client.auth.currentUser?.id, chat)];
    return savedOnly ? title?.sent : title?.text;
  }

  void confirmFirstTitle(String chat) {
    final client = currentClient();
    if (client != null) {
      final title = _firstTitles.remove((
        client,
        client.auth.currentUser?.id,
        chat,
      ));
      // Realtime can win the race with the insert response after the user
      // leaves. An open conversation already caches its incoming chat row.
      if (title != null && openFeeds(chat).isEmpty) firstTitleSaved?.call(chat);
    }
  }

  ChatSendStatus? status(String chat, ChatStatusMark mark) {
    final client = currentClient();
    if (client == null) return null;
    final owner = (client, client.auth.currentUser?.id, chat);
    if (_saving.containsKey(owner)) return ChatSendStatus.sending;
    if (_awaitingTurn[owner]?.values.any(
          (before) => !mark.reportsStateAfter(before),
        ) ??
        false) {
      return ChatSendStatus.queued;
    }
    return null;
  }

  void acknowledge(String chat, String key) {
    final lines = _unheard[chat];
    if (lines == null) return;
    lines.remove(key);
    if (lines.isEmpty) _unheard.remove(chat);
  }

  void deliveryFailed(String chat, String key) {
    acknowledge(chat, key);
    final client = currentClient();
    if (client == null) return;
    final owner = (client, client.auth.currentUser?.id, chat);
    if (_retireTurn(owner, key)) _changes.value++;
  }

  bool _retireTurn(_Owner owner, String key) {
    final waiting = _awaitingTurn[owner];
    if (waiting?.remove(key) == null) return false;
    if (waiting!.isEmpty) _awaitingTurn.remove(owner);
    return true;
  }

  void observe(String chat, ChatStatusMark mark) {
    final client = currentClient();
    if (client == null) return;
    final owner = (client, client.auth.currentUser?.id, chat);
    final waiting = _awaitingTurn[owner];
    if (waiting == null) return;
    waiting.removeWhere((_, before) => mark.reportsStateAfter(before));
    // Renames also advance updated_at. Retain the expected turn and use
    // the renamed row as the baseline for its next state or activity.
    waiting.updateAll(
      (_, before) => mark.updatedAt.isAfter(before.updatedAt) ? mark : before,
    );
    if (waiting.isEmpty) _awaitingTurn.remove(owner);
  }

  void replay(String chat, TalkFeed feed) {
    final client = currentClient();
    if (client == null) return;
    final owner = (client, client.auth.currentUser?.id, chat);
    for (final MapEntry(:key, :value) in [...?_unheard[chat]?.entries]) {
      if (value.owner == owner) value.show(feed, key);
    }
  }

  void forget(String chat) {
    _unheard.remove(chat);
    _awaitingTurn.removeWhere((owner, _) => owner.$3 == chat);
    _firstTitles.removeWhere((owner, _) => owner.$3 == chat);
  }

  void retireOtherAccounts() {
    final client = currentClient();
    final user = client?.auth.currentUser?.id;
    _awaitingTurn.removeWhere(
      (owner, _) => owner.$1 != client || owner.$2 != user,
    );
    _firstTitles.removeWhere(
      (owner, _) => owner.$1 != client || owner.$2 != user,
    );
    for (final lines in _unheard.values) {
      lines.removeWhere(
        (_, line) => line.owner.$1 != client || line.owner.$2 != user,
      );
    }
    _unheard.removeWhere((_, lines) => lines.isEmpty);
  }

  /// Waits for the submissions already made in this chat to settle.
  Future<void>? pending(String chat) => _sends[chat];

  Future<void> send(
    ChatInput input, {
    ChatStatusMark? before,
    String? firstTitle,
    TalkFeed? over,
    void Function(String)? onLocalMessage,
    PrepareChatFiles? prepare,
    void Function(Map<String, dynamic>)? broadcast,
  }) {
    final ChatInput(:chat, :kind, :key, :data, :cols, :rows, :files) = input;
    final client = currentClient()!;
    final user = client.auth.currentUser?.id;
    final owner = (client, user, chat);
    final kept = kind == 'line';
    final showStatus =
        kept &&
        before != null &&
        (data?.trim().isNotEmpty == true || files.isNotEmpty);
    bool active() =>
        identical(client, currentClient()) &&
        client.auth.currentUser?.id == user;

    final line = kept ? _Outgoing(owner, data ?? '', files) : null;
    if (line != null) (_unheard[chat] ??= {})[key] = line;
    final notify = showStatus || kept && files.isNotEmpty;
    if (showStatus) {
      (_awaitingTurn[owner] ??= {})[key] = before;
      _saving.update(owner, (count) => count + 1, ifAbsent: () => 1);
    }
    if (notify) _changes.value++;
    if (line != null && over != null) {
      line.show(over, key);
      onLocalMessage?.call('u$key');
    }
    var titleChanged = false;
    if (firstTitle != null) {
      final title = _firstTitles.putIfAbsent(owner, _FirstMessageTitle.new);
      if (title.sent == null) {
        final previous = title.text;
        title.pending[key] = firstTitle;
        titleChanged = previous != title.text;
      }
    }

    final saved = (_sends[chat] ?? Future<void>.value()).then((_) async {
      _Files sentFiles;
      try {
        await ready(chat);
        if (!active()) throw StateError('The account changed.');
        sentFiles = prepare == null
            ? files
            : await prepare((completed) {
                if (line == null || !active()) return;
                line.completed = completed;
                _changes.value++;
              });
        if (!active()) throw StateError('The account changed.');
        await SupabaseChats(client).enqueue(
          ChatInput(
            chat: chat,
            kind: kind,
            key: key,
            data: data,
            cols: cols,
            rows: rows,
            files: sentFiles,
          ),
        );
      } catch (_) {
        if (showStatus) _retireTurn(owner, key);
        if (line != null) {
          acknowledge(chat, key);
          for (final feed in {?over, ...openFeeds(chat)}) {
            feed.unsaid(key);
          }
        }
        if (_firstTitles[owner] case final title?) {
          final previous = title.text;
          title.pending.remove(key);
          if (title.text == null) _firstTitles.remove(owner);
          if (previous != title.text && active()) firstTitleChanged(chat);
        }
        rethrow;
      }
      // A committed message should not be retried if the account changed
      // while the reply was in flight. Its echoes belong to the old client.
      if (!active()) {
        if (line != null) acknowledge(chat, key);
        return;
      }
      // The inbox can accept the message before its chat update reaches us.
      if (_firstTitles[owner] case final title?) {
        if (title.pending[key] case final excerpt?) {
          title.sent = excerpt;
          title.pending.clear();
          firstTitleSaved?.call(chat);
        }
      }
      // An echo, failure or account change can retire the line before
      // the insert response returns. Never put it back in that case.
      if (line != null && identical(_unheard[chat]?[key], line)) {
        final feeds = {?over, ...openFeeds(chat)};
        if (feeds.any((feed) => feed.acknowledged(key))) {
          acknowledge(chat, key);
        } else {
          line.files = sentFiles;
          line.queued = true;
          for (final feed in feeds) {
            line.show(feed, key);
          }
        }
      }
      broadcast?.call({
        'kind': kind,
        'data': data,
        'key': key,
        if (sentFiles.isNotEmpty) 'files': sentFiles,
      });
    });
    final sent = notify
        ? saved.whenComplete(() {
            if (showStatus) {
              final remaining = _saving[owner]! - 1;
              if (remaining == 0) {
                _saving.remove(owner);
              } else {
                _saving[owner] = remaining;
              }
            }
            _changes.value++;
          })
        : saved;
    final settled = _sends[chat] = sent.then((_) {}, onError: (Object _) {});
    unawaited(
      settled.then((_) {
        if (identical(_sends[chat], settled)) _sends.remove(chat);
      }),
    );
    if (titleChanged) firstTitleChanged(chat);
    return sent;
  }
}
