import 'package:supabase/supabase.dart';

import '../models/sync_row_wire.dart';
import '../models/task_edit.dart';

/// Shared request framing for the sync RPCs. The caller owns session
/// readiness and decides how to handle unsupported or unconfirmed writes.
class SupabaseSyncRpc {
  final SupabaseClient _client;

  const SupabaseSyncRpc(this._client);

  Future<void> push(List<SyncRowWire> rows) => _client.rpc(
    'sync_push',
    params: {
      'rows': [for (final row in rows) row.toJson()],
    },
  );

  Future<List<Map<String, Object?>>> pushTaskEdits(
    List<Map<String, Object?>> rows, {
    bool withCompletions = false,
  }) async {
    final response = await _client.rpc<List<dynamic>>(
      withCompletions ? 'sync_push_task_changes' : taskEditsRpc,
      params: {'rows': rows},
    );
    return [for (final row in response) (row as Map).cast<String, Object?>()];
  }

  Future<List<Row>> pull<Row extends SyncRowWire>(
    int since,
    int page,
    Row Function(Map<String, Object?>) decode,
  ) async {
    final response = await _client.rpc<List<dynamic>>(
      'sync_pull',
      params: {'since': since, 'page': page},
    );
    return [
      for (final row in response) decode((row as Map).cast<String, Object?>()),
    ];
  }
}
