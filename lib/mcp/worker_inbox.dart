import 'dart:async';

import 'package:supabase/supabase.dart';

import 'chat_inbox.dart';

/// Schedules inbox reads around chat launches. ChatInbox owns the durable
/// claim and handoff, and the worker supplies the process operations.
class WorkerInbox {
  WorkerInbox(
    this.worker, {
    required this.inbox,
    required this.beforeRead,
    required this.liveChats,
    required this.revoked,
    required this.startAsked,
    required this.startDue,
    required this.guard,
  });

  final String worker;
  final ChatInbox inbox;
  final Future<void> Function() beforeRead;
  final Set<String> Function() liveChats;
  final bool Function() revoked;
  final Future<void> Function(String id, {required bool task}) startAsked;
  final Future<bool> Function() startDue;
  final Future<void> Function(Future<void> Function()) guard;

  var _wake = Completer<void>();
  bool _inboxWoken = false;
  Timer? _nextLater;

  void wake() {
    if (!_wake.isCompleted) _wake.complete();
  }

  void wakeForInput() {
    _inboxWoken = true;
    wake();
  }

  bool takeInboxWake() {
    final wasWoken = _inboxWoken;
    _inboxWoken = false;
    return wasWoken;
  }

  Future<void> waitForWake() async {
    await Future.any([
      _wake.future,
      Future<void>.delayed(const Duration(seconds: 15)),
    ]);
    if (_wake.isCompleted) _wake = Completer<void>();
  }

  Future<({bool more, DateTime? next})> read(SupabaseClient db) async {
    await beforeRead();
    return inbox.read(db, liveChats());
  }

  Future<void> scan(SupabaseClient db, {required bool inboxFirst}) async {
    // An input notification can reach open chats before other launches.
    if (inboxFirst) await guard(() => _readAndSchedule(db));
    if (revoked()) return;
    final asked = await db
        .from('chats')
        .select('id, task_uuid')
        .eq('worker_id', worker)
        .eq('state', 'new');
    for (final row in asked) {
      if (revoked()) return;
      await startAsked(row['id'] as String, task: row['task_uuid'] != null);
    }
    final due = await startDue();
    if (revoked()) return;
    if (!inboxFirst || asked.isNotEmpty || due) await _readAndSchedule(db);
  }

  Future<void> _readAndSchedule(SupabaseClient db) async {
    final (:more, :next) = await read(db);
    _nextLater?.cancel();
    if (next != null) {
      _nextLater = Timer(next.difference(DateTime.now()), wakeForInput);
    }
    if (more) wakeForInput();
  }
}
