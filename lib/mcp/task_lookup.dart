import '../models/task.dart';
import 'book.dart';
import 'remote.dart';

typedef LookedUpTask = ({Task task, int? revision});

/// The worker reads tasks and their revisions from the same cached snapshot.
abstract interface class TaskLookup {
  Future<void> refresh();
  LookedUpTask? taskByUuid(String uuid);
  List<Task> parentsOf(String uuid);
}

class RemoteTaskLookup implements TaskLookup {
  static const _page = 1000;

  final Remote remote;
  final Book book = Book();

  RemoteTaskLookup(this.remote);

  @override
  Future<void> refresh() async {
    while (true) {
      final rows = await remote.pull(book.cursor, _page);
      book.take(rows);
      if (rows.length < _page) return;
    }
  }

  @override
  LookedUpTask? taskByUuid(String uuid) {
    final held = book.taskByUuid(uuid);
    return held == null
        ? null
        : (task: held.task, revision: book.row('tasks', uuid)?.seq);
  }

  @override
  List<Task> parentsOf(String uuid) {
    final held = book.taskByUuid(uuid);
    return held == null
        ? const []
        : [for (final p in book.parentsOf(held)) p.task];
  }
}
