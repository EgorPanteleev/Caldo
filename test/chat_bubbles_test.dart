import 'dart:async';

import 'package:caldo/services/chat_photos.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/chat_bubbles.dart';
import 'package:caldo/widgets/chat_tool_rows.dart';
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
