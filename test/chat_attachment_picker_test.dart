import 'dart:ui' show SemanticsRole;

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
    tester.view.padding = const FakeViewPadding(bottom: 24);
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

  Map<String, Object> photo(String id) => {
    'file': '$id/photo.jpg',
    'name': '$id.jpg',
    'mime': 'image/jpeg',
    'size': 120,
  };

  Finder tile(String id) => find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == '$id.jpg',
  );

  Finder tab(String label, {required bool selected}) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.role == SemanticsRole.tab &&
          widget.properties.selected == selected,
    ),
  );

  Finder selectedTab(String label) => tab(label, selected: true);

  testWidgets('gallery attaches only the confirmed photos in selection order', (
    tester,
  ) async {
    List<String>? copied;
    Picked? picked;
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return {
            'access': 'full',
            'photos': [
              for (final id in ['1', '2', '3']) {'id': id, 'name': '$id.jpg'},
            ],
            'more': false,
          };
        case 'galleryPick':
          copied = List<String>.from(call.arguments['ids'] as List);
          return {'attached': copied!.map(photo).toList()};
        default:
          return null;
      }
    }, (result) => picked = result);
    expect(selectedTab(s.attachmentGallery), findsOneWidget);
    expect(find.text(s.attachmentBrowseFiles), findsNothing);
    expect(tile('1'), findsOneWidget);
    final heading = find.text(s.chatAttachFiles);
    final collapsedAt = tester.getTopLeft(heading).dy;
    await tester.drag(heading, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, lessThan(collapsedAt));

    for (final id in ['2', '3', '2', '1']) {
      await tester.tap(tile(id));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text(s.chatFiles));
    await tester.pumpAndSettle();
    expect(selectedTab(s.chatFiles), findsOneWidget);
    expect(find.text(s.attachmentBrowseFiles), findsOneWidget);
    expect(find.byTooltip(s.attachmentBrowsePhotos), findsNothing);
    expect(tile('3'), findsNothing);

    await tester.tap(find.text(s.attachmentGallery));
    await tester.pumpAndSettle();
    expect(selectedTab(s.attachmentGallery), findsOneWidget);
    expect(tile('3'), findsOneWidget);
    expect(copied, isNull);
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pumpAndSettle();
    expect(copied, ['3', '1']);
    expect(picked?.attached.map((a) => a.name), ['3.jpg', '1.jpg']);
  });

  testWidgets('tabs float over the grid and the last photo scrolls clear', (
    tester,
  ) async {
    await show(tester, (call) async {
      if (call.method != 'galleryPage') return null;
      return {
        'access': 'full',
        'photos': [
          for (var id = 1; id <= 29; id++) {'id': '$id', 'name': '$id.jpg'},
        ],
        'more': false,
      };
    }, (_) {});
    final gallery = selectedTab(s.attachmentGallery);
    final tabs = tester.getRect(gallery);
    final otherTab = tester.getRect(tab(s.chatFiles, selected: false));
    final highlight = tester.getRect(
      find.descendant(of: gallery, matching: find.byType(Ink)),
    );
    final viewport = tester.getRect(find.byType(CustomScrollView));
    expect(tabs.width + otherTab.width, greaterThan(viewport.width * 0.9));
    expect(tabs.height, 48);
    expect(highlight.center, tabs.center);
    expect(highlight.width, lessThan(tabs.width / 2));
    expect(highlight.height, lessThan(tabs.height));
    expect(tabs.bottom, lessThan(viewport.bottom));
    expect(viewport.bottom, 676);

    await tester.drag(find.text(s.chatAttachFiles), const Offset(0, -280));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      tile('29'),
      240,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(gallery), tabs);
    expect(tester.getBottomLeft(tile('29')).dy, lessThan(tabs.top));
    await tester.tap(tile('29'));
    await tester.pumpAndSettle();
    expect(find.text('${s.chatAttachFiles} (1)'), findsOneWidget);
  });

  testWidgets('files can still be attached when gallery access is denied', (
    tester,
  ) async {
    final methods = <String>[];
    var filePicks = 0;
    Picked? picked;
    await show(tester, (call) async {
      methods.add(call.method);
      switch (call.method) {
        case 'galleryPage':
          return {'access': 'none', 'photos': [], 'more': false};
        case 'pick':
          expect(call.arguments['from'], 'files');
          if (filePicks++ == 0) return null;
          return {
            'attached': [photo('file')],
          };
        default:
          return null;
      }
    }, (result) => picked = result);

    expect(methods, ['galleryPage']);
    expect(find.text(s.attachmentPhotoAccess), findsOneWidget);
    expect(find.text(s.attachmentBrowsePhotos), findsOneWidget);
    await tester.tap(find.text(s.attachmentPhotoAccess));
    await tester.pumpAndSettle();
    expect(methods, ['galleryPage', 'galleryAccess', 'galleryPage']);

    await tester.tap(find.text(s.chatFiles));
    await tester.pumpAndSettle();
    expect(methods, ['galleryPage', 'galleryAccess', 'galleryPage']);
    expect(find.text(s.attachmentPhotoAccess), findsNothing);
    expect(find.text(s.attachmentBrowsePhotos), findsNothing);

    final browseFiles = find.text(s.attachmentBrowseFiles);
    await tester.tap(browseFiles);
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(browseFiles, findsOneWidget);

    await tester.tap(browseFiles);
    await tester.pumpAndSettle();
    expect(picked?.attached.single.name, 'file.jpg');
  });
}
