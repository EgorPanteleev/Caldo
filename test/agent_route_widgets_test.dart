import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agent_chat_widgets.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/desk.dart';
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

  testWidgets('only the split chat list uses compact Open Sans rows', (
    tester,
  ) async {
    final chat = _chat('chat', 'Example chat');
    final row = ChatListRow(
      chat: chat,
      picking: false,
      picked: false,
      onOpen: () {},
      onPick: () {},
    );
    Future<TextStyle> title({required bool wide}) async {
      await tester.pumpWidget(
        _host(
          Desk(
            wide: wide,
            child: ListView(children: [row]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final text = find.descendant(
        of: find.text(chat.title),
        matching: find.byType(RichText),
      );
      return tester.widget<RichText>(text).text.style!;
    }

    final narrow = await title(wide: false);
    final height = tester.getSize(find.byType(ChatListRow)).height;
    expect(narrow.fontSize, 15.5);
    expect(narrow.fontFamily, isNot('Open Sans'));
    final wide = await title(wide: true);
    expect(wide.fontSize, 13);
    expect(wide.fontFamily, 'Open Sans');
    expect(wide.fontWeight, FontWeight.w600);
    expect(tester.getSize(find.byType(ChatListRow)).height, lessThan(height));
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
