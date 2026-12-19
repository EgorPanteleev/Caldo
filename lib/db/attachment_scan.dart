part of 'database.dart';

typedef AttachmentPosition = ({int task, int offset});
typedef AttachmentLookup = ({String key, int offset});

/// An account's current inventory pass. The ceiling keeps a pass finite
/// while tasks are being added, and the scan ID invalidates a paused pass
/// when a backup replaces the tasks.
typedef AttachmentWindow = ({
  int id,
  int ceiling,
  AttachmentPosition from,
  AttachmentLookup? lookup,
});

typedef AttachmentTask = ({
  int id,
  String uuid,
  bool dirty,
  List<Object?> items,
});

class AttachmentScan {
  const AttachmentScan(this.db);

  final AppDatabase db;
  static const _table = 'attachment_scan';
  static const _hasFiles = "attachments <> '[]'";
  static const _owner = '(SELECT account FROM sync_state)';

  static Future<bool> _exists(DatabaseExecutor db) async => (await db.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [_table],
  )).isNotEmpty;

  static Future<void> _reset(DatabaseExecutor db) async {
    if (await _exists(db)) await db.delete(_table);
  }

  /// Local bookkeeping, installed on demand like the backup settings
  /// journal. It does not change the portable schema or consume a version.
  static Future<void> _prepare(DatabaseExecutor db) async {
    if (await _exists(db)) {
      final columns = await db.rawQuery('PRAGMA table_info($_table)');
      if (!columns.any((column) => column['name'] == 'lookup_key')) {
        await db.execute('ALTER TABLE $_table ADD COLUMN lookup_key TEXT');
        await db.execute(
          'ALTER TABLE $_table ADD COLUMN lookup_offset INTEGER',
        );
      }
      return;
    }
    await db.execute('''
      CREATE TABLE $_table (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        account TEXT NOT NULL UNIQUE,
        ceiling INTEGER NOT NULL,
        task INTEGER NOT NULL DEFAULT 0,
        position INTEGER NOT NULL DEFAULT 0,
        lookup_key TEXT,
        lookup_offset INTEGER,
        restart INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_tasks_attachment_scan ON tasks (id) WHERE $_hasFiles',
    );
    for (final (name, action, condition) in [
      ('insert', 'INSERT', ''),
      (
        'edit',
        'UPDATE OF attachments, dirty',
        'AND (old.attachments IS NOT new.attachments OR old.dirty > new.dirty)',
      ),
    ]) {
      await db.execute('''
        CREATE TRIGGER attachment_scan_$name AFTER $action ON tasks
          WHEN new.$_hasFiles $condition
        BEGIN
          UPDATE $_table SET restart = 1 WHERE account = $_owner;
        END
      ''');
    }
  }

  Future<AttachmentWindow?> start(String account) async {
    final database = await db.database;
    return database.transaction((txn) async {
      final owner = (await txn.query(
        'sync_state',
        columns: ['account'],
      )).single;
      if (owner['account'] != account) return null;
      await _prepare(txn);
      final saved = (await txn.query(
        _table,
        where: 'account = ?',
        whereArgs: [account],
      )).firstOrNull;
      if (saved != null) {
        return (
          id: saved['id'] as int,
          ceiling: saved['ceiling'] as int,
          from: (task: saved['task'] as int, offset: saved['position'] as int),
          lookup: switch ((saved['lookup_key'], saved['lookup_offset'])) {
            (final String key, final int offset) => (key: key, offset: offset),
            _ => null,
          },
        );
      }
      final last = (await txn.query(
        'tasks',
        columns: ['id'],
        where: _hasFiles,
        orderBy: 'id DESC',
        limit: 1,
      )).firstOrNull;
      if (last == null) return null;
      final ceiling = last['id'] as int;
      final id = await txn.insert(_table, {
        'account': account,
        'ceiling': ceiling,
      });
      return (
        id: id,
        ceiling: ceiling,
        from: (task: 0, offset: 0),
        lookup: null,
      );
    });
  }

  Future<AttachmentTask?> next(AttachmentWindow window, int from) async {
    final database = await db.database;
    final row = (await database.query(
      'tasks',
      columns: ['id', 'uuid', 'attachments', 'dirty'],
      where:
          'tasks.id >= ? AND tasks.id <= ? AND $_hasFiles '
          'AND EXISTS (SELECT 1 FROM $_table WHERE id = ? AND account = $_owner)',
      whereArgs: [from, window.ceiling, window.id],
      orderBy: 'id',
      limit: 1,
    )).firstOrNull;
    if (row == null) return null;
    return (
      id: row['id'] as int,
      // Valid tasks have a UUID. An old invalid row can still be skipped
      // or inspected without giving it another task's identity.
      uuid: row['uuid'] as String? ?? '',
      dirty: row['dirty'] == 1,
      items: _items(row['attachments']),
    );
  }

  static List<Object?> _items(Object? packed) {
    if (packed is! String) return const [];
    try {
      final value = jsonDecode(packed);
      return value is List ? value.cast<Object?>() : const [];
    } on FormatException {
      return const [];
    }
  }

  Future<bool> advance(int scan, AttachmentPosition next) =>
      _savePosition(scan, next);

  Future<bool> saveLookup(
    int scan,
    AttachmentPosition position,
    String key,
    int offset,
  ) => _savePosition(scan, position, lookup: (key: key, offset: offset));

  Future<bool> _savePosition(
    int scan,
    AttachmentPosition next, {
    AttachmentLookup? lookup,
  }) async {
    final database = await db.database;
    return (await database.update(
          _table,
          {
            'task': next.task,
            'position': next.offset,
            'lookup_key': lookup?.key,
            'lookup_offset': lookup?.offset,
          },
          where: 'id = ? AND account = $_owner',
          whereArgs: [scan],
        )) !=
        0;
  }

  Future<bool> finish(int scan) async {
    final database = await db.database;
    return database.transaction((txn) async {
      final row = await _active(txn, scan);
      if (row == null) return false;
      await txn.delete(_table, where: 'id = ?', whereArgs: [scan]);
      return row['restart'] == 1;
    });
  }

  static Future<Map<String, Object?>?> _active(
    Transaction txn,
    int scan,
  ) async => (await txn.query(
    _table,
    columns: ['restart'],
    where: 'id = ? AND account = $_owner',
    whereArgs: [scan],
  )).firstOrNull;

  /// Publication shares the SQLite transaction used by restore and sweep.
  /// A completed transfer can publish only while its exact reference lives.
  Future<bool> withReference(
    int scan,
    AttachmentTask task,
    String path,
    bool Function() use, {
    bool requireClean = false,
  }) async {
    final database = await db.database;
    return database.transaction((txn) async {
      if (await _active(txn, scan) == null) return false;
      final row = (await txn.query(
        'tasks',
        columns: ['attachments'],
        where: 'id = ? AND uuid = ?${requireClean ? ' AND dirty = 0' : ''}',
        whereArgs: [task.id, task.uuid],
      )).firstOrNull;
      final stillNamed = _items(
        row?['attachments'],
      ).any((item) => Attachment.fromJson(item)?.file == path);
      return stillNamed && use();
    });
  }
}
