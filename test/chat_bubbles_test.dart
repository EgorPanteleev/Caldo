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

  testWidgets(
    'collapsed Linux tool summaries fit their labels and cap long names',
    (tester) async {
      const longName = 'an_extremely_long_tool_name_that_requires_truncation';
      ChatItem tool(int seq, String name, String detail) => ChatItem(
        id: 'tool$seq',
        seq: seq,
        kind: 'tool',
        body: {'name': name, 'line': detail, 'done': true},
      );
      final feed = TalkFeed.held('tools', [
        tool(1, 'Read', 'Read first'),
        tool(2, 'Read', 'Read second'),
        const ChatItem(
          id: 'r1',
          seq: 3,
          kind: 'text',
          body: {'text': 'First answer'},
        ),
        tool(4, longName, 'Long tool first'),
        tool(5, longName, 'Long tool second'),
        const ChatItem(
          id: 'r2',
          seq: 6,
          kind: 'text',
          body: {'text': 'Second answer'},
        ),
      ]);
      addTearDown(feed.dispose);
      tester.view.physicalSize = const Size(1000, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Widget transcript({required bool wide}) => host(
        Desk(
          wide: wide,
          child: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      );
      Finder summary(String name) => find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.textSpan?.toPlainText() ?? '').startsWith('Ran 2 tools') &&
            w.textSpan!.toPlainText().contains(name),
      );
      Finder card(Finder label) => find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.chatCards,
        ),
      );

      await tester.pumpWidget(transcript(wide: true));
      await tester.pumpAndSettle();
      final short = card(summary('Read ×2'));
      final long = card(summary(longName));
      const maxWidth = 1000 / 2 - 32;
      expect(tester.getRect(short).left, 16);
      expect(tester.getRect(long).left, 16);
      expect(tester.getSize(short).width, lessThan(maxWidth));
      expect(tester.getSize(long).width, closeTo(maxWidth, 0.1));
      expect(
        tester.widget<Text>(summary(longName)).overflow,
        TextOverflow.ellipsis,
      );

      tester.view.physicalSize = const Size(380, 780);
      await tester.pumpAndSettle();
      expect(tester.getRect(long).left, 16);
      expect(tester.getSize(long).width, closeTo(158, 0.1));
      expect(tester.takeException(), isNull);
      await tester.tap(long);
      await tester.pumpAndSettle();
      expect(find.text('Long tool first'), findsOneWidget);
      expect(find.text('Long tool second'), findsOneWidget);
      expect(
        tester.getSize(card(find.text('Ran 2 tools'))).width,
        greaterThan(158),
      );
      await tester.tap(find.text('Ran 2 tools'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(transcript(wide: false));
      await tester.pumpAndSettle();
      expect(find.text('Ran 2 tools'), findsNWidgets(2));
      expect(tester.getSize(card(find.text('Read ×2'))).width, 348);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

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
