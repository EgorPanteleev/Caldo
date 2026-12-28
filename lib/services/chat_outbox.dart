import 'dart:async';
import 'dart:convert';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:caldo_worker/models/task.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import '../db/database.dart';
import 'chat_cache.dart';
import 'chat_policy.dart';
import 'chat_uploads.dart';

bool temporaryChatError(Object error) =>
    chatConnectionLost(error) ||
    error is AuthRetryableFetchException ||
    error is PostgrestException &&
        const {'408', '429', '500', '502', '503', '504'}.contains(error.code) ||
    error is ChatUploadFailure && error.temporary;

/// An empty key is reserved for a chat created in the waiting state.
/// Only ordinary conversation lines may follow it, never worker controls.
class ChatPost {
  ChatPost(this.chat, this.key, this._message, this.files, this.at);

  ChatPost.waiting(Map<String, Object?> made, this.policy, this.options)
    : chat = made['id'] as String,
      key = '',
      files = const [],
      at = DateTime.now(),
      _message = jsonEncode(
        policy == null ? made : {'made': made, 'policy': policy},
      );

  final String chat;
  final String key;
  String _message;
  String get message => _message;
  ChatPolicy? policy;
  Future<ChatOptions>? options;

  /// Keep checks outside the fields sent to Postgres. Older outbox rows
  /// contain only the fields and are already ready for publication.
  Map<String, dynamic> restoreOpening() {
    final row = jsonDecode(message) as Map<String, dynamic>;
    if (row case {
      'made': final Map<String, dynamic> made,
      'policy': final Map saved,
    }) {
      policy = ChatPolicy.fromJson(saved);
      return made;
    }
    return row;
  }

  final List<Attachment> files;
  final DateTime at;
  bool get opening => key.isEmpty;
  bool deferred = false;
  bool accepted = false;

  factory ChatPost.fromRow(Map<String, Object?> row) => ChatPost(
    row['chat'] as String,
    row['key'] as String,
    row['message'] as String,
    [
      for (final file in jsonDecode(row['files'] as String) as List)
        Attachment.fromJson(file)!,
    ],
    DateTime.fromMicrosecondsSinceEpoch(row['at'] as int),
  );
}

/// A live socket can decline a line before writing it. Keep that path
/// outside the outbox until it falls back to the cloud. An uncertain
/// socket write must never become an automatic retry.
class ChatSubmission {
  ChatSubmission(
    this.box,
    this.post, {
    required this.retry,
    required this.direct,
  });

  final ChatOutbox box;
  final ChatPost post;
  final bool retry;
  final bool direct;
  Future<void>? _saving;

  void stage(Future<void>? directBefore) {
    if (!retry && !direct) {
      // If the previous socket send falls back, it must take the earlier
      // SQLite position. Otherwise save immediately, even behind an upload.
      _saving = directBefore == null
          ? box.save(post)
          : directBefore.then((_) => box.save(post));
      // The queue awaits this after earlier sends finish.
      _saving!.ignore();
    }
  }

  /// Called after earlier sends settle. Only a fresh attachment without an
  /// outbox backlog can start uploading alongside its local write.
  Future<bool> prepare(Future<void> Function() prepareLine) async {
    final saving = _saving;
    if (saving != null &&
        post.files.isNotEmpty &&
        box.active &&
        !box.has(post.chat)) {
      // Wait for both on failure too. Cancellation needs the saved row to
      // withdraw, and a failed save must leave the picks available to readers.
      await Future.wait([saving, prepareLine()]);
      return box.first(post.chat) == post;
    }
    await saving;
    if (!direct || box.has(post.chat)) {
      if (direct) await box.save(post);
      if (box.first(post.chat) != post) return false;
    }
    await prepareLine();
    return true;
  }

  Future<bool> submit(ChatInput command) async {
    if (direct && !box.contains(post)) await box.save(post);
    return box.submit(command);
  }

  Future<bool> deferOn(Object error) async {
    if (!box.contains(post)) return false;
    if (box.active && !temporaryChatError(error)) {
      await box.remove(post);
      return false;
    }
    box.offline = true;
    return true;
  }
}

/// One foreground account's ordered sends. A new session reads the same
/// rows from disk only if both server and user match.
class ChatOutbox {
  ChatOutbox(this.client, this.currentClient, this.retry, this.changed)
    : owner = chatCacheOwner(client)!,
      user = client.auth.currentUser!.id;

