import 'package:caldo/widgets/popup_placement.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
