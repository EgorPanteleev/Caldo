import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/chat_transfer.dart';
import 'package:caldo/widgets/chat_video.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/chat_attachment_picker.dart';
import 'package:caldo/widgets/gallery_camera.dart';
import 'package:caldo/widgets/gallery_header.dart';
import 'package:caldo/widgets/gallery_placeholder.dart';
import 'package:caldo/widgets/gallery_video.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

void main() {
  setUpAll(() => initializeDateFormatting());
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

  final heading = find.byKey(chatGalleryHeaderKey);

  Future<void> expand(WidgetTester tester) async {
    await tester.drag(heading, Offset(0, -tester.getTopLeft(heading).dy));
    await tester.pumpAndSettle();
  }

  Finder tile(String id, {bool skipOffstage = true}) => find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == '$id.jpg',
    skipOffstage: skipOffstage,
  );

  // The round mark in a photo's corner, or in the open photo's head.
  Finder markIn(Finder of) => find.descendant(
    of: of,
    matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == s.select,
    ),
  );

  Future<void> expectContinuousReturn(
    WidgetTester tester,
    ScrollController controller,
  ) async {
    final expanded = tester.getTopLeft(heading).dy;
    expect(controller.offset, greaterThan(0));
    for (var i = 0; i < 80 && controller.offset > 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, 0);
    // The frame that reaches the first row also moves the sheet.
    expect(tester.getTopLeft(heading).dy, greaterThan(expanded));
  }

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

  Future<void> openFromTile(WidgetTester tester, Finder tile) async {
    final source = tester.getRect(tile);
    final flight = find.byKey(const ValueKey('gallery-media-flight'));
    await tester.tap(tile);
    await tester.pump();
    expect(tester.getRect(flight), source);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(flight).width, greaterThan(source.width));
    expect(tester.getRect(flight).center, isNot(source.center));
    await tester.pumpAndSettle();
    expect(flight, findsNothing);
  }

  testWidgets('only full height shows the Gallery controls', (tester) async {
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(['1']) : null,
      (_) {},
    );

    void expectHandle() {
      expect(find.byType(GalleryHandle), findsOne);
      expect(find.byType(GalleryHeader), findsNothing);
      expect(find.text(s.attachmentGallery), findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.byTooltip(s.chatMore), findsNothing);
    }

    expectHandle();
    expect(tester.getTopLeft(tile('1')).dy - tester.getTopLeft(heading).dy, 24);
    await tester.drag(heading, const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, inExclusiveRange(0, 252));
    expectHandle();

    final drag = await tester.startGesture(tester.getCenter(heading));
    await drag.moveBy(const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(find.byType(GalleryHandle), findsNothing);
    expect(find.text(s.attachmentGallery), findsOne);
    expect(find.byTooltip('Back'), findsOne);
    expect(find.byTooltip(s.chatMore), findsOne);
    await drag.moveBy(const Offset(0, 12));
    await tester.pump();
    expectHandle();
    await drag.cancel();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expectHandle();
  });

  testWidgets('the gallery fits above an open keyboard and follows it down', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(['1']) : null,
      (_) {},
    );
    final footer = find.text(s.attachFile);
    final grid = find.byKey(chatGalleryGridKey);
    expect(tester.getBottomLeft(footer).dy, lessThan(340));
    expect(tester.getSize(grid).height, greaterThan(200));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(footer).dy, greaterThan(640));
  });

  testWidgets('a keyboard resize can hide the header during album selection', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf([
            call.arguments['bucket'] == '42' ? 'saved' : 'recent',
          ]);
        case 'galleryAlbums':
          return [
            {'name': 'Saved', 'cover': 'saved', 'count': 1, 'bucket': '42'},
          ];
      }
      return null;
    }, (_) {});
    await expand(tester);
    await tester.tap(find.text(s.attachmentGallery));
    await tester.pumpAndSettle();
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byType(GalleryHandle), findsOne);
    await tester.tap(find.text('Saved'));
    await tester.pumpAndSettle();
    expect(tile('saved'), findsOne);
    expect(tile('recent'), findsNothing);
  });

  testWidgets(
    'album covers and counts open real filters without losing picks',
    (tester) async {
      final reads = <String>{};
      final pages = <Map>[];
      List<String>? copied;
      await show(tester, (call) async {
        switch (call.method) {
          case 'galleryPage':
            pages.add(call.arguments as Map);
            return galleryOf(switch (call.arguments['bucket']) {
              '-45' => ['62', '63'],
              _ => call.arguments['videos'] == true ? ['video:77'] : ['1', '2'],
            }, access: 'partial');
          case 'galleryAlbums':
            return [
              {'name': '', 'cover': '1', 'count': 3027},
              {'name': '', 'cover': 'video:77', 'count': 169, 'videos': true},
              {
                'name': 'Screenshots',
                'cover': '62',
                'count': 869,
                'bucket': '-45',
              },
            ];
          case 'galleryThumbnail':
            if (call.arguments['side'] == 32) {
              reads.add(call.arguments['id'] as String);
            }
            return null;
          case 'galleryPick':
            copied = List<String>.from(call.arguments['ids'] as List);
            return null;
        }
        return null;
      }, (_) {});
      final title = find.text(s.attachmentGallery);
      await tester.tap(markIn(tile('1')));
      await tester.pumpAndSettle();
      await expand(tester);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.text(s.attachmentAllMedia), findsOne);
      expect(find.text('3027'), findsOne);
      expect(find.text('169'), findsOne);
      expect(find.text('869'), findsOne);
      expect(reads, {'1', 'video:77', '62'});
      await tester.tap(find.text('Screenshots'));
      await tester.pumpAndSettle();
      expect(pages.last, {'offset': 0, 'bucket': '-45'});
      expect(tile('1'), findsNothing);
      expect(tile('62'), findsOne);
      await tester.tap(markIn(tile('62')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Screenshots'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachmentAllVideos));
      await tester.pumpAndSettle();
      expect(pages.last, {'offset': 0, 'videos': true});
      await tester.tap(markIn(tile('video:77')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachmentAllVideos));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachmentAllMedia));
      await tester.pumpAndSettle();
      expect(pages.last, {'offset': 0});
      expect(title, findsOne);
      await tester.tap(find.text('${s.chatAttachFiles} (3)'));
      await tester.pumpAndSettle();
      expect(copied, ['1', '62', 'video:77']);
    },
  );

  testWidgets(
    'a late page from the previous album cannot replace the new grid',
    (tester) async {
      final latePage = Completer<Object?>();
      int? offset;
      await show(tester, (call) async {
        switch (call.method) {
          case 'galleryPage':
            if (call.arguments['bucket'] == '42') return galleryOf(['saved']);
            if (call.arguments['offset'] == 0) {
              return {
                ...galleryOf(List.generate(30, (i) => '$i')),
                'more': true,
              };
            }
            offset = call.arguments['offset'] as int;
            return latePage.future;
          case 'galleryAlbums':
            return [
              {'name': 'Saved', 'cover': 'saved', 'count': 1, 'bucket': '42'},
            ];
        }
        return null;
      }, (_) {});
      await expand(tester);
      final grid = tester.widget<CustomScrollView>(
        find.byKey(chatGalleryGridKey),
      );
      grid.controller!.jumpTo(grid.controller!.position.maxScrollExtent);
      await tester.pump();
      expect(offset, 30);
      await tester.tap(find.text(s.attachmentGallery));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Saved'));
      await tester.pumpAndSettle();
      latePage.complete(galleryOf(['stale']));
      await tester.pumpAndSettle();
      expect(grid.controller!.offset, 0);
      expect(tile('saved'), findsOne);
      expect(tile('stale'), findsNothing);
    },
  );

  testWidgets('expanded Gallery tracks the month while dragging the edge', (
    tester,
  ) async {
    await show(tester, (call) async {
      if (call.method != 'galleryPage') return null;
      return {
        'access': 'full',
        'more': false,
        'photos': [
          for (var i = 0; i < 60; i++)
            {
              'id': '$i',
              'name': '$i.jpg',
              'dateMs': DateTime(
                2026,
                i < 15 ? 12 : 11,
                12,
              ).millisecondsSinceEpoch,
            },
        ],
      };
    }, (_) {});
    await expand(tester);
    expect(find.text('December 2026'), findsOne);
    expect(
      tester.getCenter(find.byIcon(Icons.arrow_drop_down)).dx,
      greaterThan(180),
    );
    await tester.dragFrom(
      tester.getCenter(find.byIcon(Icons.unfold_more)),
      const Offset(0, 360),
    );
    await tester.pumpAndSettle();
    expect(find.text('November 2026'), findsOne);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.unfold_more), findsNothing);
  });

  testWidgets('gallery overflow opens the system media picker', (tester) async {
    var browsed = false;
    await show(tester, (call) async {
      if (call.method == 'galleryPage') return galleryOf(['1']);
      if (call.method == 'pick') {
        expect(call.arguments['from'], 'media');
        browsed = true;
      }
      return null;
    }, (_) {});
    await expand(tester);
    await tester.tap(find.byTooltip(s.chatMore));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.attachmentBrowsePhotos));
    await tester.pumpAndSettle();
    expect(browsed, isTrue);
    expect(find.text(s.attachmentGallery), findsOne);
  });

  testWidgets('chat video waits for a complete download before playing', (
    tester,
  ) async {
    final oldPlatform = VideoPlayerPlatform.instance;
    final player = _GalleryPlayer();
    VideoPlayerPlatform.instance = player;
    addTearDown(() => VideoPlayerPlatform.instance = oldPlatform);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final file = Completer<File>();
    ChatTransfer? transfer;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(
          body: ChatVideo(
            name: 'clip.mp4',
            label: null,
            upload: null,
            download: () => transfer,
            read: () {
              transfer = ChatTransfer()..value = (bytes: 2048, total: 4096);
              return file.future;
            },
            idle: const Text('Play'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Play'));
    await tester.pump();
    expect(find.text('2.0 KB / 4.0 KB'), findsOneWidget);
    expect(player.source, isNull);
    transfer!.finish();
    transfer = null;
    file.complete(File('/cache/chat-photos/clip'));
    await tester.pumpAndSettle();
    expect(player.source?.uri, 'file:///cache/chat-photos/clip');
    expect(player.played, isTrue);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(player.disposed, isTrue);
    expect(find.text('Play'), findsOneWidget);
  });

  testWidgets('a private recording plays from disk without a gallery preview', (
    tester,
  ) async {
    final oldPlatform = VideoPlayerPlatform.instance;
    final player = _GalleryPlayer();
    VideoPlayerPlatform.instance = player;
    addTearDown(() => VideoPlayerPlatform.instance = oldPlatform);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(localizationsDelegates: [S.delegate], home: Scaffold()),
    );
    final uri = Uri.file('/cache/recordings/caldo-test.mp4');
    unawaited(
      showGalleryVideo(
        tester.element(find.byType(Scaffold)),
        video: () async => uri,
        name: 'caldo-test',
        action: const Icon(Icons.send_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(player.source?.sourceType, DataSourceType.file);
    expect(player.source?.uri, uri.toString());
    expect(player.played, isTrue);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(player.disposed, isTrue);
  });

  testWidgets('a Gallery video plays and can still be selected to attach', (
    tester,
  ) async {
    final oldPlatform = VideoPlayerPlatform.instance;
    final player = _GalleryPlayer();
    VideoPlayerPlatform.instance = player;
    addTearDown(() => VideoPlayerPlatform.instance = oldPlatform);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Picked? picked;
    final video = {
      'file': '2/clip.mp4',
      'name': 'clip.mp4',
      'mime': 'video/mp4',
      'size': 2048,
    };
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return {
            'access': 'full',
            'photos': [
              {'id': '1', 'name': '1.jpg'},
              {
                'id': 'video:2',
                'name': 'clip.mp4',
                'video': true,
                'durationMs': 10000,
              },
            ],
            'more': false,
          };
        case 'galleryImage':
          fail('A video must not open in the photo viewer.');
        case 'galleryVideo':
          expect(call.arguments['id'], 'video:2');
          return 'content://media/external/video/media/2';
        case 'galleryPick':
          expect(call.arguments['ids'], ['video:2', '1']);
          return {
            'attached': [video, photo('1')],
          };
        default:
          return null;
      }
    }, (result) => picked = result);

    await expand(tester);
    final clip = find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == 'clip.mp4',
    );
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.descendant(of: clip, matching: find.text('0:10')), findsOne);
    await openFromTile(tester, clip);
    expect(player.source?.sourceType, DataSourceType.contentUri);
    expect(player.source?.uri, 'content://media/external/video/media/2');
    expect(player.played, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('0:01 / 0:10'), findsOne);
    await tester.tap(find.byTooltip(s.attachmentPauseVideo));
    await tester.pumpAndSettle();
    expect(player.played, isFalse);
    await tester.tap(find.bySemanticsLabel(s.select).last);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('clip.mp4', skipOffstage: false), findsNothing);
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(player.disposed, isTrue);
    await tester.tap(markIn(tile('1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pumpAndSettle();
    expect(picked?.attached.map((file) => file.mime), [
      'video/mp4',
      'image/jpeg',
    ]);
  });

  testWidgets('the Camera tile streams only while the Gallery shows it', (
    tester,
  ) async {
    final oldPlatform = CameraPlatform.instance;
    final camera = _GalleryCamera();
    CameraPlatform.instance = camera;
    addTearDown(() => CameraPlatform.instance = oldPlatform);
    final permissionRequests = <bool>[];
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf(List.generate(30, (index) => '$index'));
        case 'cameraAccess':
          permissionRequests.add(call.arguments['request'] as bool);
          return true;
        case 'pick':
          expect(call.arguments['from'], 'camera');
          expect(camera.disposed, camera.opened);
          return null;
        default:
          return null;
      }
    }, (_) {});
    expect(find.byType(GalleryCameraPreview), findsOneWidget);
    expect(camera.opened, 1);
    expect(camera.disposed, 0);

    await tester.drag(find.byKey(chatGalleryGridKey), const Offset(0, -480));
    await tester.pumpAndSettle();
    expect(camera.disposed, 1);

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(GalleryCameraPreview), findsOneWidget);
    expect(camera.opened, 2);
    expect(permissionRequests, [true, false]);

    await tester.tap(find.byType(GalleryCameraPreview));
    await tester.pumpAndSettle();
    expect(camera.disposed, 2);
    expect(camera.opened, 3);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(camera.disposed, 3);
  });

  for (final pageFails in [false, true]) {
    testWidgets(
      pageFails
          ? 'a failed resume page leaves the Gallery camera closed'
          : 'the Gallery camera waits for the resumed page to lay out',
      (tester) async {
        final oldPlatform = CameraPlatform.instance;
        final camera = _GalleryCamera();
        CameraPlatform.instance = camera;
        addTearDown(() => CameraPlatform.instance = oldPlatform);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final resumedPage = Completer<Object?>();
        var pages = 0;
        var accessChecks = 0;
        await show(tester, (call) async {
          switch (call.method) {
            case 'galleryPage':
              return ++pages == 1 ? galleryOf(['1']) : resumedPage.future;
            case 'cameraAccess':
              accessChecks++;
              return true;
            default:
              return null;
          }
        }, (_) {});
        expect(find.byType(GalleryCameraPreview), findsOneWidget);
        expect(camera.opened, 1);
        expect(accessChecks, 1);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
        expect(camera.disposed, 1);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(pages, 2);
        expect(find.byType(GalleryCameraPreview), findsNothing);
        expect(camera.opened, 1);
        expect(accessChecks, 1);

        if (pageFails) {
          resumedPage.completeError(
            PlatformException(code: 'galleryReadFailed'),
          );
        } else {
          resumedPage.complete(galleryOf(['2']));
        }
        await tester.pumpAndSettle();
        expect(
          find.byType(GalleryCameraPreview),
          pageFails ? findsNothing : findsOneWidget,
        );
        expect(camera.opened, pageFails ? 1 : 2);
        expect(accessChecks, pageFails ? 1 : 2);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(camera.disposed, camera.opened);
      },
    );
  }

  testWidgets('gallery attaches only the confirmed photos in selection order', (
    tester,
  ) async {
    final copy = Completer<Object?>();
    List<String>? copied;
    Picked? picked;
    await show(tester, (call) async {
      switch (call.method) {
        case 'galleryPage':
          return galleryOf(['1', '2', '3']);
        case 'galleryPick':
          copied = List<String>.from(call.arguments['ids'] as List);
          return copy.future;
        default:
          return null;
      }
    }, (result) => picked = result);
    final collapsedAt = tester.getTopLeft(heading).dy;
    await expand(tester);
    expect(tester.getTopLeft(heading).dy, lessThan(collapsedAt));

    for (final id in ['2', '3', '2', '1']) {
      await tester.tap(markIn(tile(id)));
      await tester.pumpAndSettle();
    }

    expect(copied, isNull);
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pump();
    expect(copied, ['3', '1']);
    await tester.drag(heading, const Offset(0, 115));
    await tester.pump(const Duration(milliseconds: 300));
    expect(heading, findsOneWidget);
    copy.complete({'attached': copied!.map(photo).toList()});
    await tester.pumpAndSettle();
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

    expect(methods, ['galleryPage', 'cameraAccess']);
    expect(find.text(s.attachmentPhotoAccess), findsOneWidget);
    expect(find.text(s.attachmentBrowsePhotos), findsNothing);
    await tester.tap(find.text(s.attachmentPhotoAccess));
    await tester.pumpAndSettle();
    expect(methods, [
      'galleryPage',
      'cameraAccess',
      'galleryAccess',
      'galleryPage',
      'cameraAccess',
    ]);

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

    await openFromTile(tester, tile('2'));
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
    await tester.drag(find.byType(InteractiveViewer), const Offset(0, 170));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);

    await tester.longPress(tile('3'));
    await tester.pumpAndSettle();
    expect(asked, ['2']);
    await tester.tap(find.text('${s.chatAttachFiles} (2)'));
    await tester.pumpAndSettle();
    expect(copied, ['2', '3']);
  });

  testWidgets('a Gallery photo opens immediately with reduced motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(['1']) : null,
      (_) {},
    );

    await tester.tap(tile('1'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOne);
    expect(find.byKey(const ValueKey('gallery-media-flight')), findsNothing);
  });

  testWidgets(
    'the system media picker is offered when the Gallery is unavailable',
    (tester) async {
      Picked? picked;
      await show(
        tester,
        (call) async => call.method == 'galleryPage'
            ? galleryOf(['1'], access: 'full')
            : null,
        (result) => picked = result,
      );
      expect(find.text(s.attachmentBrowsePhotos), findsNothing);
      Navigator.of(tester.element(tile('1'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('caldo/attachments'),
        (call) async {
          if (call.method == 'galleryPage') {
            return galleryOf([], access: 'unsupported');
          }
          if (call.method == 'pick') {
            expect(call.arguments['from'], 'media');
            return {
              'attached': [photo('1')],
            };
          }
          return null;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachmentBrowsePhotos));
      await tester.pumpAndSettle();
      expect(picked?.attached.single.name, '1.jpg');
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
    tester.widget<CustomScrollView>(grid).controller!.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tile('0'), findsOne);
    expect(asked.values.toSet(), {1});
  });

  testWidgets('the first downward movement scrolls immediately', (
    tester,
  ) async {
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    await tester.drag(grid, const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(100));

    final before = scroll.offset;
    final drag = await tester.startGesture(tester.getCenter(grid));
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(scroll.offset, closeTo(before - 24, 0.1));
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets('Back scrolls to the first row and folds the expanded Gallery', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    var returned = false;
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (result) {
        expect(result, isNull);
        returned = true;
      },
    );
    final grid = find.byType(CustomScrollView);
    final controller = tester.widget<CustomScrollView>(grid).controller!;
    final compact = tester.getTopLeft(heading).dy;
    final back = find.byTooltip('Back');
    expect(back, findsNothing);
    await expand(tester);
    final expanded = tester.getTopLeft(heading).dy;
    await tester.drag(grid, const Offset(0, -400));
    await tester.pumpAndSettle();
    final before = controller.offset;
    expect(before, greaterThan(200));
    await tester.drag(grid, const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(controller.offset, inExclusiveRange(0, before));
    expect(heading, findsOneWidget);

    expect(back, findsOneWidget);
    await tester.tap(back);
    await tester.pump();
    await expectContinuousReturn(tester, controller);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(tester.getTopLeft(heading).dy, closeTo(compact, 1));
    expect(back, findsNothing);

    await tester.drag(grid, const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
    final down = await tester.startGesture(tester.getCenter(grid));
    await down.moveBy(const Offset(0, 22));
    await down.moveBy(const Offset(0, 260));
    await tester.pump();
    expect(controller.offset, 0);
    expect(
      tester.getTopLeft(heading).dy,
      inExclusiveRange(expanded, compact + 1),
    );
    await down.up();
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(tester.getTopLeft(heading).dy, closeTo(compact, 1));
    expect(heading, findsOneWidget);
    expect(returned, isFalse);

    await tester.drag(grid, const Offset(0, 115));
    await tester.pumpAndSettle();
    expect(heading, findsNothing);
    expect(returned, isTrue);
  });

  testWidgets('Back still folds an expanded Gallery at the first row', (
    tester,
  ) async {
    final ids = [for (var i = 0; i < 12; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final back = find.byTooltip('Back');
    await expand(tester);
    expect(back, findsOneWidget);

    tester.view.physicalSize = const Size(360, 2000);
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    expect(find.byType(GalleryHandle), findsOne);
    await tester.drag(heading, const Offset(0, -500));
    await tester.pumpAndSettle();
    final controller = tester.widget<CustomScrollView>(grid).controller!;
    expect(controller.offset, 0);
    expect(back, findsOneWidget);
    final expanded = tester.getTopLeft(heading).dy;
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, greaterThan(expanded));
    expect(back, findsNothing);
  });

  testWidgets('touching the Gallery interrupts the return like a scroll', (
    tester,
  ) async {
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    double top() => tester.getTopLeft(heading).dy;
    final compact = top();
    await expand(tester);
    final expanded = top();

    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(top(), inExclusiveRange(expanded, compact));

    final grid = find.byKey(chatGalleryGridKey);
    final touch = await tester.startGesture(tester.getCenter(grid));
    final stopped = top();
    await tester.pump(const Duration(milliseconds: 500));
    expect(top(), closeTo(stopped, 1));
    await touch.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('a fling from farther down folds when momentum reaches the top', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final compact = tester.getTopLeft(heading).dy;
    await tester.drag(grid, const Offset(0, -400));
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    expect(scroll.offset, greaterThan(120));

    await tester.fling(grid, const Offset(0, 65), 2200);
    await tester.pump();
    await expectContinuousReturn(tester, scroll);
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(tester.getTopLeft(heading).dy, closeTo(compact, 1));
  });

  testWidgets('a gentle downward fling settles at compact within 600 ms', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final compact = tester.getTopLeft(heading).dy;
    await tester.drag(grid, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, lessThan(compact));
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    scroll.jumpTo(25);
    await tester.pump();

    await tester.fling(grid, const Offset(0, 52), 250);
    await tester.pump();
    final released = tester.getTopLeft(heading).dy;
    for (var elapsed = 15; elapsed <= 600; elapsed += 15) {
      await tester.pump(const Duration(milliseconds: 15));
      if (elapsed == 150) {
        expect(
          tester.getTopLeft(heading).dy,
          inExclusiveRange(released, compact),
        );
      }
    }
    expect(scroll.offset, 0);
    expect(tester.getTopLeft(heading).dy, closeTo(compact, 1));
  });

  testWidgets('a single pull closes the expanded gallery from the top row', (
    tester,
  ) async {
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    final initial = tester.getTopLeft(heading).dy;
    await expand(tester);
    expect(tester.getTopLeft(heading).dy, lessThan(initial));
    await tester.drag(tile('1'), const Offset(0, 115));
    await tester.pumpAndSettle();
    expect(heading, findsNothing);
  });

  testWidgets('expanded Gallery reaches the status area with safe controls', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    expect(tester.getTopLeft(grid).dy, greaterThan(24));
    await tester.drag(grid, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(grid).dy, closeTo(24, 1));
    expect(tester.getTopLeft(find.byTooltip('Back')).dy, greaterThan(24));
  });

  testWidgets('a single short fling closes the expanded gallery from a tile', (
    tester,
  ) async {
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    final initial = tester.getTopLeft(heading).dy;
    await expand(tester);
    expect(tester.getTopLeft(heading).dy, lessThan(initial));
    await tester.fling(tile('1'), const Offset(0, 60), 1200);
    await tester.pumpAndSettle();
    expect(heading, findsNothing);
  });

  testWidgets('the first row rises with the sheet before the grid scrolls', (
    tester,
  ) async {
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    final initial = tester.getTopLeft(heading).dy;
    final firstRow = tile('0');
    final rowStart = tester.getTopLeft(firstRow).dy;
    final drag = await tester.startGesture(tester.getCenter(grid));
    await drag.moveBy(const Offset(0, -22));
    await drag.moveBy(const Offset(0, -55));
    await tester.pump();
    expect(scroll.offset, 0);
    final growing = tester.getTopLeft(heading).dy;
    expect(growing, lessThan(initial));
    expect(
      tester.getTopLeft(firstRow).dy,
      closeTo(rowStart + growing - initial, 0.1),
    );

    final toFull = tester.getTopLeft(grid).dy;
    await drag.moveBy(Offset(0, -(toFull + 40)));
    await tester.pump();
    final expanded = tester.getTopLeft(heading).dy;
    expect(expanded, lessThan(growing));
    expect(scroll.offset, closeTo(40, 0.1));
    await drag.moveBy(Offset(0, scroll.offset + 80));
    await tester.pump();
    expect(scroll.offset, closeTo(0, 0.1));
    expect(tester.getTopLeft(heading).dy, closeTo(expanded + 80, 1));

    await drag.moveBy(const Offset(0, -120));
    await tester.pump();
    expect(tester.getTopLeft(heading).dy, closeTo(expanded, 1));
    expect(scroll.offset, closeTo(40, 1));
    await drag.up();
    await tester.pumpAndSettle();
    expect(heading, findsOneWidget);
  });

  testWidgets('a small upward drag moves photos only as far as the finger', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final photo = tile('1');
    final drag = await tester.startGesture(tester.getCenter(photo));
    await drag.moveBy(const Offset(0, -22));
    await tester.pump();
    final before = tester.getTopLeft(photo).dy;
    await drag.moveBy(const Offset(0, -4));
    await tester.pump();
    expect(tester.getTopLeft(photo).dy, closeTo(before - 4, 0.1));

    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getTopLeft(photo).dy, closeTo(before - 4, 0.1));
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(photo).dy, closeTo(before - 4, 0.1));
  });

  testWidgets('a gentle upward fling can settle partly open', (tester) async {
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(['1']) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    expect(scroll.position.maxScrollExtent, 0);

    await tester.fling(grid, const Offset(0, -70), 650);
    await tester.pump();
    final release = tester.getTopLeft(grid).dy;
    await tester.pump(const Duration(milliseconds: 48));
    expect(tester.getTopLeft(grid).dy, inExclusiveRange(0, release));

    await tester.pumpAndSettle();
    expect(tester.getTopLeft(grid).dy, inExclusiveRange(0, release));
    expect(scroll.offset, 0);
  });

  testWidgets('upward fling momentum carries from the sheet into the grid', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final scroll = tester.widget<CustomScrollView>(grid).controller!;
    await tester.fling(grid, const Offset(0, -150), 1850);
    await tester.pump();
    expect(scroll.offset, 0);
    expect(tester.getTopLeft(grid).dy, greaterThan(24));

    var before = tester.getTopLeft(grid).dy;
    for (var i = 0; i < 40 && scroll.offset == 0; i++) {
      before = tester.getTopLeft(grid).dy;
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(before, greaterThan(24));
    expect(tester.getTopLeft(grid).dy, closeTo(24, 0.1));
    final firstScroll = scroll.offset;
    expect(firstScroll, greaterThan(0));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(firstScroll));

    await tester.fling(grid, const Offset(0, -70), 1300);
    final expandedRelease = scroll.offset;
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(expandedRelease));
    expect(tester.getTopLeft(grid).dy, closeTo(24, 0.1));
  });

  testWidgets('a fast opening flick keeps coasting past the first screen', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    final ids = [for (var i = 0; i < 80; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final position = tester.widget<CustomScrollView>(grid).controller!.position;

    await tester.fling(grid, const Offset(0, -172), 4400);
    await tester.pump();
    final released = tester.getTopLeft(grid).dy;
    expect(released, greaterThan(24));
    expect(position.pixels, 0);
    await tester.pump(const Duration(milliseconds: 8));
    expect(tester.getTopLeft(grid).dy, lessThan(released - 20));

    for (
      var i = 0;
      i < 80 && position.pixels <= position.viewportDimension;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.getTopLeft(grid).dy, closeTo(24, 0.1));
    final pastFirstScreen = position.pixels;
    expect(pastFirstScreen, greaterThan(position.viewportDimension + 1));
    await tester.pump(const Duration(milliseconds: 80));
    expect(position.pixels, greaterThan(pastFirstScreen));
    await tester.pumpAndSettle();
  });

  testWidgets('a second upward drag resumes from the first release', (
    tester,
  ) async {
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final grid = find.byKey(chatGalleryGridKey);
    final first = await tester.startGesture(tester.getCenter(grid));
    await first.moveBy(const Offset(0, -22));
    await first.moveBy(const Offset(0, -160));
    await first.up();
    await tester.pump();

    final released = tester.getTopLeft(heading).dy;
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getTopLeft(heading).dy, closeTo(released, 0.1));
    final next = await tester.startGesture(tester.getCenter(grid));
    await next.moveBy(const Offset(0, -22));
    await next.moveBy(const Offset(0, -25));
    await tester.pump();
    expect(tester.getTopLeft(heading).dy, lessThan(released - 20));
    expect(tester.widget<CustomScrollView>(grid).controller!.offset, 0);
    await next.up();
  });

  testWidgets('Gallery dismissal waits for release and can be reversed', (
    tester,
  ) async {
    await show(
      tester,
      (call) async =>
          call.method == 'galleryPage' ? galleryOf(['1', '2', '3']) : null,
      (_) {},
    );
    await expand(tester);
    final expanded = tester.getTopLeft(heading).dy;
    final pull = await tester.startGesture(tester.getCenter(tile('1')));
    await pull.moveBy(const Offset(0, 22));
    await pull.moveBy(const Offset(0, 140));
    await tester.pump();
    final lowest = tester.getTopLeft(heading).dy;
    expect(lowest, greaterThan(expanded + 64));
    await pull.moveBy(const Offset(0, -32));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getTopLeft(heading).dy, closeTo(lowest - 32, 1));
    await pull.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, closeTo(expanded, 1));

    final close = await tester.startGesture(tester.getCenter(heading));
    await close.moveBy(const Offset(0, 22));
    await close.moveBy(const Offset(0, 140));
    await tester.pump();
    final releasedAt = tester.getTopLeft(heading).dy;
    await close.up();
    await tester.pump();
    expect(tester.getTopLeft(heading).dy, closeTo(releasedAt, 1));
    await tester.pump(const Duration(milliseconds: 240));
    expect(tester.getTopLeft(heading).dy, greaterThan(releasedAt));
    await tester.pumpAndSettle();
    expect(heading, findsNothing);
  });

  testWidgets('the Gallery handle can reverse and scroll in one gesture', (
    tester,
  ) async {
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(
      tester,
      (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
      (_) {},
    );
    final initial = tester.getTopLeft(heading).dy;
    final drag = await tester.startGesture(tester.getCenter(heading));
    await drag.moveBy(const Offset(0, 22));
    await drag.moveBy(const Offset(0, 90));
    await tester.pump();
    expect(tester.getTopLeft(heading).dy, greaterThan(initial + 64));
    await drag.moveBy(const Offset(0, -400));
    await tester.pump();
    final grid = tester.widget<CustomScrollView>(
      find.byKey(chatGalleryGridKey),
    );
    expect(grid.controller!.offset, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(heading).dy, lessThan(initial));
    await drag.up();
    await tester.pumpAndSettle();
    expect(heading, findsOneWidget);
  });

  for (final (label, tint) in [
    ('translucent', const Color(0x6616202B)),
    ('opaque', const Color(0xFF16202B)),
  ]) {
    testWidgets('gallery stays flat with a $label tint and blur configured', (
      tester,
    ) async {
      final look = Look.current;
      final blur = Effect(EffectKind.blur, {'radius': 20.0, 'brightness': 0.9});
      const backColour = Color(0xFF542871);
      Look.current = Look.defaults
          .withColour(Surface.chatIslands, Brightness.dark, backColour)
          .withEffects(Surface.chatIslands, [blur])
          .withColour(Surface.popups, Brightness.dark, tint)
          .withEffects(Surface.popups, [
            Effect(EffectKind.color, {'colour': 0x404378B4}),
            blur,
          ])
          .withEffects(Surface.dim, [blur]);
      addTearDown(() => Look.current = look);
      final ids = [for (var i = 0; i < 60; i++) '$i'];
      await show(
        tester,
        (call) async => call.method == 'galleryPage' ? galleryOf(ids) : null,
        (_) {},
      );
      final filters = find.byType(BackdropFilter);
      expect(filters, findsNothing);
      final grid = find.byType(CustomScrollView);
      await expand(tester);
      final back = find.widgetWithIcon(IconButton, Icons.arrow_back_rounded);
      expect(
        tester.element(back).findAncestorWidgetOfExactType<Material>()!.color,
        backColour,
      );
      await tester.drag(grid, const Offset(0, -360));
      await tester.pump();
      expect(
        tester.widget<CustomScrollView>(grid).controller!.offset,
        greaterThan(0),
      );
      expect(filters, findsNothing);
    });
  }

  testWidgets('the Gallery warms the second row beyond the viewport', (
    tester,
  ) async {
    final asked = <String>{};
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(tester, (call) async {
      if (call.method == 'galleryPage') return galleryOf(ids);
      if (call.method == 'galleryThumbnail') {
        asked.add(call.arguments['id'] as String);
      }
      return null;
    }, (_) {});
    final viewport = find.byKey(chatGalleryGridKey);
    final bottom = tester.getBottomLeft(viewport).dy;
    final row = tester.getSize(tile('0')).height + 4;
    final warmed = asked.where((id) {
      final thumbnail = tile(id, skipOffstage: false);
      return thumbnail.evaluate().isNotEmpty &&
          tester.getTopLeft(thumbnail).dy >= bottom + row;
    });
    expect(warmed, isNotEmpty);
    expect(asked.length, lessThan(ids.length));
  });

  testWidgets('fast flings defer new reads and then fill the visible rows', (
    tester,
  ) async {
    final asked = <String>{};
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(tester, (call) async {
      if (call.method == 'galleryPage') return galleryOf(ids);
      if (call.method == 'galleryThumbnail') {
        asked.add(call.arguments['id'] as String);
      }
      return null;
    }, (_) {});
    final grid = find.byKey(chatGalleryGridKey);
    await tester.drag(grid, const Offset(0, -180));
    await tester.pumpAndSettle();
    final warmed = asked.toSet();

    final controller = tester.widget<CustomScrollView>(grid).controller!;
    final position = controller.position as ScrollPositionWithSingleContext;
    final start = position.pixels;
    position.goBallistic(4000);
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(position.isScrollingNotifier.value, isTrue);
    expect(position.pixels - start, greaterThan(250));
    expect(asked, warmed);

    await tester.pumpAndSettle();
    expect(
      asked
          .difference(warmed)
          .where((id) => tile(id).hitTestable().tryEvaluate()),
      isNotEmpty,
    );
  });

  testWidgets('two thumbnail reads prioritize visible tiles over the cache', (
    tester,
  ) async {
    final pending = <String, Completer<Object?>>{};
    final sizes = <String, int>{};
    final ids = [for (var i = 0; i < 60; i++) '$i'];
    await show(tester, (call) async {
      if (call.method == 'galleryPage') return galleryOf(ids);
      if (call.method == 'galleryThumbnail') {
        final id = call.arguments['id'] as String;
        sizes[id] = call.arguments['side'] as int;
        return (pending[id] = Completer<Object?>()).future;
      }
      return null;
    }, (_) {});
    expect(pending.keys, ['0', '1']);
    expect(sizes['0'], tester.getSize(tile('0')).width.ceil());

    final grid = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
    grid.controller!.jumpTo(1500);
    await tester.pumpAndSettle();
    expect(tile('2', skipOffstage: false), findsNothing);
    expect(pending.keys, ['0', '1']);

    pending['0']!.complete(null);
    pending['1']!.complete(null);
    await tester.idle();
    expect(pending.keys, ['0', '1']);
    await tester.pumpAndSettle();
    final current = pending.keys.skip(2).toList();
    expect(current, hasLength(2));
    for (final id in current) {
      expect(tile(id).hitTestable(), findsOneWidget);
      pending[id]!.complete(null);
    }
    Navigator.of(tester.element(heading)).pop();
    await tester.pumpAndSettle();
    for (final read in pending.values) {
      if (!read.isCompleted) read.complete(null);
    }
    await tester.pump();
  });

  testWidgets('pending and unreadable tiles share the configured colour', (
    tester,
  ) async {
    const colour = Color(0xFF685472);
    final previous = Look.current;
    addTearDown(() => Look.current = previous);
    Look.current = Look.defaults.withColour(
      Surface.galleryPlaceholders,
      Brightness.dark,
      colour,
    );
    final loading = Completer<Object?>();
    await show(tester, (call) async {
      if (call.method == 'galleryPage') return galleryOf(['1']);
      if (call.method == 'galleryThumbnail') return loading.future;
      return null;
    }, (_) {});
    final placeholder = find.descendant(
      of: tile('1'),
      matching: find.byIcon(Icons.image_outlined),
    );
    final broken = find.descendant(
      of: tile('1'),
      matching: find.byIcon(Icons.broken_image_outlined),
    );
    expect(placeholder, findsOneWidget);
    expect(broken, findsNothing);
    expect(
      tester.widget<GalleryPlaceholder>(find.byType(GalleryPlaceholder)).colour,
      colour,
    );
    loading.complete(null);
    await tester.pumpAndSettle();
    expect(placeholder, findsNothing);
    expect(broken, findsOneWidget);
    expect(
      tester.widget<GalleryPlaceholder>(find.byType(GalleryPlaceholder)).colour,
      colour,
    );
    expect(markIn(tile('1')), findsOneWidget);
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

class _GalleryCamera extends CameraPlatform {
  int opened = 0;
  int disposed = 0;

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(
      name: 'rear',
      lensDirection: CameraLensDirection.back,
      sensorOrientation: 90,
    ),
  ];

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings? mediaSettings,
  ) async {
    expectSync(mediaSettings?.enableAudio, isFalse);
    return ++opened;
  }

  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup? imageFormatGroup,
  }) async {}

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(
        CameraInitializedEvent(
          cameraId,
          320,
          240,
          ExposureMode.auto,
          true,
          FocusMode.auto,
          true,
        ),
      );

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => Stream.multi((_) {});

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      const Stream.empty();

  @override
  Widget buildPreview(int cameraId) => Texture(textureId: cameraId);

  @override
  Future<void> dispose(int cameraId) async => disposed++;
}

class _GalleryPlayer extends VideoPlayerPlatform {
  final _events = StreamController<VideoEvent>(onCancel: () async {});
  DataSource? source;
  bool played = false;
  bool disposed = false;

  @override
  Future<void> init() async {}

  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    source = options.dataSource;
    _events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: const Size(240, 320),
        duration: const Duration(seconds: 10),
      ),
    );
    return 17;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events.stream;

  @override
  Widget buildView(int playerId) => Texture(textureId: playerId);

  @override
  Future<void> play(int playerId) async => played = true;

  @override
  Future<void> pause(int playerId) async => played = false;

  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 1);

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> dispose(int playerId) async {
    disposed = true;
    unawaited(_events.close());
  }
}
