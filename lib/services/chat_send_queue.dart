import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/services/supabase_chats.dart';
import 'talk_feed.dart';

enum ChatSendStatus { sending, queued }

typedef SendStatusMark = (Object, DateTime);
typedef _Owner = (SupabaseClient, String?, String);
typedef _Files = List<Map<String, Object?>>;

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

  ChatSendQueue({
    required this.currentClient,
    required this.ready,
    required this.openFeeds,
    required this.firstTitleChanged,
  });

  final _sends = <String, Future<void>>{};
  final _saving = <_Owner, int>{};
  final _firstTitles = <_Owner, _FirstMessageTitle>{};
  final _changes = ValueNotifier(0);
  final _unheard =
      <
        String,
        Map<
          String,
          ({
            String text,
            _Files files,
            DateTime at,
            _Owner owner,
            SendStatusMark? previous,
          })
        >
      >{};

  Listenable get changes => _changes;

  String? firstTitle(String chat) {
    final client = currentClient();
    return client == null
        ? null
        : _firstTitles[(client, client.auth.currentUser?.id, chat)]?.text;
  }

  void confirmFirstTitle(String chat) {
    final client = currentClient();
    if (client != null) {
      _firstTitles.remove((client, client.auth.currentUser?.id, chat));
    }
  }

  ChatSendStatus? status(String chat, SendStatusMark previous) {
    final client = currentClient();
    if (client == null) return null;
    final owner = (client, client.auth.currentUser?.id, chat);
    if (_saving.containsKey(owner)) return ChatSendStatus.sending;
    if (_unheard[chat]?.values.any(
          (line) => line.owner == owner && line.previous == previous,
        ) ??
        false) {
      return ChatSendStatus.queued;
    }
    return null;
  }

  void acknowledge(String chat, String key) {
    final lines = _unheard[chat];
    if (lines?.remove(key) case final line?) {
      if (lines!.isEmpty) _unheard.remove(chat);
      if (line.previous != null) _changes.value++;
    }
  }

  void replay(String chat, TalkFeed feed) {
    final client = currentClient();
    if (client == null) return;
    final owner = (client, client.auth.currentUser?.id, chat);
    for (final MapEntry(:key, :value) in [...?_unheard[chat]?.entries]) {
      if (value.owner != owner) continue;
      feed
        ..said(value.text, key, files: value.files, at: value.at)
        ..queued(key);
    }
  }

  void forget(String chat) {
    _unheard.remove(chat);
    _firstTitles.removeWhere((owner, _) => owner.$3 == chat);
  }

  void retireOtherAccounts() {
    final client = currentClient();
    final user = client?.auth.currentUser?.id;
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
    SendStatusMark? before,
    String? firstTitle,
    TalkFeed? over,
    void Function(String)? onLocalMessage,
    Future<List<Map<String, Object?>>> Function()? prepare,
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

    if (showStatus) {
      _saving.update(owner, (count) => count + 1, ifAbsent: () => 1);
      _changes.value++;
    }
    if (kept && over != null) {
      over.said(data ?? '', key, files: files);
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
        sentFiles = prepare == null ? files : await prepare();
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
        if (kept) over?.unsaid(key);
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
      if (!active()) return;
      // Retain the first saved title through inbox delivery, until the
      // chat row carries the worker's recorded first message.
      if (_firstTitles[owner] case final title?) {
        if (title.pending[key] case final excerpt?) {
          title.sent = excerpt;
          title.pending.clear();
        }
      }
      if (kept) {
        final feeds = {?over, ...openFeeds(chat)};
        // The worker can echo before the insert response returns.
        if (!feeds.any((feed) => feed.acknowledged(key))) {
          (_unheard[chat] ??= {})[key] = (
            text: data ?? '',
            files: sentFiles,
            at: DateTime.now(),
            owner: owner,
            previous: showStatus ? before : null,
          );
          for (final feed in feeds) {
            feed
              ..said(data ?? '', key, files: sentFiles)
              ..queued(key);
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
    final sent = showStatus
        ? saved.whenComplete(() {
            final remaining = _saving[owner]! - 1;
            if (remaining == 0) {
              _saving.remove(owner);
            } else {
              _saving[owner] = remaining;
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
