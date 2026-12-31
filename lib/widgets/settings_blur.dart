import 'dart:math' as math;
import 'dart:ui' show FragmentProgram, FragmentShader, ImageFilter;

import 'package:flutter/material.dart';

import '../theme/effects.dart';

/// The frosted header is pinned to the top of the screen. Every pixel
/// samples the same scrolling backdrop, with the radius varying by height.
class SettingsBlur extends StatefulWidget {
  const SettingsBlur._({
    required this.radius,
    required this.ramp,
    required this.add,
    required this.gain,
    required this.fill,
  });

  final double radius;
  final double ramp;
  final Color add;
  final double gain;
  final Color fill;

  static FragmentProgram? _program;
  static Future<void>? _loading;
  static Future<void> load() => _loading ??= () async {
    if (!ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await FragmentProgram.fromAsset(
        'shaders/smooth_settings.frag',
      );
    } catch (_) {
      // Keep the native filter if this renderer cannot compile the shader.
    }
  }();

  // On the opaque tab backdrop, flat tints and brightness reduce to a
  // gain and an offset. Fade both with the blur, including on Midnight Glass.
  static SettingsBlur? fromEffects(
    List<Effect> effects,
    double ramp,
    Color fill,
  ) {
    if (_program == null) return null;
    double radius = 0;
    var gain = 1.0;
    var r = 0.0, g = 0.0, b = 0.0;
    for (final effect in effects) {
      if (effect.kind == EffectKind.color && effect['blend'] == 0) {
        final c = Color(effect['colour'] as int);
        gain *= 1 - c.a;
        r += (c.r - r) * c.a;
        g += (c.g - g) * c.a;
        b += (c.b - b) * c.a;
      } else if (effect.kind == EffectKind.blur && radius == 0) {
        radius = effect.number('radius');
        final light = effect.number('brightness');
        gain *= light;
        r *= light;
        g *= light;
        b *= light;
      } else {
        return null;
      }
    }
    if (radius <= 0) return null;
    return SettingsBlur._(
      radius: radius,
      ramp: ramp,
      add: Color.from(alpha: 1, red: r, green: g, blue: b),
      gain: gain,
      fill: fill,
    );
  }

  @override
  State<SettingsBlur> createState() => _SettingsBlurState();
}

class _SettingsBlurState extends State<SettingsBlur> {
  late final _passes = List.generate(
    3,
    (_) => SettingsBlur._program!.fragmentShader(),
  );

  @override
  void dispose() {
    for (final pass in _passes) {
      pass.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    // Keep sample spacing below the width covered by the prefilter, even
    // with the 25pt glass preset.
    final limit = math.min(12.0 * ratio, 32.0);
    final radius = limit * (1 - math.exp(-widget.radius * ratio / limit));
    return ClipRect(
      child: LayoutBuilder(
        builder: (_, bounds) {
          ImageFilter pass(FragmentShader shader, double x, double y) =>
              ImageFilter.shader(
                shader
                  ..setFloat(2, bounds.maxHeight * ratio)
                  ..setFloat(3, widget.ramp * ratio)
                  ..setFloat(4, radius)
                  ..setFloat(5, x)
                  ..setFloat(6, y)
                  ..setFloat(7, widget.add.r)
                  ..setFloat(8, widget.add.g)
                  ..setFloat(9, widget.add.b)
                  ..setFloat(10, widget.gain)
                  ..setFloat(11, widget.fill.r)
                  ..setFloat(12, widget.fill.g)
                  ..setFloat(13, widget.fill.b)
                  ..setFloat(14, widget.fill.a),
              );
          // Filter vertically first. The horizontal pass then reads a row
          // whose samples all have the same radius.
          final prefilter = pass(_passes[0], 0, 0);
          final vertical = pass(_passes[1], 0, 1);
          final horizontal = pass(_passes[2], 1, 0);
          return BackdropFilter.grouped(
            filter: ImageFilter.compose(
              outer: horizontal,
              inner: ImageFilter.compose(outer: vertical, inner: prefilter),
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }
}
