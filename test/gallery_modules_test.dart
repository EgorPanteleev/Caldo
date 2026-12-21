import 'dart:async';

import 'package:caldo/widgets/gallery_sheet_motion.dart';
import 'package:caldo/widgets/gallery_thumbnail_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'thumbnail slots prefer visible tiles and refill after layout',
    () async {
      final active = <int, Completer<int>>{};
      final started = <int>[];
      final afterLayout = <void Function()>[];
      final queue = GalleryThumbnailQueue<int, int>(
        indexOf: (tile) => tile,
        load: (tile) {
          started.add(tile);
          return (active[tile] = Completer<int>()).future;
        },
        afterLayout: afterLayout.add,
      );
      final outside = queue.read(0);
      final first = queue.read(4);
      final second = queue.read(5);
      final next = queue.read(8);
      final cancelled = queue.read(7);
      final cancellation = expectLater(
        cancelled,
        throwsA(isA<GalleryThumbnailDiscarded>()),
      );
      queue.visible(4, 6);
      await pumpEventQueue();
      expect(started, [4, 5]);
      expect(queue.discard(5), isFalse);
      expect(queue.discard(7), isTrue);
      await cancellation;

      active[4]!.complete(4);
      expect(await first, 4);
      expect(started, [4, 5]);
      queue.visible(7, 9);
      afterLayout.removeAt(0)();
      expect(started, [4, 5, 8]);

      active[5]!.complete(5);
      expect(await second, 5);
      afterLayout.removeAt(0)();
      expect(started, [4, 5, 8, 0]);
      active[8]!.complete(8);
      active[0]!.complete(0);
      expect(await next, 8);
      expect(await outside, 0);
    },
  );

  test(
    'inset-aware motion carries the first row and hands off excess travel',
    () {
      const sheet = GallerySheetMotion(maximum: 200, safeTop: 20);
      expect(sheet.openingTravel(0), 180);
      final partway = sheet.rise(0, -90);
      expect(partway, (extent: 100.0, remainder: 0.0));
      expect(sheet.topInset(partway.extent), 10);
      expect(sheet.rise(partway.extent, -130), (
        extent: 200.0,
        remainder: -40.0,
      ));
    },
  );

  test('cancelled and reversed pulls return to the last expanded height', () {
    final pull = GallerySheetPull();
    ({bool dismiss, double? restore}) finish(
      double extent, {
      bool cancelled = false,
    }) => pull.release(
      extent,
      0,
      minimum: -100,
      maximum: 200,
      cancelled: cancelled,
      dismissible: true,
      busy: false,
    );

    expect(pull.lower(200, 80, floor: -100), 120);
    expect(finish(120), (dismiss: true, restore: null));
    expect(pull.lower(200, 80, floor: -100), 120);
    expect(finish(120, cancelled: true), (dismiss: false, restore: 200.0));
    expect(pull.lower(200, 80, floor: -100), 120);
    pull.rose(140);
    expect(finish(140), (dismiss: false, restore: 200.0));
  });

  test('return timing starts at release speed and settles at rest', () {
    final timing = GallerySheetMotion.returnTiming(100, -1200);
    expect(timing.duration, const Duration(milliseconds: 250));
    expect(timing.initialSlope, 3);
    double progress(double t) =>
        GallerySheetMotion.flingProgress(t, timing.initialSlope!);
    expect(progress(0), 0);
    expect(progress(0.001) / 0.001, closeTo(3, 0.01));
    expect(progress(1), 1);
    expect((1 - progress(0.999)) / 0.001, closeTo(0, 0.01));
    expect(
      GallerySheetMotion.returnTiming(1000, -100).duration,
      const Duration(milliseconds: 520),
    );
  });
}
