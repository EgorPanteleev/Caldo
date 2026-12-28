import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput, ChatItem, Wire;
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/services/supabase_chats.dart';
import 'chat_outbox.dart';
import 'chat_transfer.dart';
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
    Future<List<Map<String, Object?>>> Function(ChatUpload uploaded);

class _Outgoing {
  final _Owner owner;
  String text;
  int editVersion = 0;
  final DateTime at;
  _Files files;
  bool queued = false;
  // Only the active attachment needs to repaint as files finish.
  final ChatUpload? uploaded;

  _Outgoing(this.owner, this.text, this.files, [DateTime? time])
    : at = time ?? DateTime.now(),
      uploaded = files.isEmpty ? null : ChatUpload();

  void show(TalkFeed feed, String key) {
    feed.said(text, key, files: files, at: at, editVersion: editVersion);
    // Only inbox rows belong in the feed's cache. An upload may still fail.
    if (queued) feed.queued(key);
  }
}

class _FirstMessageTitle {
  final pending = <String, String>{};
  String? sent;

  String? get text => sent ?? pending.values.firstOrNull;
}

class _Start {
  final String? restartKey;
  ChatStatusMark? before;
  late final Future<bool> write;
  Timer? retry;

  _Start(this.restartKey, this.before);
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
  final _direct = <_Owner, Future<void>>{};
  final _starts = <_Owner, _Start>{};
  // At most three UTF-8 bytes per UTF-16 unit, within the worker's 2 KiB
  // grouping limit. Leave a single larger paste intact.
  static const _keyUnits = 2048 ~/ 3;
  final _keys =
      <String, ({_Owner owner, StringBuffer text, Future<void> sent})>{};
  final _saving = <_Owner, Set<String>>{};
  // Echoes confirm the message. The chat row confirms the turn.
  final _awaitingTurn = <_Owner, Map<String, ChatStatusMark>>{};
  final _firstTitles = <_Owner, _FirstMessageTitle>{};
  final _changes = ValueNotifier(0);
  final _unheard = <String, Map<String, _Outgoing>>{};

  Listenable get changes => _changes;

