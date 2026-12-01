import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/allows.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _refused =
    'Permission for this action was denied by the Claude Code auto mode '
    'classifier. Reason: [Destructive or Unwanted Actions].';

void main() {
  test('a command auto mode refused is told from any other failure', () {
    expect(refusedByAuto({'failed': true, 'output': _refused}), isTrue);
    expect(refusedByAuto({'failed': true, 'output': 'exit 1'}), isFalse);
    // Words of the refusal in a command that went through.
    expect(refusedByAuto({'failed': false, 'output': _refused}), isFalse);
  });

  test('the rule offered names the command, not this one use of it', () {
    expect(
      allowRuleOf('Bash', 'gh pr merge 164 --rebase --delete-branch=false'),
      'Bash(gh pr merge *)',
    );
    expect(
      allowRuleOf('Bash', 'cd /w/Caldo && supabase db push --remote --yes'),
      'Bash(supabase db push *)',
    );
    expect(
      allowRuleOf('Bash', 'tool/mcp/install.sh 2>&1 | tail -3'),
      'Bash(tool/mcp/install.sh *)',
    );
    expect(
      allowRuleOf('Bash', 'git push origin --delete waits-for-leave'),
      'Bash(git push origin *)',
    );
    expect(
      allowRuleOf('Edit', '/home/me/.claude/settings.json'),
      'Edit(//home/me/.claude/settings.json)',
    );
    expect(
      allowRuleOf('WebFetch', 'https://docs.example.com/a'),
      'WebFetch(domain:docs.example.com)',
    );
    expect(allowRuleOf('mcp__caldo__notify', 'Hi'), 'mcp__caldo__notify');
  });

  test('every Claude chat starts with what is allowed', () {
    const claude = AgentSpec(id: 'claude', label: 'Claude', command: []);
    // Asking first, where a rule spares a question; in its box or with
    // the whole computer Claude asks nothing anyway.
    final ask = ChatAsk.fromJson({
      'id': 'c',
      'agent': 'claude',
      'permission': 'ask',
    });
    expect(claudeChoices(claude, ask), isNot(contains('--settings')));
    final allowed = ask.withRow({
      'allow': ['Bash(gh pr merge *)'],
    });
    final args = claudeChoices(claude, allowed);
    expect(args[args.indexOf('--settings') + 1], contains('gh pr merge *'));
    // A rule allowed meanwhile starts its program again.
    expect(
      settingsChanged(ask, allowed),
      'Settings changed: allowed commands.',
    );
    expect(settingsChanged(allowed, allowed.withRow({})), isNull);
  });

  testWidgets('a refused command offers Allow, any other failure not', (
    tester,
  ) async {
    final feed = TalkFeed.held('chat', const [
      ChatItem(
        id: 'merge',
        seq: 1,
        kind: 'tool',
        body: {
          'name': 'Bash',
          'line': 'gh pr merge 164',
          'output': _refused,
          'failed': true,
          'done': true,
        },
      ),
      ChatItem(
        id: 'test',
        seq: 2,
        kind: 'tool',
        body: {
          'name': 'Bash',
          'line': 'flutter test',
          'output': 'Some tests failed.',
          'failed': true,
          'done': true,
        },
      ),
    ]);
    addTearDown(feed.dispose);
    tester.view.physicalSize = const Size(411, 731);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ChatItem? allowed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            feed: feed,
            working: false,
            onAnswer: (_, _, _) {},
            onAllow: (item) => allowed = item,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Allow…'), findsOneWidget);
    await tester.tap(find.text('Allow…'));
    expect(allowed?.id, 'merge');
  });
}
