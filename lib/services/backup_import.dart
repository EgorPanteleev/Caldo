part of 'backup.dart';

/// The supported portion of a portable backup, frozen when it is previewed.
/// Only verified bundle bytes can be copied into another account's data.
class BackupImport {
  final List<TaskList> _groups;
  final List<Task> _tasks;
  final BackupBundle? _bundle;
  final Map<String, BackupPart> _files;
  final String _fingerprint;
  final int skippedFiles;

  int get groups => _groups.length;
  int get tasks => _tasks.length;
  int get files => _files.length;

  BackupImport._(
    this._groups,
    this._tasks,
    this._bundle,
    this._files,
    this._fingerprint,
    this.skippedFiles,
  );

  factory BackupImport._from(Backup backup) {
    final groups = [
      for (final row in backup.tables['lists'] ?? const [])
        TaskList.fromMap(row),
    ];
    final groupIds = groups.map((group) => group.id).toSet();
    if (groups.isEmpty ||
        groupIds.contains(null) ||
        groupIds.length != groups.length ||
        groups.any((g) => g.name.trim().isEmpty)) {
      throw const FormatException('invalid backup groups');
    }
    final tasks = <Task>[];
    final files = <String, BackupPart>{};
    final skipped = <String>{};
    for (final row in backup.tables['tasks'] ?? const []) {
      final original = Task.fromMap(row);
      if (original.id == null ||
          !groupIds.contains(original.listId) ||
          original.title.trim().isEmpty) {
        throw const FormatException('invalid backup task');
      }
      final attachments = <Attachment>[];
      for (final a in original.attachments) {
        final part = backup._bundle?.files[a.file];
        if (part != null &&
            a.storageFolder != null &&
            part.size <= FileSync.largest) {
          files[a.file] = part;
          attachments.add(
            Attachment(
              file: a.file,
              name: a.name,
              mime: a.mime,
              size: part.size,
            ),
          );
        } else {
          skipped.add(a.file);
        }
      }
      tasks.add(
        Task(
          id: original.id,
          listId: original.listId,
          parentId: original.parentId,
          title: original.title,
          notes: original.notes,
          dueAt: original.hasTime ? original.dueAt : null,
          dueDate: original.dueDate,
          hasTime: original.hasTime,
          done: original.done,
          priority: original.priority,
          repeat: original.repeat,
          styleId: original.styleId,
          createdAt: original.createdAt,
          subtasks: original.subtasks,
          attachments: attachments,
          remindBefore: original.remindBefore,
          duration: original.duration,
        ),
      );
    }
    final parents = {for (final t in tasks) t.id!: t.parentId};
    if (parents.length != tasks.length) {
      throw const FormatException('duplicate backup task');
    }
    final checked = <int>{};
    for (final id in parents.keys) {
      final branch = <int>{};
      int? next = id;
      while (next != null && !checked.contains(next)) {
        if (!parents.containsKey(next) || !branch.add(next)) {
          throw const FormatException('invalid backup task parent');
        }
        next = parents[next];
      }
      checked.addAll(branch);
    }

    groups.sort((a, b) => a.id!.compareTo(b.id!));
    tasks.sort((a, b) => a.id!.compareTo(b.id!));
    final paths = files.keys.toList()..sort();
    // Exclude settings, history and the export time from the retry receipt.
    final content = jsonEncode([
      for (final group in groups) group.toMap(),
      for (final task in tasks) task.toMap(),
      for (final path in paths) [path, files[path]!.digest],
    ]);
    final digest = SHA256Digest().process(utf8.encode(content));
    final fingerprint = digest
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return BackupImport._(
      groups,
      tasks,
      backup._bundle,
      files,
      fingerprint,
      skipped.length,
    );
  }

  /// A signed-in, already-owned installation can copy offline. The caller
  /// rechecks the previewed session, and SQLite checks its owner at commit.
  Future<BackupCopyResult> save({
    required AppDatabase db,
    required String owner,
    required bool Function() isCurrent,
    required String? root,
  }) async {
    Directory? staging;
    final copies = <String, String>{};
    try {
      if (!isCurrent() || (await db.backupCopyOwner()) != owner) {
        return BackupCopyResult.wrongAccount;
      }
      if (_files.isNotEmpty) {
        if (root == null) throw const BackupException(BackupProblem.unreadable);
        final home = await Directory(root).create(recursive: true);
        if (FileSystemEntity.typeSync(root, followLinks: false) !=
            FileSystemEntityType.directory) {
          throw FileSystemException('attachment directory changed', root);
        }
        staging = await home.createTemp('.caldo-copy-');
        for (final path in _files.keys) {
          final key = Sealing.uuid();
          final directory = await Directory(p.join(staging.path, key)).create();
          copies[path] = '$key/${p.basename(path)}';
          await _bundle!.stage(
            path,
            File(p.join(directory.path, p.basename(path))),
          );
        }
      }
      return await db.copyBackup(
        owner: owner,
        fingerprint: _fingerprint,
        isCurrent: isCurrent,
        groups: _groups,
        tasks: [
          for (final task in _tasks)
            task.copyWith(
              attachments: [
                for (final a in task.attachments)
                  Attachment(
                    file: copies[a.file]!,
                    name: a.name,
                    mime: a.mime,
                    size: a.size,
                  ),
              ],
            ),
        ],
        publishFiles: () {
          if (root != null &&
              copies.isNotEmpty &&
              FileSystemEntity.typeSync(root, followLinks: false) !=
                  FileSystemEntityType.directory) {
            throw FileSystemException('attachment directory changed', root);
          }
          for (final copy in copies.values) {
            final key = p.dirname(copy);
            final to = p.join(root!, key);
            if (FileSystemEntity.typeSync(to, followLinks: false) !=
                FileSystemEntityType.notFound) {
              throw FileSystemException('attachment already exists', to);
            }
            final staged = File(p.join(staging!.path, copy));
            if (FileSystemEntity.typeSync(staged.path, followLinks: false) !=
                FileSystemEntityType.file) {
              throw FileSystemException(
                'staged attachment changed',
                staged.path,
              );
            }
            staged.parent.renameSync(to);
          }
        },
      );
    } on DatabaseException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    } on FileSystemException {
      throw const BackupException(BackupProblem.unreadable);
    } finally {
      if (staging != null) {
        try {
          for (final copy in copies.values) {
            final file = File(p.join(staging.path, copy));
            if (await file.exists()) await file.delete();
            if (await file.parent.exists()) await file.parent.delete();
          }
          await staging.delete();
        } on FileSystemException {
          // Sweep can collect staged files left behind by a stopped import.
        }
      }
    }
  }
}
