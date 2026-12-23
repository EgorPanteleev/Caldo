import 'dart:convert';

import 'package:pointycastle/digests/sha256.dart';

import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import 'backup_bundle.dart';
import 'backup_manifest.dart';

/// The portable rows and bundle paths accepted by Copy from backup.
class BackupImportPlan {
  final List<TaskList> groups;
  final List<Task> tasks;
  final List<String> paths;
  final String fingerprint;
  final int skippedFiles;

  const BackupImportPlan._({
    required this.groups,
    required this.tasks,
    required this.paths,
    required this.fingerprint,
    required this.skippedFiles,
  });

  factory BackupImportPlan.fromManifest(
    BackupManifest manifest,
    Map<String, BackupPart> bundledFiles, {
    required int fileLimit,
  }) {
    final groups = [
      for (final row in manifest.tables['lists'] ?? const [])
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
    for (final row in manifest.tables['tasks'] ?? const []) {
      final original = Task.fromMap(row);
      if (original.id == null ||
          !groupIds.contains(original.listId) ||
          original.title.trim().isEmpty) {
        throw const FormatException('invalid backup task');
      }
      final attachments = <Attachment>[];
      for (final a in original.attachments) {
        final part = bundledFiles[a.file];
        if (part != null && a.storageFolder != null && part.size <= fileLimit) {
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
    return BackupImportPlan._(
      groups: List.unmodifiable(groups),
      tasks: List.unmodifiable(tasks),
      paths: List.unmodifiable(files.keys),
      fingerprint: fingerprint,
      skippedFiles: skipped.length,
    );
  }
}
