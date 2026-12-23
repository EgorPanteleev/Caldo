import 'dart:async';

import 'package:caldo/services/agents.dart' show ChatItem, TalkFeed;
import 'package:caldo/services/chat_photos.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/chat_bubbles.dart';
import 'package:caldo/widgets/chat_tool_rows.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    theme: AppTheme.dark(AppAccent.presets.first),
    locale: const Locale('en'),
    home: Scaffold(body: child),
  );

  testWidgets('wide chat caps both bubble widths in a centered column', (
    tester,
  ) async {
    final text = List.filled(44, 'Readable chat').join(' ');
    final feed = TalkFeed.held('chat', [
      ChatItem(id: 'user', seq: 1, kind: 'user', body: {'text': text}),
      ChatItem(id: 'reply', seq: 2, kind: 'text', body: {'text': text}),
    ]);
    addTearDown(feed.dispose);
    tester.view.physicalSize = const Size(1500, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget transcript({required bool wide}) => host(
      Desk(
        wide: wide,
        child: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
      ),
    );
    Finder bubble(Type type, Surface surface) => find.descendant(
      of: find.byType(type),
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == surface,
      ),
    );

    final outgoing = bubble(OutgoingChatBubble, Surface.bubble);
    final incoming = bubble(IncomingChatBubble, Surface.chatCards);
    await tester.pumpWidget(transcript(wide: true));
    await tester.pumpAndSettle();
    const gutter = (1500 - 640) / 2 + 16;
    expect(
      tester.getRect(incoming).left,
      inInclusiveRange(gutter, gutter + 60),
    );
    expect(
      tester.getRect(outgoing).right,
      inInclusiveRange(1500 - gutter - 60, 1500 - gutter),
    );
    expect(tester.getSize(incoming).width, lessThan(575));
    expect(tester.getSize(outgoing).width, lessThan(520));

    tester.view.physicalSize = const Size(500, 780);
    await tester.pumpWidget(transcript(wide: false));
    await tester.pumpAndSettle();
    expect(tester.getRect(incoming).left, inInclusiveRange(16, 44));
    expect(tester.getRect(outgoing).right, inInclusiveRange(448, 484));
  });

  testWidgets('a text bubble can show its message and actions without a feed', (
    tester,
  ) async {
    var taps = 0;
    final ChatBubbleMedia media = (
      known: (String _) => null,
      load: (String key, {bool refresh = false}) => throw StateError(key),
    );
    await tester.pumpWidget(
      host(
        IncomingChatBubble(
          media: media,
          text: '**Ready**',
          at: DateTime(2026, 12, 21, 14),
          onActions: (_) => taps++,
        ),
      ),
    );
    expect(find.text('Ready', findRichText: true), findsOneWidget);
    await tester.tap(find.text('Ready', findRichText: true));
    expect(taps, 1);
  });

  testWidgets('an attached photo reloads when its host cache changes', (
    tester,
  ) async {
    final reads = <String>[];
    ChatBubbleMedia media(String name) => (
      known: (_) => null,
      load: (key, {bool refresh = false}) {
        reads.add('$name:$key');
        return Completer<ChatPhoto>().future;
      },
    );
    Widget photo(ChatBubbleMedia media) => host(
      ChatAttachments(
        media: media,
        files: const [
          {'key': 'chat/photo.jpg', 'name': 'photo.jpg', 'mime': 'image/jpeg'},
        ],
      ),
    );
    final first = media('first');
    await tester.pumpWidget(photo(first));
    await tester.pumpWidget(photo(first));
    expect(reads, ['first:chat/photo.jpg']);

    await tester.pumpWidget(photo(media('second')));
    expect(reads, ['first:chat/photo.jpg', 'second:chat/photo.jpg']);
  });

  testWidgets('a tool row renders details and invokes its host toggle', (
    tester,
  ) async {
    var taps = 0;
    Widget row({required bool open}) => host(
      ChatToolRow(
        name: 'Read',
        line: 'Meeting notes',
        detail: 'Details',
        output: 'Output',
        done: true,
        failed: false,
        open: open,
        onTap: (_) => taps++,
      ),
    );
    await tester.pumpWidget(row(open: false));
    expect(find.text('Details\n\nOutput'), findsNothing);
    await tester.tap(find.text('Read'));
    expect(taps, 1);
    await tester.pumpWidget(row(open: true));
    expect(find.text('Details\n\nOutput'), findsOneWidget);
  });
}
