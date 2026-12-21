import 'package:caldo/mcp/book.dart';
import 'package:caldo/mcp/task_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_remote.dart';
import 'support/fake_server.dart';

void main() {
  test(
    'refresh pairs current task data and revision from the same pull',
    () async {
      final remote = FakeRemote(FakeServer());
      final lookup = RemoteTaskLookup(remote);
      const child = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
      const parent = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
      await remote.push([
        const ServerRow(
          table: 'tasks',
          uuid: parent,
          data: {'title': 'Parent'},
          updatedAt: 1,
        ),
        const ServerRow(
          table: 'tasks',
          uuid: child,
          data: {'title': 'Original', 'parent_uuid': parent},
          updatedAt: 1,
        ),
      ]);
      await lookup.refresh();
      final before = lookup.taskByUuid(child)!;
      expect(before.task.title, 'Original');
      expect(lookup.parentsOf(child).map((task) => task.title), ['Parent']);

      await remote.push([
        const ServerRow(
          table: 'tasks',
          uuid: child,
          data: {'title': 'Rescheduled'},
          updatedAt: 2,
        ),
      ]);
      expect(lookup.taskByUuid(child)?.task.title, 'Original');
      expect(lookup.taskByUuid(child)?.revision, before.revision);
      await lookup.refresh();
      final after = lookup.taskByUuid(child)!;
      expect(after.task.title, 'Rescheduled');
      expect(after.revision, greaterThan(before.revision!));

      await remote.push([
        const ServerRow(
          table: 'tasks',
          uuid: child,
          deleted: true,
          updatedAt: 3,
        ),
      ]);
      await lookup.refresh();
      expect(lookup.taskByUuid(child), isNull);
      expect(lookup.parentsOf(child), isEmpty);
    },
  );
}
