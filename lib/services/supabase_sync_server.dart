import 'package:supabase/supabase.dart';

import '../db/sync_store.dart';
import 'package:caldo_worker/models/task_edit.dart';
import 'attachment_storage.dart';
import 'attachment_transfer.dart';
import 'package:caldo_worker/services/supabase_sync_rpc.dart';
import 'sync.dart';

/// The app's Supabase adapter. Account supplies the ready check and owns
/// the client for the lifetime of the bound sync session.
class SupabaseSyncServer extends SyncServer {
  final SupabaseClient _client;
  final SupabaseSyncRpc _rpc;
  @override
  final String address;
  final Future<void> Function() _ready;

  SupabaseSyncServer(this._client, this.address, this._ready)
    : _rpc = SupabaseSyncRpc(_client);

  @override
  String? get account => _client.auth.currentUser?.id;

  @override
  Future<void> ready() => _ready();

  @override
  Future<void> push(List<SyncRow> rows) => _rpc.push(rows);

  @override
  Future<List<TaskReceipt>?> pushTaskEdits(
    List<SyncRow> rows,
    Map<String, TaskMutation> edits,
  ) async {
    try {
      final result = await _rpc.pushTaskEdits(
        [
          for (final row in rows)
            if ((row.table == 'tasks' ? edits[row.uuid] : null)
                case final TaskMutation edit)
              TaskEdit.entry(row.uuid, edit.toWire())
            else
              row.toJson(),
        ],
        withCompletions: edits.values.any((edit) => edit.requiresCompletionRpc),
      );
      return result.map(TaskReceipt.fromJson).toList();
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  }

  @override
  FileStore? get files {
    final owner = account;
    return owner == null
        ? null
        : AttachmentStorage(_client.storage.from('attachments'), owner);
  }

  @override
  Future<int?> pullHead() async {
    final owner = account;
    if (owner == null) return null;
    final row = await _client
        .from('sync_rows')
        .select('seq')
        .eq('user_id', owner)
        .order('seq', ascending: false)
        .limit(1)
        .maybeSingle();
    return row?['seq'] as int? ?? 0;
  }

  @override
  Future<List<SyncRow>> pull(int since, int page) =>
      _rpc.pull(since, page, SyncRow.fromJson);
}
