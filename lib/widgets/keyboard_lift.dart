import 'package:flutter/material.dart';

import 'keyboard_gap.dart';

/// The numbers behind the lift, drawn above the bar while [KeyboardGap.showNumbers] is
/// on and the keyboard is up.
class KeyboardNumbers extends StatelessWidget {
  const KeyboardNumbers({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: KeyboardGap.showNumbers,
      builder: (context, on, _) {
        if (!on) return const SizedBox.shrink();
        return ValueListenableBuilder<double>(
          valueListenable: KeyboardGap.instance.covered,
          builder: (context, platform, _) {
            final inset = MediaQuery.viewInsetsOf(context).bottom;
            if (inset <= 0 && platform <= 0) return const SizedBox.shrink();
            final reserved = MediaQueryData.fromView(
              View.of(context),
            ).viewPadding.bottom;
            final line =
                'inset ${inset.toStringAsFixed(1)}  '
                'android ${platform.toStringAsFixed(1)}  '
                'strip ${reserved.toStringAsFixed(1)}  '
                'lift ${KeyboardGap.of(context).toStringAsFixed(1)}\n'
                '${KeyboardGap.instance.raw.value}  '
                '${KeyboardGap.instance.how}';
            return IgnorePointer(
              child: Container(
                width: double.infinity,
                color: const Color(0xCC000000),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                child: Text(
                  line,
                  textAlign: TextAlign.right,
                  maxLines: 2,
                  style: const TextStyle(
                    color: Color(0xFF7CFF9B),
                    fontSize: 10,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Floats [child] above the keyboard: its bottom edge is the keyboard's top
/// edge, at every moment of the slide and wherever the slide stops.
///
/// There is no animation here and there must not be one. Android reports
/// where the keyboard is; the bar goes there, in the same frame, every time.
/// Anything laid over that — a spring, a speed limit, a rule about which
/// reports to believe — is the bar deciding to be somewhere the keyboard is
/// not, which is the one thing it may never do. Three of those were tried
/// and all three were wrong the same way: smoothing a report that was honest
/// put the bar behind the keys, and no amount of tuning turns a lag into an
/// attachment. If a keyboard jumps, the bar jumps with it — that is what
/// being attached to it means.
///
/// The height is read here and in [KeyboardRoom] and nowhere else, so a
/// change that arrives on every frame of a slide rebuilds two small widgets
/// rather than a screen. The screens' `Scaffold`s do not resize for it: that
/// would take the room out of whatever is above the field, which on an
/// opened month is the grid being looked at.
class KeyboardLift extends StatelessWidget {
  final Widget child;

  const KeyboardLift({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: KeyboardGap.instance.covered,
      builder: (context, _, child) => Transform.translate(
        offset: Offset(0, -KeyboardGap.of(context)),
        child: child,
      ),
      child: child,
    );
  }
}

/// Room at the foot of a list for the keyboard that is over it, so the last
/// thing in the list can still be scrolled clear of the keys. The screen is
/// not shortened — see [KeyboardLift] — so without this the bottom of the
/// run is simply behind them with no way to reach it.
class KeyboardRoom extends StatelessWidget {
  const KeyboardRoom({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: KeyboardGap.instance.covered,
      builder: (context, _, _) => SizedBox(height: KeyboardGap.of(context)),
    );
  }
}
