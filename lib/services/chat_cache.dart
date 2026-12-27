import 'dart:convert';
import 'dart:io';

import 'package:caldo_worker/caldo_chat.dart' show ChatItem, ChatTranscript;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/digests/sha256.dart';
import 'package:sqflite/sqflite.dart';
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

/// A device's place in a conversation, independent of the shared read marker.
/// The offset is measured from the bottom of the floating header.
typedef ChatPlace = ({
  String id,
  int seq,
  double offset,
  Set<String> open,
  Set<String> openRuns,
  Set<String> shutRuns,
});

/// Device-only copies of opened conversations, outside task backups. Only
/// decode the page being read, even after scrolling through a long chat.
class ChatHistoryCache {
  ChatHistoryCache({Future<String?>? root}) : _root = root;

  static ChatHistoryCache _instance = ChatHistoryCache();
  static ChatHistoryCache get instance => _instance;
  static void enable() => _instance = ChatHistoryCache(root: chatCacheRoot());

  final Future<String?>? _root;
  bool get enabled => _root != null;
  Future<Database?>? _database;
  Future<void> _writes = Future.value();

  Future<Database?> _open() async {
    final path = await _root;
    if (path == null) return null;
    final dir = Directory(p.join(path, 'chat-history-v1'));
    await dir.create(recursive: true);
    final imported = <File>[];
    final db = await openDatabase(
      p.join(dir.path, 'history.db'),
      version: 1,
      onOpen: (db) => db.execute("""CREATE TABLE IF NOT EXISTS places (
        owner TEXT, chat TEXT, data TEXT, PRIMARY KEY(owner, chat))"""),
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE chats (
          owner TEXT, chat TEXT, data TEXT, PRIMARY KEY(owner, chat))''');
        await db.execute('''CREATE TABLE items (
          owner TEXT, chat TEXT, id TEXT, seq INTEGER, data TEXT,
          PRIMARY KEY(owner, chat, id))''');
        await db.execute('CREATE INDEX by_seq ON items(owner, chat, seq, id)');
        // Preserve snapshots a reader already has when upgrading offline.
        final legacy = RegExp(r'^([\w-]{43}=)_([\w-]{43}=)\.(chat|items)$');
        await for (final entry in dir.list(followLinks: false)) {
          if (entry is! File) continue;
          final match = legacy.firstMatch(p.basename(entry.path));
          if (match == null) continue;
          final owner = match[1]!, chat = match[2]!;
          try {
            final data = jsonDecode(await entry.readAsString());
            final batch = db.batch();
            if (match[3] == 'chat') {
              batch.insert('chats', {
                'owner': owner,
                'chat': chat,
                'data': jsonEncode(data as Map),
              });
            } else {
              for (final row in data as List) {
                _insert(batch, owner, chat, ChatItem.fromJson(row as Map));
              }
            }
            await batch.commit(noResult: true);
            imported.add(entry);
          } on FormatException {
            continue;
          } on TypeError {
            continue;
          } on FileSystemException {
            continue;
          }
        }
      },
    );
    for (final file in imported) {
      try {
        await file.delete();
      } on FileSystemException {
        // Already imported.
      }
    }
    return db;
  }

  Future<void> close() async {
    await _writes;
    await (await _database)?.close();
    _database = null;
  }

  Future<T> _run<T>(T fallback, Future<T> Function(Database) operation) async {
    try {
      final db = await (_database ??= _open());
      if (db != null) return await operation(db);
    } on DatabaseException {
      // An unavailable or full cache must not interrupt a conversation.
    } on FileSystemException {
      // The OS may have purged the cache.
    }
    return fallback;
  }

  Future<void> _write(Future<void> Function(Database) operation) =>
      _writes = _writes.then((_) => _run<void>(null, operation));

  Future<List<Map<String, dynamic>>> readChats(String owner) async {
    await _writes;
    return _run(<Map<String, dynamic>>[], (db) async {
      final rows = await db.query(
        'chats',
        columns: ['data'],
        where: 'owner = ?',
        whereArgs: [owner],
      );
      return _decode(rows.map((row) => row['data']), (row) => row);
    });
  }

  Future<ChatPlace?> readPlace(String owner, String chat) async {
    await _writes;
    return _run<ChatPlace?>(null, (db) async {
      final rows = await db.query(
        'places',
        columns: ['data'],
        where: 'owner = ? AND chat = ?',
        whereArgs: [
          owner,
          chatCacheKey([chat]),
        ],
      );
      return _decode<ChatPlace>(
        rows.map((row) => row['data']),
        (data) => (
          id: data['id'] as String,
          seq: data['seq'] as int,
          offset: (data['offset'] as num).toDouble(),
          open: Set<String>.from(data['open'] as List),
          openRuns: Set<String>.from(data['openRuns'] as List),
          shutRuns: Set<String>.from(data['shutRuns'] as List),
        ),
      ).firstOrNull;
    });
  }

  Future<void> rememberPlace(String owner, String chat, ChatPlace? place) =>
      _write((db) async {
        final key = chatCacheKey([chat]);
        if (place == null) {
          await db.delete(
            'places',
            where: 'owner = ? AND chat = ?',
            whereArgs: [owner, key],
          );
          return;
        }
        await db.insert('places', {
          'owner': owner,
          'chat': key,
          'data': jsonEncode({
            'id': place.id,
            'seq': place.seq,
            'offset': place.offset,
            'open': place.open.toList(),
            'openRuns': place.openRuns.toList(),
            'shutRuns': place.shutRuns.toList(),
          }),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });

  Future<List<ChatItem>> readItems(
    String owner,
    String chat, {
    ChatItem? before,
    int? from,
    int limit = 50,
  }) async {
    await _writes;
    return _run(<ChatItem>[], (db) async {
      final rows = await db.query(
        'items',
        columns: ['data'],
        where: [
          'owner = ?',
          'chat = ?',
          if (from != null) 'seq >= ?',
          if (before != null) 'seq <= ? AND (seq < ? OR id < ?)',
        ].join(' AND '),
        whereArgs: [
          owner,
          chatCacheKey([chat]),
          ?from,
          if (before != null) ...[before.seq, before.seq, before.id],
        ],
        orderBy: from == null ? 'seq DESC, id DESC' : 'seq, id',
        limit: limit,
      );
      // A single tool result can outweigh the whole page of text. Keep
      // large JSON parses off the UI isolate during navigation and scroll.
      final data = [
        for (final row in from == null ? rows.reversed : rows) row['data'],
      ];
      final size = data.whereType<String>().fold<int>(
        0,
        (n, s) => n + s.length,
      );
      if (size >= 64 * 1024) return compute(_decodeItems, data);
      return _decodeItems(data);
    });
  }

  static List<ChatItem> _decodeItems(List<Object?> data) =>
      _decode(data, ChatItem.fromJson);

  static List<T> _decode<T>(
    Iterable<Object?> rows,
    T Function(Map<String, dynamic>) read,
  ) {
    final result = <T>[];
    for (final row in rows) {
      try {
        result.add(read(jsonDecode(row as String) as Map<String, dynamic>));
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return result;
  }

  Future<void> rememberChat(
    String owner,
    String chat,
    Map<String, dynamic> row,
  ) {
    final data = jsonEncode({...row}..remove('project'));
    return _write((db) async {
      await db.insert('chats', {
        'owner': owner,
        'chat': chatCacheKey([chat]),
        'data': data,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  /// Replace only the interval covered by a server page. Live updates
  /// upsert individual IDs without erasing any of the scrollback.
  Future<void> rememberItems(
    String owner,
    String chat,
    List<ChatItem> items, {
    ({int? from, int? before})? page,
  }) => _write((db) async {
    final key = chatCacheKey([chat]);
    final batch = db.batch();
    if (page != null) {
      batch.delete(
        'items',
        where: [
          'owner = ?',
          'chat = ?',
          if (page.from != null) 'seq >= ?',
          if (page.before != null) 'seq < ?',
        ].join(' AND '),
        whereArgs: [owner, key, ?page.from, ?page.before],
      );
    }
    for (final item in items) {
      _insert(batch, owner, key, item);
    }
    await batch.commit(noResult: true);
  });

  static void _insert(Batch batch, String owner, String chat, ChatItem item) {
    if (ChatTranscript.pending(item)) return;
    batch.insert('items', {
      'owner': owner,
      'chat': chat,
      'id': item.id,
      'seq': item.seq,
      'data': jsonEncode({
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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> forget(String owner, String chat) => _write((db) async {
    final batch = db.batch();
    final args = [
      owner,
      chatCacheKey([chat]),
    ];
    for (final table in ['chats', 'items', 'places']) {
      batch.delete(table, where: 'owner = ? AND chat = ?', whereArgs: args);
    }
    await batch.commit(noResult: true);
  });
}
