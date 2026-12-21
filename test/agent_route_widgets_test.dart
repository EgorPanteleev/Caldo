import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agent_chat_widgets.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

Chat _chat(String id, String title) => Chat(
  id: id,
  title: title,
  agent: 'codex',
  state: ChatState.finished,
  updatedAt: DateTime.utc(2026, 12, 21),
);

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: const [S.delegate],
  theme: AppTheme.dark(AppAccent.presets.first),
  home: Scaffold(body: child),
);

void main() {
  setUpAll(() async {
    await initializeDateFormatting('en');
    S.use('en');
  });

  testWidgets('a chat row delegates opening and picking to its caller', (
    tester,
  ) async {
    final chat = _chat('chat', 'Example chat');
    final actions = <String>[];
    Widget row({required bool picking}) => _host(
      ChatListRow(
        chat: chat,
        picking: picking,
        picked: false,
        onOpen: () => actions.add('open'),
        onPick: () => actions.add('pick'),
      ),
    );

    await tester.pumpWidget(row(picking: false));
    final title = find.text(chat.title);
    await tester.tap(title);
    await tester.longPress(title);
    await tester.pumpWidget(row(picking: true));
    await tester.tap(title);

    expect(actions, ['open', 'pick', 'pick']);
  });

  testWidgets('the family strip opens the supplied parent and child IDs', (
    tester,
  ) async {
    final parent = _chat('parent', 'Parent chat');
    final child = _chat('child', 'Child chat');
    final opened = <String>[];
    await tester.pumpWidget(
      _host(
        ChatFamilyStrip(parent: parent, children: [child], onOpen: opened.add),
      ),
    );

    await tester.tap(find.text(parent.title));
    await tester.tap(find.text(child.title));

    expect(opened, ['parent', 'child']);
  });
}
