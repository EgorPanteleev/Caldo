import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import '../db/database.dart';
import '../db/task_dispatch.dart';
import 'sync.dart';

typedef TaskDispatchScope = ({
  SupabaseClient client,
  SyncServer server,
  String owner,
});

class TaskDispatchRefused implements Exception {
  final String reason;

  const TaskDispatchRefused(this.reason);
}

/// Send only after the account's task rows have reached the server. An
/// interrupted reply leaves the immutable request to be retried by its id.
class TaskDispatchDelivery {
  final AppDatabase db;

  final SupabaseClient? Function()? client;
  final Sync? sync;
  final requests = <String, TaskDispatch>{};
  bool _watching = false;
  bool _reading = false;

  TaskDispatchDelivery(this.db, {this.client, this.sync});

  TaskDispatchScope? get scope {
    final active = client?.call();
    final server = sync?.server;
    final user = active?.auth.currentUser?.id;
    if (active == null ||
        server == null ||
        user == null ||
        server.account != user) {
      return null;
    }
    return (client: active, server: server, owner: server.keyFor(user));
  }

  /// The accepted foreground engine owns the outbox for its lifetime.
  void watch(Listenable accountChanges, VoidCallback restore) {
    if (_watching) return;
    _watching = true;
    accountChanges.addListener(restore);
    Timer.periodic(const Duration(seconds: 20), (_) => restore());
    restore();
  }

  Future<void> restore({
    required void Function(List<String>) retire,
    required void Function(TaskDispatch) show,
  }) async {
    if (_reading) return;
    _reading = true;
    try {
      final opening = scope;
      final stale = [
        for (final request in requests.values)
          if (request.owner != opening?.owner) request.id,
      ];
      for (final id in stale) {
        requests.remove(id);
      }
      if (stale.isNotEmpty) retire(stale);
      if (opening == null) return;
      final pending = await db.taskDispatches(opening.owner);
      if (opening != scope) return;
      for (final request in pending) {
        requests[request.id] = request;
        show(request);
      }
    } catch (error) {
      debugPrint('Task dispatch outbox: $error');
    } finally {
      _reading = false;
    }
  }

  Future<Map<String, dynamic>?> deliver(
    TaskDispatch original,
    TaskDispatchScope opening,
  ) => send(
    original,
    sync: () async {
      final engine = sync!;
      await engine.run();
      if (opening != scope || !engine.reachedServer) {
        throw engine.error.value ?? StateError('Task sync was interrupted.');
      }
      // A server can be reachable while the selected task is still waiting
      // in the bounded outbox. Leave the dispatch queued for the next retry.
      if (engine.hasMore) throw StateError('Task sync is still in progress.');
    },
    publish: (request) async {
      if (opening != scope) {
        throw StateError('The account changed before task dispatch.');
      }
      try {
        final result = await opening.client.rpc(
          'dispatch_task_chat',
          params: {
            'p_chat': Map.of(request.chat)..remove('project'),
            'p_label': request.label,
            'p_completed_at': request.completedAt,
            'p_tick_mark': request.tickMark,
            'p_reopen_mark': request.reopenMark,
            'p_cancel': request.cancelled,
            'p_remove': request.removeChat,
          },
        );
        return (result as Map?)?.cast<String, dynamic>();
      } on PostgrestException catch (error) {
        if (error.code != '22023' || request.cancelled) rethrow;
        throw TaskDispatchRefused(error.message);
      }
    },
  );

  void refreshSync(TaskDispatchScope opening) {
    if (identical(opening.server, sync?.server)) sync?.soon();
  }

  Future<Map<String, dynamic>?> send(
    TaskDispatch original, {
    required Future<void> Function() sync,
    required Future<Map<String, dynamic>?> Function(TaskDispatch) publish,
  }) async {
    var request = await _current(original);
    if (request == null) return null;
    if (!request.cancelled) await sync();
    request = await _current(original);
    if (request == null) return null;
    final row = await publish(request);
    // Edits can commit locally while the server is accepting the request.
    // Keep a newly required cancellation even if that response arrived.
    if (!request.cancelled) await _current(request);
    await db.finishTaskDispatch(request);
    return row;
  }

  Future<TaskDispatch?> _current(TaskDispatch original) async {
    final request = await db.taskDispatch(original.owner, original.id);
    if (request == null ||
        request.cancelled ||
        request.stillApplies(await db.taskByUuid(request.task))) {
      return request;
    }
    await db.cancelTaskDispatch(request.owner, request.id);
    return db.taskDispatch(request.owner, request.id);
  }
}
