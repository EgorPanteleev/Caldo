import 'package:caldo/services/agents.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _refused =
    'Permission for this action was denied by the Claude Code auto mode '
    'classifier. Reason: [Destructive or Unwanted Actions].';

void main() {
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
