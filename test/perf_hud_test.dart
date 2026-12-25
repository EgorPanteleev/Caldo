import 'dart:io';

import 'package:caldo/theme/tweaks.dart';
import 'package:caldo/widgets/frame_graph.dart';
import 'package:caldo/widgets/perf_hud.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

FrameTiming frame(int ui, int raster) => FrameTiming(
  vsyncStart: 0,
  buildStart: 0,
  buildFinish: ui,
  rasterStart: ui,
  rasterFinish: ui + raster,
  rasterFinishWallTime: ui + raster,
);

// Exercise unavailable system readings without real filesystem I/O on the
// widget test clock.
final class _NoSystemFiles extends IOOverrides {
  int processReads = 0;

  @override
  File createFile(String path) {
    if (path == '/proc/self/stat') processReads++;
    throw FileSystemException('Unavailable', path);
  }

  @override
  Directory createDirectory(String path) =>
      throw FileSystemException('Unavailable', path);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Tweaks.instance.clear();
  });

  tearDown(() {
    PerfHud.shown.value = false;
    Tweaks.instance.clear();
  });

  final plots = find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is FrameGraph,
  );
  final fps = find.text(' FPS');
  const app = MaterialApp(home: PerfHud(child: SizedBox.expand()));

  testWidgets('one switch shows system readings and both frame histories', (
    tester,
  ) async {
    tester.view.display.refreshRate = 120;
    addTearDown(tester.view.display.resetRefreshRate);
    PerfHud.shown.value = true;
    await tester.pumpWidget(app);
    expect(plots, findsNothing);
    await tester.runAsync(() => Tweaks.instance.setOn(true));
    await tester.pump();

    final snapshot = tester.widget<SnapshotWidget>(
      find.ancestor(of: fps, matching: find.byType(SnapshotWidget)).first,
    );
    expect(snapshot.controller.allowSnapshotting, isTrue);
    var clears = 0;
    snapshot.controller.addListener(() => clears++);
    await tester.pump(const Duration(milliseconds: 16));
    expect(clears, 0);
    tester.platformDispatcher.onReportTimings!([
      for (var i = 0; i < FrameGraph.capacity; i++) frame(1000, 3000),
      frame(9000, 11000),
      frame(2000, 4000),
    ]);
    IOOverrides.global = _NoSystemFiles();
    try {
      await tester.pump(const Duration(seconds: 1));
    } finally {
      IOOverrides.global = null;
    }
    await tester.pump();
    expect(clears, 1);
    expect(find.text('1 slow'), findsOneWidget);
    expect(find.text('8.3 ms'), findsNWidgets(2));
    expect(fps, findsOneWidget);
    for (final label in ['CPU', 'GPU', 'RAM']) {
      expect(find.textContaining(label), findsOneWidget);
    }
    final graphs = tester
        .widgetList<CustomPaint>(plots)
        .map((w) => w.painter as FrameGraph)
        .toList();
    expect(graphs, hasLength(2));
    expect(graphs.first.samples, hasLength(FrameGraph.capacity));
    expect(graphs.first.samples.sublist(FrameGraph.capacity - 2), [9, 2]);
    expect(graphs.last.samples.sublist(FrameGraph.capacity - 2), [11, 4]);

    PerfHud.shown.value = false;
    await tester.pump();
    expect(fps, findsNothing);
    expect(plots, findsNothing);
    expect(find.textContaining('CPU'), findsNothing);
  });

  testWidgets('monitor and recording share one probe until both stop', (
    tester,
  ) async {
    final files = _NoSystemFiles();
    PerfHud.shown.value = true;
    await tester.runAsync(() => Tweaks.instance.setOn(true));
    await tester.pumpWidget(app);
    final log = <Map<String, Object?>>[];
    final capture = PerfReadings.log.listen(log.add);
    addTearDown(capture.cancel);
    Future<void> tick() async {
      IOOverrides.global = files;
      try {
        await tester.pump(const Duration(seconds: 1));
      } finally {
        IOOverrides.global = null;
      }
    }

    await tick();
    expect(files.processReads, 1);
    expect(log, hasLength(1));
    PerfHud.shown.value = false;
    await tester.pump();
    await tick();
    expect(log, hasLength(2));
    capture.cancel();
    await tick();
    expect(files.processReads, 2);
  });

  testWidgets('drag, collapse and resize stay inside the usable screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    tester.view.padding = const FakeViewPadding(top: 32, bottom: 20);
    addTearDown(tester.view.reset);
    PerfHud.shown.value = true;
    await tester.runAsync(() => Tweaks.instance.setOn(true));
    await tester.pumpWidget(app);
    final panel = find
        .ancestor(of: fps, matching: find.byType(GestureDetector))
        .first;
    final start = tester.getRect(panel);
    expect(start.bottom, lessThan(760));
    await tester.drag(panel, const Offset(100, -700));
    await tester.pump();
    final dragged = tester.getRect(panel);
    expect(dragged.top, greaterThanOrEqualTo(32));
    expect(dragged.top, lessThan(start.top));
    expect(dragged.right, lessThanOrEqualTo(360));
    await tester.tap(panel);
    await tester.pump();
    expect(plots, findsNothing);
    expect(tester.getSize(panel).width, lessThan(start.width));
    tester.view.physicalSize = const Size(240, 440);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pump();
    await tester.tap(panel);
    await tester.pump();
    expect(plots, findsNWidgets(2));
    final resized = tester.getRect(panel);
    expect(resized.top, greaterThanOrEqualTo(32));
    expect(resized.bottom, lessThanOrEqualTo(220));
    expect(resized.right, lessThanOrEqualTo(240));
    await tester.runAsync(() => Tweaks.instance.setOn(false));
    await tester.pump();
    expect(fps, findsNothing);
  });
}
