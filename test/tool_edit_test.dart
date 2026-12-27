import 'package:caldo/presentation/tool_edit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<ToolEdit> saved(String detail, {String path = 'lib/code.dart'}) =>
      ToolEdit.of({
        'name': 'Edit',
        'done': true,
        'line': path,
        'detail': detail,
      });

  test('old unified patches track old and new numbers across hunks', () {
    final edit = saved(
      '--- a/lib/code.dart\r\n+++ b/lib/code.dart\r\n'
      '@@ -41,3 +41,4 @@ heading\n context\n-old\n+new\n+\n end\n'
      '@@ -70 +71 @@\n---i\n+++i\n\\ No newline at end of file\n',
    ).single;
    expect(edit.changes.added, 3);
    expect(edit.changes.removed, 2);
    expect(edit.lines.map((l) => l.number), [
      41,
      42,
      42,
      43,
      44,
      null,
      70,
      71,
      null,
    ]);
    expect(edit.lines[3].text, '');
    expect(edit.lines[7].text, '++i');
  });

  test(
    'legacy replacements keep indentation without inventing line numbers',
    () {
      final edit = saved('-   old\n+   new').single;
      expect(edit.changes.added, 1);
      expect(edit.changes.removed, 1);
      expect(edit.lines.first, (number: null, sign: '-', text: '  old'));
      expect(edit.lines.last, (number: null, sign: '+', text: '  new'));
      expect(saved('@@ -1 +1 @@\n-x\n+y\n…').single.changes.empty, isTrue);
      expect(saved('raw file contents'), isEmpty);
      expect(saved('- a\n+ b', path: 'a, b'), isEmpty);
    },
  );

  test('shared context and final newlines are not changes', () {
    final edit = saved(
      '- same\n- old\n- end\n- \n+ same\n+ new\n+ end\n+ ',
    ).single;
    expect(edit.changes.added, 1);
    expect(edit.changes.removed, 1);
    expect(edit.lines.map((l) => l.text), ['same', 'old', 'new', 'end']);
    expect(saved('- remove\n+ ').single.changes.added, 0);
    expect(saved('- a list\n- of items'), isEmpty);
  });

  test('only successful edits contribute to totals', () {
    const body = {'name': 'Edit', 'detail': '- old\n+ new'};
    expect(ToolEdit.of(body), isEmpty);
    expect(ToolEdit.of({...body, 'done': true, 'failed': true}), isEmpty);
    expect(ToolEdit.of({...body, 'done': true, 'name': 'Shell'}), isEmpty);
    expect(
      ToolEdit.of({
        ...body,
        'done': true,
        'edits': [null],
      }),
      isEmpty,
    );
  });
}
