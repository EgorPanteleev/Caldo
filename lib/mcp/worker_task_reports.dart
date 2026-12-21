import 'dart:convert';

import 'package:supabase/supabase.dart';

import '../models/task.dart';
import '../utils/uuid.dart';
import 'remote.dart';
import 'task_report.dart';
import 'worker_state.dart';

/// Tracks task outcomes and delivers their durable, account-bound reports.
class WorkerTaskReports {
  WorkerTaskReports({
    required this.remote,
    required this.state,
    required this.enabled,
    required this.wake,
    required this.log,
    this.reportLegacy,
  });

  final SupabaseRemote remote;
  final WorkerState state;
  final bool enabled;
  final void Function() wake;
  final void Function(String) log;
  final LegacyTaskReport? reportLegacy;

  /// Each chat's task, by chat id, for those sent from one.
  final Map<String, String> _taskOf = {};

  /// The watcher's errands: it writes their answers itself,
  /// so only where they stand on the way is said here.
  final Set<String> _errands = {};

  /// The chats whose answer is in their task's notes already: only a
  /// task's first answer goes there; what is said after is in the chat.
  final Set<String> _answered = {};

  /// What was last said of each chat's task, so a state said again is not
  /// written again.
  final Map<String, String> _toldTask = {};

  void rememberTask(String chat, String? task) {
    if (task != null) _taskOf[chat] = task;
  }

  void rememberAnswer(String chat) => _answered.add(chat);

  void rememberErrand(String chat) => _errands.add(chat);

  /// [chat] standing at [to], said of its task.
  void follow(String chat, String to, String? note) {
    final stand = AgentState.ofChat(to);
    if (stand == null) return;
    // A failed errand is the watcher's to tell, with its reason.
    if (stand == AgentState.failed && _errands.contains(chat)) return;
    // Exited after answering: the answer stands.
    if (stand == AgentState.failed && _toldTask[chat] == AgentState.review) {
      return;
    }
    tell(
      chat,
      stand,
      note: stand == AgentState.failed
          ? 'Not done: ${note ?? 'it stopped.'}'
          : null,
    );
  }

  /// A turn of [chat]'s done: its task is to be looked over, with the
  /// first answer in its notes; or, failed, says so — unless it had
  /// answered already, an ending that says nothing of the answer.
  void turnDone(String chat, String answer, String who, {bool failed = false}) {
    if (_errands.contains(chat)) return;
    if (failed) {
      if (_toldTask[chat] == AgentState.review || answer.trim().isEmpty) {
        return;
      }
      tell(chat, AgentState.failed, note: answer, who: who);
      return;
    }
    final first = _answered.add(chat);
    tell(
      chat,
      AgentState.review,
      note: first
          ? _cut(answer.trim().isEmpty ? '(Nothing said.)' : answer)
          : null,
      who: who,
    );
  }

  void tell(String chat, String stand, {String? note, String? who}) {
    final task = _taskOf[chat];
    if (task == null || !enabled) return;
    final user = remote.userId;
    if (user == null) return;
    final owner = jsonEncode([remote.server, user]);
    if (_toldTask[chat] == stand && note == null) return;
    _toldTask[chat] = stand;
    state.taskReports.add(
      TaskReport(
        id: newUuid(),
        owner: owner,
        chat: chat,
        task: task,
        state: stand,
        note: note?.replaceAll('\u0000', ''),
        who: who ?? 'Agent',
        at: DateTime.now(),
      ),
    );
    try {
      state.save(flush: true);
    } catch (error) {
      // If the disk is temporarily unavailable, keep the in-memory report
      // and try saving again before it is sent.
      log('Could not checkpoint task report: $error');
    }
    wake();
  }

  Future<void> drain() async {
    if (state.taskReports.isEmpty) return;
    final db = await remote.signedIn();
    final owner = jsonEncode([remote.server, remote.userId]);
    state.save(flush: true);
    for (final report in state.taskReports.toList()) {
      if (report.owner != owner) continue;
      await _sendTaskReport(db, report);
      state.taskReports.remove(report);
      state.save(flush: true);
    }
  }

  Future<void> _sendTaskReport(SupabaseClient db, TaskReport report) async {
    final note = report.note?.trim();
    try {
      final handled = await db.rpc<bool>(
        'report_task_chat',
        params: {
          'p_chat': report.chat,
          'p_worker': state.id,
          'p_report': report.id,
          'p_state': report.state,
          'p_note': note == null || note.isEmpty
              ? null
              : '${agentLine(report.who, report.at)}\n$note',
        },
      );
      if (!handled) {
        throw StateError('The server did not settle the task report.');
      }
      return;
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202') rethrow;
    }
    // Servers without the report RPC still use task sync for write-back.
    await reportLegacy?.call(
      report.task,
      state: report.state,
      note: note,
      who: report.who,
    );
  }

  /// Most of an answer a task's notes take; the rest is in its chat.
  static String _cut(String text) => text.length <= 6000
      ? text
      : '${text.substring(0, 6000)}…\n(The rest is in its chat.)';
}
