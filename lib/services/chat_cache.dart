import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo_worker/caldo_chat.dart' show ChatItem, ChatTranscript;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/digests/sha256.dart';
import 'package:supabase/supabase.dart';

import '../utils/platform.dart';
import 'desktop.dart';

Future<String?> chatCacheRoot() async {
  try {
    return onDesktop
        ? Desktop.cache
        : await const MethodChannel(
            'caldo/backup',
          ).invokeMethod<String>('cache');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

String chatCacheKey(List<String> parts) =>
    base64UrlEncode(SHA256Digest().process(utf8.encode(jsonEncode(parts))));

String? chatCacheOwner(SupabaseClient? client) {
  final user = client?.auth.currentUser?.id;
  return user == null ? null : chatCacheKey([client!.storage.url, user]);
}

/// Disposable copies of opened conversations, outside backups. List rows
/// are separate files so opening Agents never has to decode the transcripts.
class ChatHistoryCache {
  ChatHistoryCache({Future<String?>? root})
    : _directory = root?.then(
        (path) =>
            path == null ? null : Directory(p.join(path, 'chat-history-v1')),
      );

  static ChatHistoryCache _instance = ChatHistoryCache();
  static ChatHistoryCache get instance => _instance;
  static void enable() => _instance = ChatHistoryCache(root: chatCacheRoot());

  static const _historyBytes = 512 * 1024;
  static const _rowBytes = 64 * 1024;
  static const _entries = 48;
  final Future<Directory?>? _directory;
  Future<void> _writes = Future.value();
  bool get enabled => _directory != null;

  String _name(String owner, String chat) => '${owner}_${chatCacheKey([chat])}';

  Future<List<Map<String, dynamic>>> readChats(String owner) async {
    await _writes;
    final dir = await _directory;
    final rows = <Map<String, dynamic>>[];
    if (dir == null) return rows;
    try {
      await for (final entry in dir.list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (entry is! File ||
            !name.startsWith('${owner}_') ||
            !name.endsWith('.chat')) {
          continue;
        }
        final row = await _read(entry, _rowBytes);
        if (row is Map<String, dynamic>) rows.add(row);
      }
    } on FileSystemException {
      // The cache directory may not exist yet or may have been cleared.
    }
    return rows;
  }

  Future<List<ChatItem>> readItems(String owner, String chat) async {
    await _writes;
    final dir = await _directory;
    if (dir == null) return [];
    final rows = await _read(
      File(p.join(dir.path, '${_name(owner, chat)}.items')),
      _historyBytes,
    );
    if (rows is! List) return [];
    try {
      return [
        for (final row in rows)
          if (ChatItem.fromJson(row as Map) case final item
              when !ChatTranscript.pending(item))
            item,
      ];
    } on TypeError {
      return [];
    }
  }

  Future<Object?> _read(File file, int limit) async {
    try {
      final source = await file.open();
      try {
        final bytes = await source.read(limit + 1);
        return bytes.length > limit ? null : jsonDecode(utf8.decode(bytes));
      } finally {
        await source.close();
      }
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> rememberChat(
    String owner,
    String chat,
    Map<String, dynamic> row,
  ) {
    final bytes = utf8.encode(jsonEncode({...row}..remove('project')));
    if (bytes.length > _rowBytes) return Future.value();
    return _write('${_name(owner, chat)}.chat', bytes);
  }

  Future<void> rememberItems(String owner, String chat, List<ChatItem> items) {
    final rows = <Uint8List>[];
    var remaining = _historyBytes - 2;
    for (final item in items.reversed) {
      if (ChatTranscript.pending(item)) continue;
      final row = utf8.encode(
        jsonEncode({
          'id': item.id,
          'seq': item.seq,
          'kind': item.kind,
          'body': item.body,
          'at': item.at?.toUtc().toIso8601String(),
          if (item.reaction case final reaction?) ...{
            'reaction': reaction.emoji,
            'reaction_version': reaction.version,
          },
        }),
      );
      if (row.length + 1 > remaining) continue;
      remaining -= row.length + 1;
      rows.add(row);
    }
    final bytes = BytesBuilder(copy: false)..addByte(91); // [
    for (final (i, row) in rows.reversed.indexed) {
      if (i > 0) bytes.addByte(44); // ,
      bytes.add(row);
    }
    bytes.addByte(93); // ]
    return _write('${_name(owner, chat)}.items', bytes.takeBytes());
  }

  Future<void> forget(String owner, String chat) => _queue((dir) async {
    final name = _name(owner, chat);
    for (final extension in ['chat', 'items']) {
      final file = File(p.join(dir.path, '$name.$extension'));
      if (await file.exists()) await file.delete();
    }
  });

  Future<void> _write(String name, Uint8List bytes) => _queue((dir) async {
    await dir.create(recursive: true);
    final partial = File(p.join(dir.path, '$name.part'));
    try {
      await partial.writeAsBytes(bytes);
      await partial.rename(p.join(dir.path, name));
    } finally {
      if (await partial.exists()) await partial.delete();
    }
    await _trim(dir, p.extension(name));
  });

  Future<void> _queue(Future<void> Function(Directory) operation) {
    if (!enabled) return Future.value();
    return _writes = _writes.then((_) async {
      try {
        final dir = await _directory;
        if (dir != null) await operation(dir);
      } on FileSystemException {
        // A full or purged cache cannot interrupt the conversation.
      }
    });
  }

  Future<void> _trim(Directory dir, String extension) async {
    final files = <(File, DateTime)>[];
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is File && p.extension(entry.path) == extension) {
        files.add((entry, (await entry.stat()).modified));
      }
    }
    if (files.length <= _entries) return;
    files.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (file, _) in files.skip(_entries)) {
      await file.delete();
    }
  }
}
