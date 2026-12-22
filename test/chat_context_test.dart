import 'dart:convert';

import 'package:caldo/mcp/agents.dart';
import 'package:caldo/models/chat_context.dart';
import 'package:caldo/models/context_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'project snapshots share trimmed words and keep the name of an empty project',
    () {
      final parts = projectContextParts(
        name: ' Caldo ',
        instructions: ' Ask first. ',
        info: ' A calendar app. ',
      );
      expect(parts.name, 'Caldo');
      expect(parts.instructions, 'Ask first.');
      expect(parts.sections, [
        {'name': 'Caldo', 'body': 'A calendar app.'},
      ]);
      final empty = projectContextParts(
        name: ' Caldo ',
        instructions: '',
        info: ' ',
      );
      expect(empty.sections, isEmpty);
      expect(
        contextText(
          {'name': empty.name, 'context': empty.sections},
          null,
          null,
        ),
        endsWith('<project-info project="Caldo"/>'),
      );
    },
  );

  test(
    'a restarted worker keeps the exact inherited context and file hint',
    () {
      final project = {
        'name': ' Caldo "Sync" ',
        'instructions': ' Ask first. ',
        'context': [
          {'body': ' A calendar app. '},
          {'body': ' '},
          {'body': ' Keep civil dates. '},
        ],
        'file': '/home/worker/projects/caldo.md',
      };
      final parents = [
        {
          'id': '12345678-9abc',
          'title': ' Outer "chat" ',
          'context': ' Start here. ',
          'notes': ' Already checked. ',
        },
        {'id': 'inner', 'notes': ' Inherited note. '},
      ];
      final row = {
        'id': 'chat',
        'agent': 'codex',
        'project': project,
        'parents': parents,
        'context': ' Check the calendar. ',
        'notes': ' Continue after restart. ',
      };
      final preview = contextText(
        project,
        parents,
        row['context'],
        row['notes'],
      );
      const sections = '''
<project-instructions project="Caldo 'Sync'">
Ask first.
</project-instructions>

<project-info project="Caldo 'Sync'">
A calendar app.

Keep civil dates.
</project-info>

<parent-instructions chat="12345678" title="Outer 'chat'">
Start here.
</parent-instructions>

<parent-notes chat="12345678" title="Outer 'chat'">
Already checked.
</parent-notes>

<parent-notes chat="inner">
Inherited note.
</parent-notes>

<own-instructions>
Check the calendar.
</own-instructions>

<own-notes>
Continue after restart.
</own-notes>''';
      expect(preview, endsWith('\n\n$sections'));
      expect(
        preview,
        contains('edit its file, /home/worker/projects/caldo.md'),
      );
      final restarted = ChatAsk.fromJson(jsonDecode(jsonEncode(row)) as Map);
      expect(restarted.context, preview);

      final legacyProject = {...project}..remove('file');
      expect(
        ChatAsk.fromJson({...row, 'project': legacyProject}).context,
        endsWith('\n\n$sections'),
      );
    },
  );

  test(
    'context file metadata reads old rows and recognizes both project marks',
    () {
      final file = ContextFile.fromJson({
        'path': '~/.claude/projects/example/memory/MEMORY.md',
        'kind': 'memory',
        'source': '~/example',
        'body': null,
      });
      expect(file.name, 'MEMORY.md');
      expect(file.memory, isTrue);
      expect(file.uncommitted, isFalse);
      expect(file.toJson(), {
        'path': '~/.claude/projects/example/memory/MEMORY.md',
        'kind': 'memory',
        'source': '~/example',
        'body': null,
      });
      expect(
        isCaldoProjectInfo('$caldoProjectInfoMark for Example -->'),
        isTrue,
      );
      expect(
        isCaldoProjectInfo('<!-- Written by Caldo in an older worker -->'),
        isTrue,
      );
      expect(isCaldoProjectInfo('The user’s own context.'), isFalse);

      final size = InfoSize.of(' abcd\nпривет ');
      expect(size.lines, 2);
      expect(size.tokens, 4);
    },
  );
}