  final SupabaseClient client;
  final String owner;
  final String user;
  final SupabaseClient? Function() currentClient;
  final Future<void> Function(ChatPost) retry;
  final VoidCallback changed;
  final _pending = <String, Map<String, ChatPost>>{};
  final _retrying = <String>{};
  Timer? _timer;
  bool _closed = false;
  bool offline = false;
  bool get active =>
      !_closed &&
      identical(client, currentClient()) &&
      user == client.auth.currentUser?.id;
  bool contains(ChatPost post) => _pending[post.chat]?[post.key] == post;
  bool waiting(String chat) {
    final head = first(chat);
    return head != null && (head.opening || head.deferred);
  }

  bool has(String chat) => _pending.containsKey(chat);
  ChatPost? first(String chat) => _pending[chat]?.values.firstOrNull;
  Iterable<ChatPost> get posts => _pending.values.expand((e) => e.values);

  void close() {
    _closed = true;
    _timer?.cancel();
  }

  Future<List<Map<String, dynamic>>> restore() async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query(
      'chat_outbox',
      where: 'owner = ?',
      whereArgs: [owner],
      orderBy: 'rowid',
    );
    final workers = await db.query(
      'chat_workers',
      where: 'owner = ?',
      whereArgs: [owner],
    );
    for (final row in rows) {
      final post = ChatPost.fromRow(row)..deferred = true;
      (_pending[post.chat] ??= {})[post.key] = post;
    }
    return workers.isEmpty
        ? []
        : (jsonDecode(workers.single['workers'] as String) as List)
              .cast<Map<String, dynamic>>();
  }

  Future<void> rememberWorkers(List<Map<String, dynamic>> workers) async {
    final db = await AppDatabase.instance.database;
    await db.rawInsert('INSERT OR REPLACE INTO chat_workers VALUES (?, ?)', [
      owner,
      jsonEncode([
        for (final worker in workers)
          {
            for (final key in ['id', 'name', 'agents', 'seen_at'])
              key: worker[key],
          },
      ]),
    ]);
  }

  Future<void> save(ChatPost post) async {
    final db = await AppDatabase.instance.database;
    if (!active) throw StateError('The account changed.');
    await db.insert('chat_outbox', {
      'owner': owner,
      'chat': post.chat,
      'key': post.key,
      'at': post.at.microsecondsSinceEpoch,
      'message': post.message,
      'files': jsonEncode(post.files),
    });
    (_pending[post.chat] ??= {})[post.key] = post;
  }

  /// Freeze the exact insert before trying it. Recomputing a role opening
  /// after a lost reply would conflict with the already accepted chat.
  Future<bool> resolve(ChatPost post, Map<String, Object?> made) async {
    final db = await AppDatabase.instance.database;
    if (!active || first(post.chat) != post || !post.opening) return false;
    final message = jsonEncode(made);
    final count = await db.update(
      'chat_outbox',
      {'message': message},
      where: 'owner = ? AND chat = ? AND key = ?',
      whereArgs: [owner, post.chat, post.key],
    );
    if (!active || first(post.chat) != post || count != 1) return false;
    post._message = message;
    post.policy = null;
    return true;
  }

  Future<void> remove(ChatPost post) async {
    final db = await AppDatabase.instance.database;
    await db.delete(
      'chat_outbox',
      where: 'owner = ? AND chat = ? AND key = ?',
      whereArgs: [owner, post.chat, post.key],
    );
    final lines = _pending[post.chat];
    lines?.remove(post.key);
    if (lines?.isEmpty == true) _pending.remove(post.chat);
  }

  Future<void> forget(String chat) async {
    _pending.remove(chat);
    final db = await AppDatabase.instance.database;
    await db.delete(
      'chat_outbox',
      where: 'owner = ? AND chat = ?',
      whereArgs: [owner, chat],
    );
  }

  /// A lost reply can mean the worker already consumed the line. Never
  /// fall back to an unguarded insert or a local socket for a retry.
  Future<bool> submit(ChatInput input) async {
    if (!active) throw StateError('The account changed.');
    final accepted = await client.rpc<bool>(
      'send_chat_line',
      params: {
        'p_chat': input.chat,
        'p_key': input.key,
        'p_text': input.data,
        'p_files': input.files.isEmpty ? null : input.files,
      },
    );
    offline = false;
    return accepted;
  }

  void later() {
    if (!active || _pending.isEmpty) return;
    _timer ??= Timer(const Duration(seconds: 8), () {
      _timer = null;
      flush();
    });
  }

  void flush() {
    if (!active) return;
    for (final chat in _pending.keys.toList()) {
      if (_retrying.add(chat)) unawaited(_drain(chat));
    }
  }

  Future<void> _drain(String chat) async {
    try {
      while (active && has(chat)) {
        final post = first(chat)!;
        await retry(post);
        if (first(chat) == post) break;
      }
    } catch (error) {
      debugPrint('Chat outbox: ${error.runtimeType}');
    } finally {
      _retrying.remove(chat);
      if (active) {
        changed();
        later();
      }
    }
  }
}
