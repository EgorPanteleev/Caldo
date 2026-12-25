import 'package:caldo/widgets/popup_placement.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('message actions stay beside the bubble above the keyboard', () {
    const insets = EdgeInsets.fromLTRB(18, 24, 12, 190);
    const anchor = Rect.fromLTWH(260, 240, 40, 30);
    expect(
      PopupPlacement.messageMenuConstraints(
        const BoxConstraints.tightFor(width: 320, height: 500),
        insets,
        reactions: false,
      ),
      const BoxConstraints(minWidth: 216, maxWidth: 216, maxHeight: 270),
    );
    expect(
      PopupPlacement.messageMenu(
        size: const Size(320, 500),
        child: const Size(216, 100),
        anchor: anchor,
        tap: anchor.center,
        insets: insets,
        reactions: false,
        alignRight: true,
      ),
      const Offset(36, 202),
    );
  });

  test('reactions move with actions between status bar and keyboard', () {
    for (final right in [true, false]) {
      Offset position(double y) => PopupPlacement.messageMenu(
        size: const Size(400, 800),
        child: const Size(256, 252),
        anchor: Rect.fromLTWH(right ? 300 : 20, y - 20, 80, 40),
        tap: Offset(right ? 340 : 60, y),
        insets: const EdgeInsets.only(top: 24, bottom: 220),
        reactions: true,
        alignRight: right,
      );
      final x = right ? 76.0 : 68.0;
      expect(position(40), Offset(x, 32));
      expect(position(300), Offset(x, 138));
      expect(position(540), Offset(x, 320));
    }
  });

  test(
    'a small overlap keeps as much of a short message visible as possible',
    () {
      Offset position(bool right) => PopupPlacement.messageMenu(
        size: const Size(400, 800),
        child: const Size(256, 252),
        anchor: Rect.fromLTWH(right ? 194 : 16, 280, 190, 40),
        tap: Offset(right ? 289 : 111, 300),
        insets: EdgeInsets.zero,
        reactions: true,
        alignRight: right,
      );
      expect(position(true).dx, 8);
      expect(position(false).dx, 136);
    },
  );

  test('a wide, tall bubble opens the menu at the touched words', () {
    Offset position(Offset tap, bool right) => PopupPlacement.messageMenu(
      size: const Size(400, 800),
      child: const Size(256, 252),
      anchor: const Rect.fromLTWH(20, -300, 360, 1400),
      tap: tap,
      insets: EdgeInsets.zero,
      reactions: true,
      alignRight: right,
    );
    expect(position(const Offset(320, 220), true), const Offset(72, 58));
    expect(position(const Offset(80, 600), false), const Offset(72, 438));
    expect(position(const Offset(180, 400), true).dx, 8);
    expect(position(const Offset(220, 400), false).dx, 136);
  });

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
