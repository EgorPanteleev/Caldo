import 'dart:async';

import 'package:caldo/models/chat_quote.dart';
import 'package:caldo/services/agents.dart' show ChatItem, TalkFeed;
import 'package:caldo/services/chat_photos.dart';
import 'package:caldo/services/chat_transfer.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/chat_bubble_frame.dart';
import 'package:caldo/widgets/chat_bubbles.dart';
import 'package:caldo/widgets/chat_diff.dart';
import 'package:caldo/widgets/chat_tool_rows.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    theme: AppTheme.dark(AppAccent.presets.first),
    locale: const Locale('en'),
    home: Scaffold(body: child),
  );

  ScrollPosition transcriptPosition(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .controller!
      .position;

  testWidgets('a deleted bubble fades and closes the gap between replies', (
    tester,
  ) async {
    final feed = TalkFeed.held('delete', [
      const ChatItem(id: 'a', seq: 1, kind: 'text', body: {'text': 'Above'}),
      const ChatItem(
        id: 'u2',
        seq: 2,
        kind: 'user',
        body: {'text': 'Delete me'},
      ),
      const ChatItem(id: 'b', seq: 3, kind: 'text', body: {'text': 'Below'}),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        TalkView(
          feed: feed,
          working: false,
          onAnswer: (_, _, _) {},
          onToggle: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    Rect bubble(String text) => tester.getRect(
      find.ancestor(
        of: find.text(text),
        matching: find.byType(ChatBubbleFrame),
      ),
    );
    double gap() => bubble('Below').top - bubble('Above').bottom;
    final start = gap();
    final width = bubble('Delete me').width;
    await feed.applyDeletion([feed.items[1]]);
    expect(feed.items.map((row) => row.id), ['a', 'b']);
    await tester.pump();
    expect(gap(), closeTo(start, .1));
    await tester.pump(const Duration(milliseconds: 85));
    expect(find.text('Delete me').hitTestable(), findsNothing);
    expect(gap(), inExclusiveRange(2, start));
    expect(bubble('Delete me').width, lessThan(width));
    final fade = find.ancestor(
      of: find.text('Delete me'),
      matching: find.byType(Opacity),
    );
    expect(tester.widget<Opacity>(fade.first).opacity, inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 90));
    expect(gap(), closeTo(2, 1));
    await tester.pumpAndSettle();
    expect(find.text('Delete me'), findsNothing);
    expect(gap(), closeTo(2, .1));
  });

  testWidgets('reduced motion removes the last message immediately', (
    tester,
  ) async {
    final feed = TalkFeed.held('delete', [
      const ChatItem(id: 'a', seq: 1, kind: 'text', body: {'text': 'Last'}),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Last'), findsOneWidget);
    await feed.applyDeletion(feed.items);
    await tester.pump();
    expect(find.text('Last'), findsNothing);
  });

  testWidgets(
    'a sent quote scrolls to the exact older bubble before highlighting it',
    (tester) async {
      const target = ReplyTarget('m20', 20);
      final feed = TalkFeed.held('reply', [
        for (var i = 1; i < 120; i++)
          ChatItem(
            id: 'm$i',
            seq: i,
            kind: 'text',
            body: {'text': i == 20 || i == 60 ? 'Same words' : 'Message $i'},
          ),
        ChatItem(
          id: 'u${target.key('0123456789ab')}',
          seq: 120,
          kind: 'user',
          body: const {'text': '> Same words\n\nReply'},
        ),
      ]);
      addTearDown(feed.dispose);
      var menus = 0;
      await tester.pumpWidget(
        host(
          TalkView(
            feed: feed,
            working: false,
            padding: const EdgeInsets.only(top: 80),
            onAnswer: (_, _, _) {},
            onToggle: (_) {},
            onMessage: (_, _) => menus++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final source = find.byKey(const ValueKey('m20'));
      final highlight = find.byKey(const ValueKey(('reply', 'm20')));
      final position = transcriptPosition(tester);
      final start = position.pixels;
      final replyTop = tester.getTopLeft(find.text('Reply')).dy;
      expect(source, findsNothing);
      await tester.tap(find.text('Reply'));
      expect(menus, 1);
      await tester.tapAt(tester.getCenter(find.text('Same words')));
      await tester.pump();
      expect(position.pixels, start);
      expect(tester.getTopLeft(find.text('Reply')).dy, replyTop);
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        position.pixels,
        inExclusiveRange(start - position.viewportDimension, start),
      );
      expect(source, findsNothing);
      var previous = position.pixels;
      var passedMiddle = false;
      for (
        var frame = 0;
        frame < 90 && position.isScrollingNotifier.value;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          position.pixels,
          inInclusiveRange(previous - position.viewportDimension, previous),
        );
        previous = position.pixels;
        passedMiddle |= find.text('Message 70').evaluate().isNotEmpty;
      }
      expect(passedMiddle, isTrue);
      expect(position.isScrollingNotifier.value, isFalse);
      expect(menus, 1);
      expect(highlight, findsOneWidget);
      expect(tester.getTopLeft(source.first).dy, closeTo(88, 1));
      expect(tester.widget<ColoredBox>(highlight).color.a, greaterThan(0));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.widget<ColoredBox>(highlight).color.a, 0);
      expect(tester.getTopLeft(source.first).dy, closeTo(88, 1));
      await tester.tap(find.byTooltip('Go to the latest'));
      await tester.pumpAndSettle();
      expect(find.text('Reply').hitTestable(), findsOneWidget);
    },
  );

  for (final loading in [true, false]) {
    final phase = loading ? 'loading' : 'scrolling';
    testWidgets('a drag interrupts a reply preview while $phase', (
      tester,
    ) async {
      final feed = _ReplyFeed();
      addTearDown(feed.dispose);
      await tester.pumpWidget(
        host(TalkView(feed: feed, working: false, onAnswer: (_, _, _) {})),
      );
      await tester.pumpAndSettle();
      final view = tester.state<TalkViewState>(find.byType(TalkView));
      final position = transcriptPosition(tester);
      final start = position.pixels;
      final request = view.jumpToReply(const ReplyTarget('source', 1));
      await tester.pump();
      expect(position.pixels, start);
      if (!loading) {
        feed.page.complete();
        await request;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(position.pixels, lessThan(start));
      }
      final during = position.pixels;
      await tester.drag(find.byType(TalkView), Offset(0, loading ? 80 : -80));
      if (loading) feed.page.complete();
      await request;
      await tester.pumpAndSettle();
      expect(position.pixels, loading ? lessThan(during) : greaterThan(during));
      expect(find.text('Original'), findsNothing);
    });
  }

  testWidgets('a preview scrolls both ways across the opening message', (
    tester,
  ) async {
    final feed = TalkFeed.held('reply', [
      for (var i = 1; i <= 90; i++)
        ChatItem(
          id: 'm$i',
          seq: i,
          kind: 'text',
          body: {'text': i == 52 ? 'Long answer\n' * 80 : 'Message $i'},
        ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        TalkView(
          feed: feed,
          message: feed.items[39],
          padding: const EdgeInsets.only(top: 64),
          working: false,
          onAnswer: (_, _, _) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final view = tester.state<TalkViewState>(find.byType(TalkView));
    final position = transcriptPosition(tester);
    double top(int i) =>
        tester.getTopLeft(find.byKey(ValueKey('m$i')).first).dy;
    expect(top(40), closeTo(72, 1));
    for (final i in [44, 65, 12]) {
      final start = position.pixels;
      await view.jumpToReply(ReplyTarget('m$i', i));
      await tester.pump();
      expect(position.pixels, start);
      await tester.pump(const Duration(milliseconds: 32));
      expect(position.pixels, i == 12 ? lessThan(start) : greaterThan(start));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(top(i), closeTo(72, 1));
      expect(find.byKey(ValueKey(('reply', 'm$i'))), findsOneWidget);
    }
  });

  testWidgets('reduced motion reveals an offscreen original immediately', (
    tester,
  ) async {
    final feed = _ReplyFeed();
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final view = tester.state<TalkViewState>(find.byType(TalkView));
    expect(find.text('Message 5'), findsNothing);
    await view.jumpToReply(const ReplyTarget('m5', 5));
    await tester.pump();
    expect(find.text('Message 5').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey(('reply', 'm5'))), findsOneWidget);
    expect(transcriptPosition(tester).isScrollingNotifier.value, isFalse);
  });

  testWidgets(
    'legacy quotes match earlier text but a deleted target never redirects to a duplicate',
    (tester) async {
      const target = ReplyTarget('gone', 2);
      final feed = TalkFeed.held('reply', [
        const ChatItem(
          id: 'a',
          seq: 1,
          kind: 'text',
          body: {'text': 'Original'},
        ),
        const ChatItem(
          id: 'old',
          seq: 3,
          kind: 'user',
          body: {'text': '> Original\n\nOld reply'},
        ),
        ChatItem(
          id: 'u${target.key('abcdefghijkl')}',
          seq: 4,
          kind: 'user',
          body: const {'text': '> Original\n\nNew reply'},
        ),
      ]);
      addTearDown(feed.dispose);
      await tester.pumpWidget(
        host(TalkView(feed: feed, working: false, onAnswer: (_, _, _) {})),
      );
      await tester.pumpAndSettle();
      Finder quote(String reply) => find.descendant(
        of: find.ancestor(
          of: find.text(reply),
          matching: find.byType(OutgoingChatBubble),
        ),
        matching: find.text('Original'),
      );
      await tester.tapAt(tester.getCenter(quote('New reply')));
      await tester.pumpAndSettle();
      expect(find.text('Original message unavailable'), findsOneWidget);
      final highlight = find.byKey(const ValueKey(('reply', 'a')));
      expect(highlight, findsNothing);
      await tester.tapAt(tester.getCenter(quote('Old reply')));
      await tester.pump();
      expect(highlight, findsOneWidget);
    },
  );

  testWidgets('tight corners and one mirrored tail follow the last bubble', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final at = DateTime(2026, 12, 21, 14);
    final feed = TalkFeed.held('groups', [
      for (var i = 1; i <= 5; i++)
        ChatItem(
          id: 'm$i',
          at: at,
          seq: i,
          kind: i <= 3 ? 'user' : 'text',
          body: {'text': 'Message $i'},
        ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        TalkView(
          feed: feed,
          working: false,
          onAnswer: (_, _, _) {},
          onToggle: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder frame(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(ChatBubbleFrame),
    );
    Rect bounds(int i) => tester.getRect(frame('Message $i'));
    void check(
      String label, {
      required bool right,
      required bool first,
      required bool last,
    }) {
      final bubble = frame(label);
      final size = tester.getSize(bubble);
      final widget = tester.widget<ChatBubbleFrame>(bubble);
      expect(widget.fill, isNotNull, reason: label);
      expect(
        tester.renderObject<RenderClipPath>(bubble).clipBehavior,
        Clip.none,
      );
      final path = widget.outline(size);
      bool inside(double x, double y) =>
          path.contains(Offset(right ? size.width - x : x, y));
      expect(inside(9, 3), !first, reason: label);
      expect(inside(3, size.height - 1), last, reason: label);
      expect(inside(3, size.height - 10), isFalse, reason: label);
    }

    check('Message 1', right: true, first: true, last: false);
    check('Message 2', right: true, first: false, last: false);
    check('Message 3', right: true, first: false, last: true);
    check('Message 4', right: false, first: true, last: false);
    check('Message 5', right: false, first: false, last: true);
    expect(bounds(2).top - bounds(1).bottom, 2);
    expect(bounds(4).top - bounds(3).bottom, greaterThan(2));
    expect(bounds(5).top - bounds(4).bottom, 2);

    feed.hear({
      'payload': {'id': 'm6', 'at': 0, 'text': 'Live'},
    });
    await tester.pump();
    check('Message 5', right: false, first: false, last: false);
    check('Live ▍', right: false, first: false, last: true);
    expect(tester.getRect(frame('Live ▍')).top - bounds(5).bottom, 2);
    feed.hearItem({
      'id': 'm6',
      'seq': 6,
      'at': at.toIso8601String(),
      'kind': 'text',
      'body': {'text': 'Delivered'},
    });
    await tester.pumpAndSettle();
    expect(find.text('Live ▍'), findsNothing);
    check('Delivered', right: false, first: false, last: true);
  });

  testWidgets('pending photos take the tail until their send is retracted', (
    tester,
  ) async {
    final at = DateTime(2026, 12, 21, 14);
    final feed = TalkFeed.held('photos', [
      ChatItem(
        id: 'u1',
        seq: 1,
        kind: 'user',
        body: const {'text': 'Look'},
        at: at,
      ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(TalkView(feed: feed, working: false, onAnswer: (_, _, _) {})),
    );
    await tester.pumpAndSettle();
    final bubbles = find.byType(ChatBubbleFrame);
    final original = tester.getSize(bubbles);
    expect(tester.widget<ChatBubbleFrame>(bubbles).group.last, isTrue);
    feed.said(
      'Photos',
      'upload',
      at: at,
      files: [
        for (final name in ['a', 'b'])
          {'key': 'photos/$name', 'name': name, 'mime': 'image/jpeg'},
      ],
    );
    await tester.pumpAndSettle();
    final text = find.ancestor(of: find.text('Look'), matching: bubbles);
    expect(tester.getSize(text), original);
    expect(tester.widget<ChatBubbleFrame>(text).group.last, isFalse);
    final photos = tester.widgetList<ChatBubbleFrame>(
      find.descendant(of: find.byType(ChatAttachments), matching: bubbles),
    );
    expect(photos.map((p) => (p.group.first, p.group.last)), [
      (false, false),
      (false, true),
    ]);
    feed.unsaid('upload');
    await tester.pumpAndSettle();
    final single = tester.widget<ChatBubbleFrame>(bubbles);
    expect(single.group.first && single.group.last, isTrue);
  });

  testWidgets('a text bubble can show its message and actions without a feed', (
    tester,
  ) async {
    final taps = <Offset?>[];
    final ChatBubbleMedia media = (
      download: (_) => null,
      video: (_, _) => throw StateError('video'),
      known: (String _) => null,
      load: (String key, {bool refresh = false, int? bytes}) =>
          throw StateError(key),
    );
    await tester.pumpWidget(
      host(
        IncomingChatBubble(
          media: media,
          text: '**Ready**',
          at: DateTime(2026, 12, 21, 14),
          onActions: (tap) => taps.add(tap.position),
        ),
      ),
    );
    expect(find.text('Ready', findRichText: true), findsOneWidget);
    final point =
        tester.getTopLeft(find.text('Ready', findRichText: true)) +
        const Offset(4, 6);
    await tester.tapAt(point);
    expect(taps, [point]);
  });

  testWidgets('plain and quoted messages shrink together in split view', (
    tester,
  ) async {
    final ChatBubbleMedia media = (
      download: (_) => null,
      video: (_, _) => throw StateError('video'),
      known: (String _) => null,
      load: (String key, {bool refresh = false, int? bytes}) =>
          throw StateError(key),
    );
    final messages = Column(
      children: [
        OutgoingChatBubble(media: media, text: 'Question'),
        IncomingChatBubble(media: media, text: '> Quoted\n\nAnswer'),
      ],
    );
    for (final wide in [false, true]) {
      await tester.pumpWidget(host(Desk(wide: wide, child: messages)));
      for (final text in ['Question', 'Quoted', 'Answer']) {
        final style = tester.widget<Text>(find.text(text)).style!;
        expect(style.fontSize, wide ? 14 : 15);
      }
    }
  });

  testWidgets('upload progress stays over the photo until accepted', (
    tester,
  ) async {
    final transfer = ChatTransfer()..value = (bytes: 131072, total: 1992294);
    final progress = ChatUpload()
      ..transfer = transfer
      ..value = 0;
    addTearDown(progress.dispose);
    final loading = Completer<ChatPhoto>();
    await tester.pumpWidget(
      host(
        ChatAttachments(
          media: (
            download: (_) => null,
            video: (_, _) => throw StateError('video'),
            known: (_) => null,
            load: (key, {bool refresh = false, int? bytes}) => loading.future,
          ),
          uploaded: progress,
          files: const [
            {
              'key': 'chat/photo.jpg',
              'name': 'photo.jpg',
              'mime': 'image/jpeg',
            },
          ],
        ),
      ),
    );
    final icon = find.byType(CircularProgressIndicator);
    String? label() =>
        tester.widget<CircularProgressIndicator>(icon).semanticsLabel;
    expect(label(), 'Uploading 1/1…');
    expect(find.text('128.0 KB / 1.9 MB'), findsOneWidget);
    final spin = find
        .ancestor(of: icon, matching: find.byType(RotationTransition))
        .first;
    final turns = tester.widget<RotationTransition>(spin).turns;
    final start = turns.value;
    await tester.pump(const Duration(milliseconds: 220));
    expect(turns.value, greaterThan(start));
    expect(
      tester.widget<CircularProgressIndicator>(icon).value,
      closeTo(131072 / 1992294, .00001),
    );
    transfer.value = (bytes: 1048576, total: 2097152);
    await tester.pump();
    expect(find.text('1.0 MB / 2.0 MB'), findsOneWidget);
    expect(tester.widget<CircularProgressIndicator>(icon).value, .5);
    expect(
      tester.getCenter(icon),
      tester.getCenter(find.byIcon(Icons.close_rounded)),
    );
    expect(find.text('Uploading 1/1…'), findsNothing);
    expect(
      tester
          .getRect(find.byType(ChatAttachments))
          .contains(tester.getCenter(icon)),
      isTrue,
    );
    transfer.value = (bytes: 1350000, total: 1363148);
    await tester.pump();
    expect(find.text('1.3 MB / 1.3 MB'), findsNothing);
    expect(find.text('99%'), findsOneWidget);
    expect(label(), 'Uploading 1/1…');
    transfer.value = (bytes: 1363148, total: 1363148);
    await tester.pump();
    expect(find.text('1.3 MB / 1.3 MB'), findsNothing);
    expect(find.text('Confirming upload…'), findsOneWidget);
    expect(label(), 'Confirming upload…');
    expect(tester.widget<CircularProgressIndicator>(icon).value, lessThan(1));
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    progress.transfer = null;
    progress.value = 1;
    await tester.pump();
    expect(label(), 'Sending…');
    expect(find.text('Confirming upload…'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.text('Sending…'), findsNothing);
    progress.value = null;
    await tester.pump();
    expect(icon, findsNothing);
  });

  testWidgets('reduced motion keeps file upload progress still', (
    tester,
  ) async {
    final transfer = ChatTransfer()..value = (bytes: 131072, total: 1992294);
    final progress = ChatUpload()
      ..transfer = transfer
      ..value = 0;
    addTearDown(progress.dispose);
    await tester.pumpWidget(
      host(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            disableAnimations: true,
          ),
          child: ChatAttachments(
            media: (
              download: (_) => null,
              video: (_, _) => throw StateError('video'),
              known: (_) => null,
              load: (key, {bool refresh = false, int? bytes}) =>
                  throw StateError(key),
            ),
            uploaded: progress,
            files: const [
              {'key': 'chat/video', 'name': 'clip.mp4', 'mime': 'video/mp4'},
            ],
          ),
        ),
      ),
    );
    final icon = find.byType(CircularProgressIndicator);
    final spin = find
        .ancestor(of: icon, matching: find.byType(RotationTransition))
        .first;
    final turns = tester.widget<RotationTransition>(spin).turns;
    await tester.pump(const Duration(milliseconds: 220));
    expect(turns.value, 0);
    expect(find.text('128.0 KB / 1.9 MB'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(transfer.check, throwsA(isA<ChatTransferCancelled>()));
    expect(find.text('Uploading 1/1…'), findsNothing);
    progress.value = null;
    await tester.pump();
    expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);
    expect(find.byIcon(Icons.play_circle_outline), findsOneWidget);
  });

  testWidgets('an attached photo reloads when its host cache changes', (
    tester,
  ) async {
    final reads = <String>[];
    ChatBubbleMedia media(String name) => (
      download: (_) => null,
      video: (_, _) => throw StateError('video'),
      known: (_) => null,
      load: (key, {bool refresh = false, int? bytes}) {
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

  testWidgets('a phone tool bubble keeps its width and corners as it folds', (
    tester,
  ) async {
    final feed = TalkFeed.held('tools', [
      for (var i = 0; i < 2; i++)
        ChatItem(
          id: 'tool$i',
          seq: i,
          kind: 'tool',
          at: DateTime(2026, 12, 26, 0, 19),
          body: {'name': 'Shell', 'line': 'Command $i', 'done': true},
        ),
      const ChatItem(
        id: 'reply',
        seq: 2,
        kind: 'text',
        body: {'text': 'Finished.'},
      ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        TalkView(
          feed: feed,
          working: false,
          padding: const EdgeInsets.only(bottom: 200),
          onAnswer: (_, _, _) {},
          onToggle: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final header = find.text('Ran 2 tools');
    Finder frame(Finder child) =>
        find.ancestor(of: child, matching: find.byType(ChatBubbleFrame));

    final width = tester.getSize(frame(header)).width;
    final time = find.text('12:19 AM');
    final timeRight = tester.getTopRight(time).dx;

    void checkShape() {
      final head = tester.getRect(frame(header));
      expect(head.width, closeTo(width, .01));
      expect(tester.getTopRight(time).dx, closeTo(timeRight, .01));
      final bottom =
          tester.getTopLeft(frame(find.text('Finished.'))).dy -
          ChatBubbleFrame.gap;
      // This point moves from the last tool into the header as the
      // visible part of each row gets shorter than the corner radius.
      final point = Offset(head.right - 5, bottom - 4);
      final parts = tester.renderObjectList<RenderClipPath>(
        find.byType(ChatBubbleFrame),
      );
      final box = parts.singleWhere(
        (box) => (Offset.zero & box.size).contains(box.globalToLocal(point)),
      );
      final clip = box.clipper!.getClip(box.size);
      final local = box.globalToLocal(point);
      expect(clip.contains(local), isFalse);
      expect(clip.contains(local.translate(-4, 0)), isTrue);
    }

    int rowCount() => tester
        .widgetList<SliverList>(find.byWidgetPredicate((w) => w is SliverList))
        .fold(0, (total, list) => total + list.delegate.estimatedChildCount!);

    checkShape();
    expect(rowCount(), 2);
    for (var i = 0; i < 2; i++) {
      await tester.tap(header);
      await tester.pump();
      checkShape();
      for (final ms in [8, 24, 48, 80, 20]) {
        await tester.pump(Duration(milliseconds: ms));
        checkShape();
      }
      await tester.pumpAndSettle();
      checkShape();
      expect(rowCount(), i == 0 ? 3 : 2);
    }
  });

  testWidgets(
    'collapsed Linux tool summaries fit short runs and cap long previews',
    (tester) async {
      const longName = 'an_extremely_long_tool_name_that_requires_truncation';
      ChatItem tool(int seq, String name, String detail) => ChatItem(
        id: 'tool$seq',
        seq: seq,
        kind: 'tool',
        body: {'name': name, 'line': detail, 'done': true},
      );
      final feed = TalkFeed.held('tools', [
        tool(1, 'ls', 'List first'),
        tool(2, 'ls', 'List second'),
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
        Builder(
          builder: (context) => MediaQuery(
            // Ahem's glyphs are wider than the Linux UI font.
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(0.8)),
            child: Desk(
              wide: wide,
              child: TalkView(
                feed: feed,
                working: false,
                onAnswer: (_, _, _) {},
              ),
            ),
          ),
        ),
      );
      Finder card(Finder label) => find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.chatCards,
        ),
      );
      RenderParagraph paragraph(Finder text) => tester.renderObject(
        find.descendant(of: text, matching: find.byType(RichText)),
      );

      await tester.pumpWidget(transcript(wide: true));
      await tester.pumpAndSettle();
      final shortPreview = find.text('ls ×2');
      final longPreview = find.text('$longName ×2');
      final short = card(shortPreview);
      final long = card(longPreview);
      final longCount = find.descendant(
        of: long,
        matching: find.text('Ran 2 tools'),
      );
      const maxWidth = 240.0;
      expect(tester.getRect(short).left, 16);
      expect(tester.getRect(long).left, 16);
      expect(tester.getSize(short).width, lessThan(maxWidth));
      expect(tester.getSize(long).width, closeTo(maxWidth, 0.1));
      expect(paragraph(shortPreview).didExceedMaxLines, isFalse);
      expect(paragraph(longPreview).didExceedMaxLines, isTrue);
      expect(paragraph(longPreview).overflow, TextOverflow.ellipsis);
      expect(paragraph(longCount).didExceedMaxLines, isFalse);
      expect(
        tester.getRect(longCount).right,
        lessThan(tester.getRect(long).right),
      );
      expect(
        find.descendant(
          of: long,
          matching: find.byIcon(Icons.keyboard_arrow_right_rounded),
        ),
        findsOneWidget,
      );

      tester.view.physicalSize = const Size(1800, 780);
      await tester.pumpAndSettle();
      expect(tester.getSize(long).width, closeTo(maxWidth, 0.1));

      tester.view.physicalSize = const Size(380, 780);
      await tester.pumpAndSettle();
      expect(tester.getRect(long).left, 16);
      expect(tester.getSize(long).width, closeTo(158, 0.1));
      expect(paragraph(longCount).didExceedMaxLines, isFalse);
      expect(
        tester.getRect(longCount).right,
        lessThan(tester.getRect(long).right),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(long);
      await tester.pumpAndSettle();
      expect(find.text('Long tool first'), findsOneWidget);
      expect(find.text('Long tool second'), findsOneWidget);
      expect(tester.getSize(long).width, 348);
      await tester.tap(longCount);
      await tester.pumpAndSettle();
      expect(tester.getSize(long).width, closeTo(158, 0.1));

      await tester.pumpWidget(transcript(wide: false));
      await tester.pumpAndSettle();
      expect(find.text('Ran 2 tools'), findsNWidgets(2));
      expect(tester.getSize(card(shortPreview)).width, closeTo(348 * .94, .1));
      expect(tester.getSize(card(longPreview)).width, closeTo(348 * .94, .1));
      await tester.tap(longPreview);
      await tester.pumpAndSettle();
      expect(paragraph(find.text(longName).first).didExceedMaxLines, isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('a quoted tool leads to the head even after older tools load', (
    tester,
  ) async {
    const target = ReplyTarget('tool2', 2);
    final feed = TalkFeed.held('run-reply', [
      for (final seq in [1, 2, 3])
        ChatItem(
          id: 'tool$seq',
          seq: seq,
          kind: 'tool',
          body: const {'name': 'Read', 'done': true},
        ),
      ChatItem(
        id: 'u${target.key('0123456789ab')}',
        seq: 4,
        kind: 'user',
        body: const {'text': '> Ran 2 tools · Read ×2\n\nReply'},
      ),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(TalkView(feed: feed, working: false, onAnswer: (_, _, _) {})),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('Ran 2 tools · Read ×2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(('reply', 'tool1'))), findsOneWidget);
    expect(find.text('Ran 3 tools'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a run totals the whole patch and opens each file separately', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final feed = TalkFeed.held('patch', [
      const ChatItem(
        id: 'r',
        seq: 1,
        kind: 'tool',
        body: {'name': 'Read', 'done': true, 'line': 'file'},
      ),
      ChatItem(
        id: 'e',
        seq: 2,
        kind: 'tool',
        at: DateTime(2026, 12, 26, 14, 32),
        body: {
          'name': 'Edit',
          'done': true,
          'line': 'a.dart, b.dart',
          'detail': 'legacy',
          'edits': [
            {
              'path': 'a.dart',
              'added': 2,
              'removed': 1,
              'patch': '@@ -42 +42 @@\n-old\n+new\n+${'long ' * 60}',
            },
            {
              'path': 'b.dart',
              'added': 100,
              'removed': 0,
              'patch': '@@ -0 +1 @@\n+first\n…',
            },
          ],
        },
      ),
      const ChatItem(id: 'done', seq: 3, kind: 'text', body: {'text': 'Done'}),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      host(
        TalkView(
          feed: feed,
          working: false,
          onAnswer: (_, _, _) {},
          padding: const EdgeInsets.only(bottom: 260),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('+102'), findsNWidgets(2));
    expect(find.text('-1'), findsNWidgets(2));
    expect(find.text('a.dart'), findsNothing);
    await tester.tap(find.text('Changes'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatDiff), findsNWidgets(2));
    expect(find.text('42  +  new'), findsOneWidget);
    expect(find.text('1  +  first'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Changes'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatDiff), findsNWidgets(2));
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.text('a.dart'), findsNothing);
    await tester.tap(find.text('Ran 2 tools'));
    await tester.pumpAndSettle();
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('+100'), findsOneWidget);
    expect(find.byType(ChatDiff), findsNothing);
    final path = find.text('a.dart');
    final top = tester.getTopLeft(path).dy;
    await tester.tap(path);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(path).dy, closeTo(top, 1));
    expect(find.text('42  -  old'), findsOneWidget);
    expect(find.text('42  +  new'), findsOneWidget);
    expect(find.text('legacy'), findsNothing);
    final left = tester.getTopLeft(find.text('42  +  new')).dx;
    await tester.drag(find.byType(ChatDiff), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('42  +  new')).dx, lessThan(left));
    await tester.tap(find.text('b.dart'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatDiff), findsNWidgets(2));
    expect(find.text('1  +  first'), findsOneWidget);
    await tester.tap(path);
    await tester.pumpAndSettle();
    expect(find.byType(ChatDiff), findsOneWidget);
    expect(find.text('1  +  first'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a narrow pane keeps long edit counts beside the timestamp',
    (tester) async {
      tester.view.physicalSize = const Size(380, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final feed = TalkFeed.held('narrow', [
        const ChatItem(
          id: 'r',
          seq: 1,
          kind: 'tool',
          body: {'name': 'Read', 'done': true, 'line': 'file'},
        ),
        ChatItem(
          id: 'e',
          seq: 2,
          kind: 'tool',
          at: DateTime(2026, 12, 26, 14, 32),
          body: {
            'name': 'Edit',
            'done': true,
            'edits': [
              {
                'path': '/home/example/long/path/to/lib/widgets/chat_diff.dart',
                'added': 12345,
                'removed': 67890,
                'patch': '@@ -1 +1 @@\n-old\n+new\n…',
              },
            ],
          },
        ),
        const ChatItem(
          id: 'done',
          seq: 3,
          kind: 'text',
          body: {'text': 'Done'},
        ),
      ]);
      addTearDown(feed.dispose);
      await tester.pumpWidget(
        host(
          Desk(
            wide: true,
            child: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('+12345'), findsNWidgets(2));
      expect(find.text('-67890'), findsNWidgets(2));
      expect(tester.getSize(find.byTooltip('Changes')).height, greaterThan(0));
      await tester.tap(find.text('Changes'));
      await tester.pumpAndSettle();
      expect(find.text('1  +  new'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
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

class _ReplyFeed extends TalkFeed {
  final page = Completer<void>();

  _ReplyFeed()
    : super.held('reply', [
        for (var i = 2; i <= 80; i++)
          ChatItem(
            id: 'm$i',
            seq: i,
            kind: 'text',
            body: {'text': 'Message $i'},
          ),
      ]);

  @override
  bool reaches({int? seq, DateTime? since}) => page.isCompleted;

  @override
  Future<bool> loadOlderForReply() async {
    await page.future;
    hearItem({
      'id': 'source',
      'seq': 1,
      'kind': 'text',
      'body': {'text': 'Original'},
    });
    return true;
  }
}
