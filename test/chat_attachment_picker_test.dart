import 'dart:convert';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/chat_attachment_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('caldo/attachments');
  final s = S.forCode('en');

  Future<void> show(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) platform,
    ValueChanged<Picked?> onPick,
  ) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, platform);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  onPick(await showChatAttachmentPicker(context)),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Finder tile(String id) => find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == '$id.jpg',
  );

  // The round mark in a photo's corner, or in the open photo's head.
  Finder markIn(Finder of) => find.descendant(
    of: of,
    matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == s.select,
    ),
  );

  Map<String, Object> galleryOf(List<String> ids, {String access = 'full'}) => {
    'access': access,
    'photos': [
      for (final id in ids) {'id': id, 'name': '$id.jpg'},
    ],
    'more': false,
  };

  Map<String, Object> photo(String id) => {
    'file': '$id/photo.jpg',
    'name': '$id.jpg',
    'mime': 'image/jpeg',
    'size': 120,
  };

  testWidgets('gallery attaches only the confirmed photos in selection order', (
    tester,
  ) async {
    List<String>? copied;
    Picked? picked;
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf(['1', '2', '3']);
        case 'galleryPick':
          copied = List<String>.from(call.arguments['ids'] as List);
          return {'attached': copied!.map(photo).toList()};
        default:
          return null;
      }
    }, (result) => picked = result);
    final heading = find.text(s.attachmentGallery);
    final collapsedAt = tester.getTopLeft(heading).dy;
    await tester.drag(heading, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, lessThan(collapsedAt));

    for (final id in ['2', '3', '2', '1']) {
      await tester.tap(markIn(tile(id)));
      await tester.pumpAndSettle();
    }

    expect(copied, isNull);
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pumpAndSettle();
    expect(copied, ['3', '1']);
    expect(picked?.attached.map((a) => a.name), ['3.jpg', '1.jpg']);
  });

  testWidgets('files can still be attached when gallery access is denied', (
    tester,
  ) async {
    final methods = <String>[];
    Picked? picked;
    await show(tester, (call) async {
      methods.add(call.method);
      switch (call.method) {
        case 'galleryPage':
          return {'access': 'none', 'photos': [], 'more': false};
        case 'pick':
          expect(call.arguments['from'], 'files');
          return {
            'attached': [photo('file')],
          };
        default:
          return null;
      }
    }, (result) => picked = result);

    expect(methods, ['galleryPage']);
    expect(find.text(s.attachmentPhotoAccess), findsOneWidget);
    expect(find.text(s.attachmentBrowsePhotos), findsNothing);
    await tester.tap(find.text(s.attachmentPhotoAccess));
    await tester.pumpAndSettle();
    expect(methods, ['galleryPage', 'galleryAccess', 'galleryPage']);

    await tester.tap(find.text(s.attachFile));
    await tester.pumpAndSettle();
    expect(picked?.attached.single.name, 'file.jpg');
  });
  testWidgets('a tap opens a photo, its mark or a long press picks it', (
    tester,
  ) async {
    final asked = <Object?>[];
    List<String>? copied;
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf(['1', '2', '3']);
        case 'galleryImage':
          asked.add(call.arguments['id']);
          // Nothing to decode in a widget test: the viewer shows it broken.
          return null;
        case 'galleryPick':
          copied = List<String>.from(call.arguments['ids'] as List);
          return {'attached': copied!.map(photo).toList()};
        default:
          return null;
      }
    }, (_) {});

    await tester.tap(tile('2'));
    await tester.pumpAndSettle();
    final viewer = find.byType(Dialog);
    expect(asked, ['2']);
    expect(find.descendant(of: viewer, matching: find.text('2.jpg')), findsOne);
    expect(find.textContaining(s.chatAttachFiles), findsNothing);

    await tester.tap(markIn(viewer));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: markIn(viewer), matching: find.text('1')),
      findsOne,
    );
    await tester.tap(
      find.descendant(of: viewer, matching: find.byType(BackButton)),
    );
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);

    await tester.longPress(tile('3'));
    await tester.pumpAndSettle();
    expect(asked, ['2']);
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pumpAndSettle();
    expect(copied, ['2', '3']);
  });

  testWidgets(
    'Android\'s own photo picker only where the gallery can\'t read',
    (tester) async {
      await show(
        tester,
        (call) async => call.method == 'galleryPage'
            ? galleryOf(['1'], access: 'full')
            : null,
        (_) {},
      );
      expect(find.text(s.attachmentBrowsePhotos), findsNothing);
      Navigator.of(tester.element(tile('1'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('caldo/attachments'),
        (call) async => call.method == 'galleryPage'
            ? galleryOf([], access: 'unsupported')
            : null,
      );
      await tester.pumpAndSettle();
      expect(find.text(s.attachmentBrowsePhotos), findsOne);
    },
  );

  testWidgets('a photo scrolled back to is not read from the phone again', (
    tester,
  ) async {
    // A PNG of one pixel.
    final pixel = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAwS2OUAAAAABJRU5ErkJggg==',
    );
    final asked = <String, int>{};
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf(ids);
        case 'galleryThumbnail':
          final id = call.arguments['id'] as String;
          asked[id] = (asked[id] ?? 0) + 1;
          return pixel;
        default:
          return null;
      }
    }, (_) {});
    expect(asked['0'], 1);
    final grid = find.byType(CustomScrollView);
    for (var i = 0; i < 6; i++) {
      await tester.drag(grid, const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    expect(tile('0'), findsNothing);
    for (var i = 0; i < 8; i++) {
      await tester.drag(grid, const Offset(0, 400));
      await tester.pumpAndSettle();
    }
    expect(tile('0'), findsOne);
    expect(asked.values.toSet(), {1});
  });

  testWidgets('letting a photo go numbers those picked after it again', (
    tester,
  ) async {
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    Finder numberIn(String id, String number) =>
        find.descendant(of: markIn(tile(id)), matching: find.text(number));
    for (final id in ['2', '3', '1']) {
      await tester.tap(markIn(tile(id)));
      await tester.pump();
    }
    expect(numberIn('3', '2'), findsOne);
    expect(numberIn('1', '3'), findsOne);
    await tester.tap(markIn(tile('2')));
    await tester.pump();
    expect(numberIn('2', '1'), findsNothing);
    expect(numberIn('3', '1'), findsOne);
    expect(numberIn('1', '2'), findsOne);
    expect(find.text('${s.chatAttachFiles} (2)'), findsOne);
  });
}
