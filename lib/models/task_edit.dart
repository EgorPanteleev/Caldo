/// The field-patch RPC shared by the app and MCP.
const taskEditsRpc = 'sync_push_task_edits';

class TaskEdit {
  final String id;
  final int base;
  final bool deleted;
  final Map<String, Object?> fields;

  const TaskEdit(this.id, this.base, this.fields, {this.deleted = false});

  Map<String, Object?> toWire() => {
    'mutation_id': id,
    'base_revision': base,
    'deleted': deleted,
    'fields': fields,
  };

  static Map<String, Object?> entry(String uuid, Map<String, Object?> edit) => {
    'tbl': 'tasks',
    'uuid': uuid,
    'edit': edit,
  };
}

/// A retry returns the original decision and the row as it stands now.
class TaskEditReceipt<Row> {
  final String id;
  final int revision;
  final bool applied;
  final Row row;

  const TaskEditReceipt(this.id, this.revision, this.applied, this.row);

  factory TaskEditReceipt.fromJson(
    Map<String, Object?> json,
    Row Function(Map<String, Object?>) readRow,
  ) => TaskEditReceipt(
    json['mutation_id'] as String,
    (json['accepted_revision'] as num).toInt(),
    json['applied'] as bool,
    readRow((json['row'] as Map).cast<String, Object?>()),
  );
}

/// A date and the flag that interprets it travel together. Otherwise a
/// concurrent date edit could leave date text sitting in a timed task.
Map<String, Object?> taskFieldPatch(
  Map<String, Object?>? base,
  Map<String, Object?>? next,
) {
  if (next == null) return {};
  final fields = {
    for (final MapEntry(:key, :value) in next.entries)
      if (base == null || !base.containsKey(key) || base[key] != value)
        key: value,
  };
  if (fields.containsKey('has_time') || fields.containsKey('due_at')) {
    fields['has_time'] = next['has_time'];
    fields['due_at'] = next['due_at'];
  }
  return fields;
}
