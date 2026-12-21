import 'package:caldo/widgets/keyboard_motion.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a native slide is read from its own clock and reuses its curve', () {
    final motion = KeyboardMotion();
    const report = {
      'slide': 1,
      'at': 100000,
      'period': 10000,
      'length': 100,
      'fraction': 0.0,
      'from': 0,
      'to': 220,
      'below': 20,
      'curve': [0, 0.5, 1],
    };
    (double, bool)? at(int vsync) =>
        motion.at(vsync, leadOpen: 0, leadClose: 0);

    expect(motion.follow(report, at: 100000, reach: 0), 'clock');
    expect(at(120000), (0.0, false));
    expect(at(170000), (90.0, false));
    expect(at(220000), (200.0, true));
    expect(
      motion.follow(
        {...report, 'at': 150000, 'fraction': 0.5}..remove('curve'),
        at: 150000,
        reach: 90,
      ),
      'clock',
    );
    expect(at(160000), (90.0, false));
    motion.rest();
    expect(at(160000), isNull);
  });

  test('an unclocked closing slide projects at most a frame and a half', () {
    final motion = KeyboardMotion();
    const report = {'period': 10000};
    expect(motion.follow(report, at: 100000, reach: 120), 'carried');
    expect(motion.follow(report, at: 110000, reach: 80), 'carried');
    expect(motion.at(130000, leadOpen: 0, leadClose: 0), (40.0, false));
    expect(motion.at(140000, leadOpen: 0, leadClose: 0), (20.0, false));
    expect(motion.at(160000, leadOpen: 0, leadClose: 0), (20.0, true));
  });

  test('the layout uses the native number alone during a slide', () {
    expect(
      KeyboardMotion.covered(inset: 160, reported: 120, sliding: true),
      120,
    );
    expect(
      KeyboardMotion.covered(inset: 160, reported: 120, sliding: false),
      160,
    );
    expect(KeyboardMotion.lift(160, 24), 136);
    expect(KeyboardMotion.lift(12, 24), 0);
  });
}
