import 'package:caldo/widgets/popup_placement.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a message menu opens above a bubble crowded by the keyboard', () {
    const viewport = Size(320, 500);
    const insets = EdgeInsets.fromLTRB(18, 24, 12, 190);
    const anchor = Rect.fromLTWH(260, 240, 40, 30);
    expect(
      PopupPlacement.messageMenuConstraints(
        const BoxConstraints.tightFor(width: 320, height: 500),
        insets,
      ),
      const BoxConstraints(minWidth: 216, maxWidth: 216, maxHeight: 270),
    );

    Offset position(double progress) => PopupPlacement.messageMenu(
      size: viewport,
      child: const Size(216, 100),
      anchor: anchor,
      insets: insets,
      progress: progress,
      alignRight: true,
    );
    expect(position(0), const Offset(84, 142));
    expect(position(1), const Offset(84, 134));
  });

  test(
    'message panels stay together above the keyboard and below the status bar',
    () {
      for (final top in [24.0, 330.0]) {
        final panels = PopupPlacement.messagePanels(
          size: const Size(320, 600),
          actions: const Size(216, 180),
          strip: const Size(216, 64),
          anchor: Rect.fromLTWH(250, top, 40, 30),
          insets: const EdgeInsets.only(top: 24, bottom: 220),
          progress: 1,
          alignRight: true,
        );
        expect(panels.strip!.dx, 74);
        expect(panels.strip!.dy, greaterThanOrEqualTo(32));
        expect(panels.actions.dy, panels.strip!.dy + 70);
        expect(panels.actions.dy + 180, lessThanOrEqualTo(372));
        if (top == 24) {
          expect(panels.strip!.dy, greaterThan(top + 30));
        } else {
          expect(panels.actions.dy + 180, lessThan(top));
        }
      }
    },
  );

  test('a corner menu moves from its anchor into the safe viewport', () {
    const padding = EdgeInsets.fromLTRB(12, 25, 26, 34);
    expect(
      PopupPlacement.cornerMenuConstraints(
        const BoxConstraints.tightFor(width: 280, height: 180),
        padding,
      ),
      const BoxConstraints(maxWidth: 226, maxHeight: 105),
    );
    Offset position(double progress) => PopupPlacement.cornerMenu(
      size: const Size(280, 180),
      child: const Size(140, 90),
      anchor: const Rect.fromLTWH(250, 110, 40, 34),
      padding: padding,
      progress: progress,
    );
    expect(position(0), const Offset(150, 110));
    expect(position(0.5), const Offset(128, 79));
    expect(position(1), const Offset(106, 48));
  });

  test('an island popup fits an old anchor after a window resize', () {
    Rect bounds(Size size) => PopupPlacement.islandPopup(
      size: size,
      anchor: const Rect.fromLTWH(280, 240, 300, 32),
      safe: const EdgeInsets.fromLTRB(10, 30, 20, 22),
    );
    expect(
      bounds(const Size(700, 500)),
      const Rect.fromLTWH(280, 240, 300, 230),
    );
    expect(bounds(const Size(240, 168)), const Rect.fromLTWH(18, 42, 194, 96));
    expect(bounds(const Size(20, 40)), const Rect.fromLTWH(18, 30, 0, 0));
  });
}