  /// Number of uploaded files for this local echo. Null while waiting
  /// behind another message or once the inbox accepts it.
  ChatUpload? uploadOf(String chat, String itemId) {
    if (!itemId.startsWith('u')) return null;
    final line = _unheard[chat]?[itemId.substring(1)];
    if (line == null || line.queued) return null;
    final client = currentClient();
    if (client == null ||
        line.owner != (client, client.auth.currentUser?.id, chat)) {
      return null;
    }
    return line.uploaded;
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
    final saving = _saving[owner];
    // An upload and any lines behind it give the worker no turn to stop.
    // An earlier accepted line can still be waiting for its turn.
    if (saving != null && _unheard[chat]?[saving.first]?.uploaded == null) {
      return ChatSendStatus.sending;
    }
    if (_awaitingTurn[owner]?.entries.any(
          (entry) =>
              saving?.contains(entry.key) != true &&
              !mark.reportsStateAfter(entry.value),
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
    final start = _starts[owner];
    if (start case _Start(before: final before?)) {
      if (mark.reportsStateAfter(before)) {
        _finishStart(owner, start);
      } else if (mark.updatedAt.isAfter(before.updatedAt)) {
        start.before = mark;
      }
    }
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

  void restore(
    ChatPost post,
    List<Map<String, Object?>> files,
    String? firstTitle,
  ) {
    final client = currentClient()!;
    final owner = (client, client.auth.currentUser?.id, post.chat);
    final line = (_unheard[post.chat] ??= {})[post.key] = _Outgoing(
      owner,
      post.message,
      files,
      post.at,
    );
    for (final feed in openFeeds(post.chat)) {
      line.show(feed, post.key);
    }
    if (firstTitle != null) {
      final title = _firstTitles.putIfAbsent(owner, _FirstMessageTitle.new);
      title.pending[post.key] = firstTitle;
    }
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
    _discardStarts((owner) => owner.$3 == chat);
    _unheard.remove(chat);
    _awaitingTurn.removeWhere((owner, _) => owner.$3 == chat);
    _firstTitles.removeWhere((owner, _) => owner.$3 == chat);
  }

  void retireOtherAccounts() {
    final client = currentClient();
    final user = client?.auth.currentUser?.id;
    _discardStarts((owner) => owner.$1 != client || owner.$2 != user);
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

  /// Keep Start visible while earlier uploads and the chat update finish,
  /// even when the screen that requested it has gone away.
  Future<bool>? pendingStart(String chat) => _pendingStart(chat)?.write;

  String? pendingRestartKey(String chat) => _pendingStart(chat)?.restartKey;

  _Start? _pendingStart(String chat) {
    final client = currentClient();
    if (client == null) return null;
    return _starts[(client, client.auth.currentUser?.id, chat)];
  }

  void _discardStarts(bool Function(_Owner) discard) {
    _starts.removeWhere((owner, start) {
      if (!discard(owner)) return false;
      start.retry?.cancel();
      return true;
    });
  }

  void _finishStart(_Owner owner, _Start start) {
    if (_starts[owner] != start) return;
    start.retry?.cancel();
    _starts.remove(owner);
    _changes.value++;
  }

  void stopRestart(String chat, String key) {
    final client = currentClient();
    if (client == null) return;
    final owner = (client, client.auth.currentUser?.id, chat);
    final start = _starts[owner];
    if (start != null && start.restartKey == key) _finishStart(owner, start);
  }

  Future<bool> start(
    String chat,
    Future<bool> Function() release, {
    String? restartKey,
    ChatStatusMark? before,
  }) {
    final client = currentClient()!;
    final owner = (client, client.auth.currentUser?.id, chat);
    if (_starts[owner] case final existing?) return existing.write;
    final start = _Start(restartKey, before);
    start.write = release()
        .then((saved) {
          // Start changes the chat row immediately. A restart only writes
          // the inbox, so keep its Stop target until the worker responds.
          if (saved && restartKey != null && _starts[owner] == start) {
            start.retry = Timer(
              const Duration(seconds: 10),
              () => _finishStart(owner, start),
            );
          }
          return saved;
        })
        .whenComplete(() {
          if (start.retry == null) _finishStart(owner, start);
        });
    _starts[owner] = start;
    _changes.value++;
    return start.write;
  }

  void _track(String chat, Future<void> sent) {
    final settled = _sends[chat] = sent.then((_) {}, onError: (Object _) {});
    unawaited(
      settled.then((_) {
        if (identical(_sends[chat], settled)) _sends.remove(chat);
      }),
    );
  }

  Future<T> _afterSends<T>(
    String chat,
    Future<T> Function(_Owner owner, bool Function() active) write,
  ) {
    final client = currentClient()!;
    final owner = (client, client.auth.currentUser?.id, chat);
    bool active() =>
        identical(client, currentClient()) &&
        client.auth.currentUser?.id == owner.$2;
    _keys.remove(chat);
    final saved = (_sends[chat] ?? Future<void>.value()).then((_) async {
      await ready(chat);
      return write(owner, active);
    });
    _track(chat, saved);
    return saved;
  }

  /// Withdraw inbox messages after uploads settle and before Start can
  /// release the chat. The opening lives on the chat itself.
  Future<void> deleteQueued(
    String chat,
    List<ChatItem> messages, {
    required TalkFeed over,
    required String prompt,
    required String? preface,
    required void Function(Map<String, dynamic>) onSaved,
  }) => _afterSends(chat, (owner, active) async {
    final pending = messages.where(TalkFeed.pending);
    final lines = <Map<String, Object?>>[];
    Map<String, Object?>? opening;
    for (final item in pending) {
      final key = item.id.substring(1);
      if (key == Wire.openingKey) {
        opening = {
          'prompt': prompt,
          'preface': preface,
          'keys': [
            for (final file
                in (item.body['files'] as List? ?? const []).whereType<Map>())
              file['key'],
          ],
        };
      } else {
        lines.add({
          'key': key,
          'data': item.text,
          'version': item.body['edit_version'] ?? 0,
        });
      }
    }
    if (!active()) throw StateError('The account changed.');
    final result = await owner.$1.rpc<Map<String, dynamic>>(
      'delete_queued_messages',
      params: {
        'p_chat': chat,
        'p_opening': opening,
        'p_lines': lines,
        'p_ids': [
          for (final item in messages)
            if (!TalkFeed.pending(item)) item.id,
        ],
      },
    );
    if (!active()) return;
    for (final item in pending) {
      deliveryFailed(chat, item.id.substring(1));
    }
    _firstTitles.remove(owner);
    final applied = [
      for (final feed in {over, ...openFeeds(chat)})
        feed.applyDeletion(messages),
    ];
    onSaved(result);
    await Future.wait(applied);
  });

  /// Replace an inbox line after its original insert and before Start.
  /// A worker claim or an edit on another device can win the race.
  Future<bool> editQueued(
    String chat,
    ChatItem item,
    String text, {
    required void Function(String) onExcerpt,
  }) => _afterSends(chat, (owner, active) async {
    if (!active()) return false;
    final client = owner.$1;
    final key = item.id.substring(1);
    final result = await client.rpc<Map<String, dynamic>?>(
      'edit_queued_message',
      params: {
        'p_chat': chat,
        'p_key': key,
        'p_before': item.text,
        'p_version': item.body['edit_version'] ?? 0,
        'p_text': text,
      },
    );
    if (result == null || !active()) return false;
    final version = result['edit_version'] as int;
    final line = _unheard[chat]?[key];
    if (line != null && line.owner == owner) {
      line.text = text;
      line.editVersion = version;
    }
    for (final feed in openFeeds(chat)) {
      feed.said(
        text,
        key,
        files: item.body['files'] is List
            ? [
                for (final file
                    in (item.body['files'] as List).whereType<Map>())
                  file.cast(),
              ]
            : const [],
        at: item.at,
        editVersion: version,
      );
      feed.queued(key);
    }
    if (result['excerpt'] case final String excerpt) {
      onExcerpt(excerpt);
    }
    return true;
  });

  Future<void> send(
    ChatInput input, {
    ChatStatusMark? before,
    ChatSubmission? submission,
    String? firstTitle,
    TalkFeed? over,
    void Function(String)? onLocalMessage,
    PrepareChatFiles? prepare,
    void Function(Map<String, dynamic>)? broadcast,
    // True for a local receipt, false after enqueueing in the cloud.
    Future<bool> Function(ChatInput, Future<void> Function())? deliver,
  }) {
    final ChatInput(:chat, :kind, :key, :data, :cols, :rows, :files) = input;
    final client = currentClient()!;
    final user = client.auth.currentUser?.id;
    final owner = (client, user, chat);
    // Send immediately when idle. Only the unsent tail can grow. A line,
    // resize or any other command closes it, even while uploads are pending.
    final previous = _keys[chat];
    final typing = kind == 'keys' && data != null;
    if (typing &&
        previous != null &&
        previous.owner == owner &&
        previous.text.length + data.length <= _keyUnits) {
      previous.text.write(data);
      return previous.sent;
    }
    _keys.remove(chat);
    final keys = typing ? StringBuffer(data) : null;
    final kept = kind == 'line';
    final showStatus =
        kept &&
        submission?.retry != true &&
        before != null &&
        (data?.trim().isNotEmpty == true || files.isNotEmpty);
    bool active() =>
        identical(client, currentClient()) &&
        client.auth.currentUser?.id == user;

    // A visible outbox row already listens to its original upload.
    final previousLine = submission?.retry == true
        ? (_unheard[chat]?[key])
        : null;
    final line = !kept
        ? null
        : previousLine != null && previousLine.owner == owner
        ? previousLine
        : _Outgoing(owner, data ?? '', files, submission?.post.at);
    submission?.stage(_direct[owner]);
    if (line != null) (_unheard[chat] ??= {})[key] = line;
    final notify = showStatus || kept && files.isNotEmpty;
    if (showStatus) {
      (_awaitingTurn[owner] ??= {})[key] = before;
      (_saving[owner] ??= {}).add(key);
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
      if (keys != null && identical(_keys[chat]?.text, keys)) {
        _keys.remove(chat);
      }
      final payload = keys?.toString() ?? data;
      late _Files sentFiles;
      var local = false;
      var accepted = true;
      void defer() {
        if (showStatus) _retireTurn(owner, key);
        submission!.post.deferred = true;
        submission.box.later();
      }

      Future<void> prepareLine() async {
        await ready(chat);
        if (!active()) throw StateError('The account changed.');
        if (prepare == null) line?.uploaded?.value = 0;
        sentFiles = prepare == null
            ? files
            : await prepare(line?.uploaded ?? ChatUpload());
      }

      try {
        if (submission == null) {
          await prepareLine();
        } else if (!await submission.prepare(prepareLine)) {
          defer();
          return;
        }
        if (!active()) throw StateError('The account changed.');
        final command = ChatInput(
          chat: chat,
          kind: kind,
          key: key,
          data: payload,
          cols: cols,
          rows: rows,
          files: sentFiles,
        );
        Future<void> enqueue() async {
          if (!active()) throw StateError('The account changed.');
          if (submission == null) {
            await SupabaseChats(client).enqueue(command);
          } else {
            accepted = await submission.submit(command);
          }
        }

        if (deliver == null) {
          await enqueue();
        } else {
          local = await deliver(command, enqueue);
        }
      } catch (error) {
        if (submission != null && await submission.deferOn(error)) {
          defer();
          return;
        }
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
      if (submission != null && !local) {
        // A dropped local acknowledgement can be recovered by the receipt.
        try {
          await submission.box.remove(submission.post);
        } catch (_) {
          defer();
          return;
        }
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
          line.queued = !local;
          for (final feed in feeds) {
            line.show(feed, key);
          }
        }
      }
      if (!accepted) {
        if (showStatus) _retireTurn(owner, key);
        acknowledge(chat, key);
        for (final feed in openFeeds(chat)) {
          unawaited(feed.readQueued(held: false));
        }
      }
      if (local || !accepted) return;
      if (submission != null && !submission.retry) {
        submission.post.accepted = true;
      }
      broadcast?.call({
        'kind': kind,
        'data': payload,
        'key': key,
        if (sentFiles.isNotEmpty) 'files': sentFiles,
      });
    });
    final sent = notify
        ? saved.whenComplete(() {
            line?.uploaded?.value = null;
            if (showStatus) {
              final saving = _saving[owner]!..remove(key);
              if (saving.isEmpty) _saving.remove(owner);
            }
            _changes.value++;
          })
        : saved;
    _track(chat, sent);
    if (submission?.direct == true) {
      final settled = _direct[owner] = _sends[chat]!;
      unawaited(
        settled.then((_) {
          if (_direct[owner] == settled) _direct.remove(owner);
        }),
      );
    }
    if (keys != null) _keys[chat] = (owner: owner, text: keys, sent: sent);
    if (titleChanged) firstTitleChanged(chat);
    return sent;
  }
}
