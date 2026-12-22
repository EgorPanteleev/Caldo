import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/task.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/chat_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const inputKey = ValueKey('composer-input');
  final s = S.forCode('en');
  late TextEditingController input;
  late FocusNode focus;
  late UndoHistoryController undo;

  setUp(() {
    input = TextEditingController();
    focus = FocusNode();
    undo = UndoHistoryController();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    addTearDown(undo.dispose);
  });

  Widget host({
    Widget? contextBar,
    List<Attachment> files = const [],
    bool sending = false,
    VoidCallback? onStart,
    String? requestLabel,
    bool requestQueued = false,
    required VoidCallback onSend,
    ValueChanged<Attachment>? onUnattach,
  }) => MaterialApp(
    theme: AppTheme.dark(AppAccent.presets.first),
    locale: const Locale('en'),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: ChatComposer(
          inputKey: inputKey,
          controller: input,
          focus: focus,
          undo: undo,
          richText: true,
          onExpand: () {},
          onCollapse: null,
          contextBar: contextBar,
          files: files,
          sending: sending,
          onStart: onStart,
          requestLabel: requestLabel,
          requestQueued: requestQueued,
          onSend: onSend,
          onUnattach: onUnattach,
        ),
      ),
    ),
  );

  testWidgets('a held composer starts, shows the request, and sends a draft', (
    tester,
  ) async {
    var starts = 0;
    var sends = 0;
    await tester.pumpWidget(
      host(onStart: () => starts++, onSend: () => sends++),
    );

    await tester.tap(find.byTooltip(s.chatStartNow));
    expect(starts, 1);
    expect(sends, 0);

    await tester.pumpWidget(
      host(
        onStart: () => starts++,
        requestLabel: s.chatStartRequested,
        requestQueued: true,
        onSend: () => sends++,
      ),
    );
    expect(find.byTooltip(s.chatStartRequested), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);

    await tester.enterText(find.byKey(inputKey), 'Keep this draft');
    await tester.pump();
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    await tester.tap(find.byTooltip(s.chatSendNow));
    expect(starts, 1);
    expect(sends, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reply and attachment controls keep the draft and its focus', (
    tester,
  ) async {
    const file = Attachment(
      file: 'stage/notes.txt',
      name: 'notes.txt',
      mime: 'text/plain',
      size: 12,
    );
    var cancellations = 0;
    final removed = <Attachment>[];
    Widget composer({bool sending = false}) => host(
      contextBar: ChatMessageContextBar(
        text: 'Previous message\nSecond line',
        label: s.chatReply,
        icon: Icons.reply_rounded,
        onCancel: sending ? null : () => cancellations++,
      ),
      files: const [file],
      sending: sending,
      onSend: () {},
      onUnattach: removed.add,
    );

    await tester.pumpWidget(composer());
    await tester.enterText(find.byKey(inputKey), 'My reply');
    await tester.pump();
    expect(find.text('Previous message'), findsOneWidget);
    expect(find.text('Second line'), findsNothing);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.tap(find.byTooltip(s.delete));

    expect(cancellations, 1);
    expect(removed, [file]);
    expect(input.text, 'My reply');
    expect(focus.hasFocus, isTrue);

    await tester.pumpWidget(composer(sending: true));
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.byTooltip(s.delete), findsNothing);
    final cancelButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Cancel',
    );
    expect(tester.widget<IconButton>(cancelButton).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
