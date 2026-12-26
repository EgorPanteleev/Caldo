import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'sealing.dart' show Sealing;

/// Unassigned tasks stay on this device until the user creates a held chat.
/// The draft ID doubles as the chat ID if the server reply is interrupted.
class AgentTaskDrafts extends ChangeNotifier {
  AgentTaskDrafts(this._db, this._owner);

  final AppDatabase _db;
  final String? Function() _owner;
  List<AgentTaskDraft> _rows = const [];
  int _revision = 0;

  List<AgentTaskDraft> get rows =>
      _rows.isEmpty || _rows.first.owner != _owner() ? const [] : _rows;

  AgentTaskDraft? create() {
    final owner = _owner();
    if (owner == null) return null;
    return (owner: owner, id: Sealing.uuid(), message: '', choices: null);
  }

  Future<void> load() async {
    final revision = ++_revision;
    final owner = _owner();
    if (owner == null) {
      _rows = const [];
      return;
    }
    final drafts = await _db.agentDrafts(owner);
    if (revision != _revision || owner != _owner()) return;
    _rows = drafts;
    notifyListeners();
  }

  void checkOwner(AgentTaskDraft draft) {
    if (draft.owner != _owner()) throw StateError('The account changed.');
  }

  Future<AgentTaskDraft> save(
    AgentTaskDraft draft,
    String text, {
    String? choices,
  }) => _write(draft, (
    owner: draft.owner,
    id: draft.id,
    message: text,
    choices: choices ?? draft.choices,
  ));

  /// Only after the user agrees to a separate chat. Persist the new ID
  /// before posting so another interruption can retry it safely.
  Future<AgentTaskDraft> separate(AgentTaskDraft draft) => _write(draft, (
    owner: draft.owner,
    id: Sealing.uuid(),
    message: draft.message,
    choices: draft.choices,
  ));

  Future<AgentTaskDraft> _write(
    AgentTaskDraft draft,
    AgentTaskDraft saved,
  ) async {
    if (saved.message.trim().isEmpty) throw ArgumentError('Empty task');
    checkOwner(draft);
    await _db.saveAgentDraft(draft, saved);
    await load();
    checkOwner(draft);
    return saved;
  }

  Future<void> remove(AgentTaskDraft draft) async {
    checkOwner(draft);
    await _db.removeAgentDraft(draft);
    await load();
  }
}
