import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;
import 'dart:io';

import 'package:caldo/models/task.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/widgets/attachments_field.dart';
import 'package:caldo/widgets/photo_viewer.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/settings_blur.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(SettingsBlur.load);
  final frost = find.byType(
    ImageFilter.isShaderFilterSupported ? SettingsBlur : GradedBlur,
  );

  final pixels = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
    'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
  );
  final viewport = find.byType(InteractiveViewer);

  void showPhotoViewer(
    BuildContext context, {
    required String name,
    required FutureOr<ImageProvider> Function() image,
    ImageProvider? preview,
  }) {
    showPhotoRoute(
      context,
      builder: (_) => PhotoViewport(name: name, image: image, preview: preview),
    );
  }

  Future<void> open(
    WidgetTester tester,
    void Function(BuildContext) show, {
    bool reducedMotion = false,
  }) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reducedMotion),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => show(context),
              child: const Text('Open photos'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open photos'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('a short pull returns and a longer swipe closes while loading', (
    tester,
  ) async {
    final load = Completer<ImageProvider>();
    await open(tester, (context) {
      showPhotoViewer(context, name: 'Photo', image: () => load.future);
    });
    final indicator = find.byType(CircularProgressIndicator);
    final center = tester.getCenter(indicator);

    final pull = await tester.startGesture(center);
    await pull.moveBy(const Offset(0, 25));
    await pull.moveBy(const Offset(0, 35));
    await tester.pump();
    expect(tester.getCenter(indicator).dy, greaterThan(center.dy));
    await tester.pump(const Duration(milliseconds: 100));
    await pull.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getCenter(indicator), center);

    await tester.drag(viewport, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(viewport, findsNothing);
    expect(find.text('Open photos'), findsOneWidget);
    load.complete(MemoryImage(pixels));
  });

  testWidgets('zoom requests detail and a downward pan keeps the viewer open', (
    tester,
  ) async {
    final source = MemoryImage(pixels);
    await open(tester, (context) {
      showPhotoViewer(context, name: 'Photo', image: () => source);
    });
    final photo = find.byWidgetPredicate(
      (widget) => widget is Image && widget.semanticLabel == 'Photo',
    );
    expect(tester.widget<Image>(photo).image, isA<ResizeImage>());

    final center = tester.getCenter(viewport);
    final left = await tester.startGesture(center - const Offset(25, 0));
    final right = await tester.startGesture(center + const Offset(25, 0));
    for (var i = 0; i < 5; i++) {
      await left.moveBy(const Offset(-15, 0));
      await right.moveBy(const Offset(15, 0));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await left.up();
    await right.up();
    await tester.pump();
    final transform = tester
        .widget<InteractiveViewer>(viewport)
        .transformationController!;
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1.5));
    expect(tester.widget<Image>(photo).image, source);

    await tester.drag(viewport, const Offset(0, 170));
    await tester.pump(const Duration(milliseconds: 200));
    expect(viewport, findsOneWidget);
  });

  testWidgets('a failed original keeps its preview with reduced motion', (
    tester,
  ) async {
    final preview = MemoryImage(pixels);
    final load = Completer<ImageProvider>();
    await open(tester, (context) {
      showPhotoViewer(
        context,
        name: 'Photo',
        image: () => load.future,
        preview: preview,
      );
    }, reducedMotion: true);
    load.completeError(StateError('Unavailable'));
    await tester.pump();
    final error = find.byIcon(Icons.broken_image_outlined);
    expect(error, findsOneWidget);
    expect(tester.widget<Image>(find.byType(Image)).image, preview);
    final center = tester.getCenter(error);
    final pull = await tester.startGesture(center);
    await pull.moveBy(const Offset(0, 30));
    await pull.moveBy(const Offset(0, 150));
    await tester.pump();
    expect(tester.getCenter(error), center);
    await pull.up();
    await tester.pumpAndSettle();
    expect(viewport, findsNothing);
  });

  testWidgets('task photos still page sideways and close downwards', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('caldo-photo-viewer');
    final storage = Attachments.instance;
    final previous = storage.dir;
    storage.dir = dir.path;
    addTearDown(() {
      storage.dir = previous;
      dir.deleteSync();
    });
    final photos = [
      for (final name in ['first.png', 'second.png'])
        Attachment(
          file: name,
          name: name,
          mime: 'image/png',
          size: pixels.length,
        ),
    ];
    for (final photo in photos) {
      final file = storage.fileOf(photo)!;
      file.writeAsBytesSync(pixels);
      addTearDown(file.deleteSync);
    }
    await open(tester, (context) {
      showAttachedPhotos(context, photos, photos.first);
    });

    expect(find.text('1 / 2'), findsOneWidget);
    expect(frost, findsOneWidget);
    final header = tester.getRect(frost);
    expect(header.top, 0);
    expect(
      header.bottom,
      greaterThan(tester.getBottomLeft(find.text('1 / 2')).dy),
    );
    expect(header.bottom, lessThan(tester.getCenter(viewport).dy));
    await tester.fling(viewport, const Offset(-320, 0), 1200);
    final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
    for (var i = 0; i < 30 && pager.position.isScrollingNotifier.value; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(pager.position.isScrollingNotifier.value, isFalse);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(tester.getRect(frost), header);

    await tester.drag(viewport, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(viewport, findsNothing);
  });
}
