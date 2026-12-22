/// What Claude is asked to do for one task, where, and by which model.
class Errand {
  final String prompt;

  /// The folder Claude works in.
  final String dir;

  /// The model the task names (`Task.claude`).
  final String model;

  /// The session to carry on, for a task handed back after an answer.
  final String? resume;

  /// The task's title and uuid, for the chat it is done in (`Worker`).
  final String? title;
  final String? task;

  const Errand(
    this.prompt,
    this.dir,
    this.model, {
    this.resume,
    this.title,
    this.task,
  });
}

/// What came back from Claude.
class Answer {
  final bool ok;
  final String text;
  final String? session;

  /// The tools Claude was not let use, as it named them.
  final List<String> refused;

  const Answer(this.ok, this.text, {this.session, this.refused = const []});
}
