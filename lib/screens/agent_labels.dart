import 'package:flutter/material.dart';

import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import '../services/agents.dart';

/// What a task sent to [kind] is marked with on its card: the model as
/// the watcher's tasks name it for Claude, else the agent and its model.
String agentMark(AgentKind kind, String? model) => switch ((kind.id, model)) {
  ('claude', final m?) => ClaudeModels.name(m),
  (_, final m?) => '${kind.label} · $m',
  _ => kind.label,
};

/// A folder under the worker's home written from `~`.
String shortWorkerPath(AgentWorker w, String dir) {
  final home = w.home;
  if (home == null || home.isEmpty) return dir;
  if (dir == home) return '~';
  return dir.startsWith('$home/') ? '~${dir.substring(home.length)}' : dir;
}

/// The colour [project] wears.
Color agentProjectColour(AgentProject project) =>
    ListStyle.byId(project.colour).color;

/// The colour [chat] wears in the list: its project's as it is now, else
/// as it was when the chat began; null for a chat in none.
Color? chatProjectColour(Chat chat) {
  final project = Agents.instance.project(chat.projectId);
  if (project != null) return agentProjectColour(project);
  if (chat.projectName == null && chat.projectColour == null) return null;
  return ListStyle.byId(chat.projectColour).color;
}

/// [chat]'s project's name: as it is now, else as it was.
String? chatProjectName(Chat chat) {
  final project = Agents.instance.project(chat.projectId);
  return project != null ? project.name.trim() : chat.projectName;
}
