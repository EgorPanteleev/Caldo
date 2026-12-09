import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/folder_bar.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/surface_places.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Folders across a whole track while they fit, and a track that floats
/// under a head rather than on its glass.
void main() {
  tearDown(() => Look.current = Look.defaults);

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget track(List<String> names, {String? picked}) => Align(
    alignment: Alignment.topCenter,
    child: FolderTrack(
      child: FolderRow(
        children: [
          for (final name in names)
            FolderTab(label: name, selected: name == picked, onTap: () {}),
        ],
      ),
    ),
  );

  double widthOf(WidgetTester tester, String name) => tester
      .getSize(
        find.ancestor(of: find.text(name), matching: find.byType(FolderTab)),
      )
      .width;

  testWidgets('a few folders share the whole track evenly', (tester) async {
    await pump(tester, track(['All', 'Caldo'], picked: 'All'));
    final inside =
        tester.getSize(find.byType(FolderRow)).width - 2 * FolderTrack.inset;
    expect(widthOf(tester, 'All'), moreOrLessEquals(inside / 2));
    expect(widthOf(tester, 'Caldo'), moreOrLessEquals(inside / 2));
    // The picked one's pill is as wide as its share.
    final pill = find.ancestor(
      of: find.text('All'),
      matching: find.byType(PillSurface),
    );
    expect(tester.getSize(pill).width, moreOrLessEquals(inside / 2));
  });

  testWidgets('a long name keeps its width, the rest is shared out', (
    tester,
  ) async {
    const long = 'A longer name';
    await pump(tester, track(['All', long]));
    final inside =
        tester.getSize(find.byType(FolderRow)).width - 2 * FolderTrack.inset;
    final all = widthOf(tester, 'All');
    final named = widthOf(tester, long);
    expect(all + named, moreOrLessEquals(inside));
    expect(named, greaterThan(all));
  });

  testWidgets('folders past the track scroll at their own widths', (
    tester,
  ) async {
    final names = [for (var i = 0; i < 12; i++) 'Project $i'];
    await pump(tester, track(names));
    final inside =
        tester.getSize(find.byType(FolderRow)).width - 2 * FolderTrack.inset;
    final whole = [
      for (final name in names) widthOf(tester, name),
    ].fold(0.0, (a, b) => a + b);
    expect(whole, greaterThan(inside));
    await tester.drag(find.byType(FolderRow), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Project 0')).dx, lessThan(0));
  });

  testWidgets('what stands below the head floats off its glass', (
    tester,
  ) async {
    late double room;
    await pump(
      tester,
      GlassTop(
        head: const SizedBox(height: 60),
        below: const SizedBox(key: Key('below'), height: 40),
        body: Builder(
          builder: (context) {
            room = HeadRoom.of(context);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    final status = MediaQueryData.fromView(tester.view).padding.top;
    // The body is kept clear of both, the glass covers the head alone.
    expect(room, status + 60 + 40);
    expect(tester.getTopLeft(find.byKey(const Key('below'))).dy, status + 60);
    final glass = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_Glass',
    );
    expect(tester.getSize(glass).height, status + 60);
  });
}
