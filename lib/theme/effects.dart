import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../l10n/strings.dart';

/// Every part of the app Settings › Appearance › Surfaces sets: its colour,
/// for the theme in force, and — for those drawn by a painter of ours — a
/// run of effects, as Blur my Shell has one for each part of the shell.
/// The ground, the panels and the cards have their effects drawn over
/// their own painting; the glass over what passes under it. The colour is
/// never an effect: an opaque surface is filled with it, a glass has it
/// laid over its effects at the alpha it was built with.
enum Surface {
  /// Every screen, sheet and dialog.
  ground(palette: 'bg'),

  /// The month's grid.
  calendar(palette: 'calendar'),

  /// The raised grey: Settings' groups, the day under the calendar, the
  /// day sheet, the board's lanes.
  panel(palette: 'panel'),

  /// A desktop's menu down the side, and the board's lanes in the light.
  sidebar(palette: 'sidebar'),

  /// The cards: each one's pane, under its words. Their colour is each
  /// task's own.
  cards(),

  /// The glass over the top of every screen: the status bar, the header,
  /// the row of groups. The ground at 65% over its blur, as built.
  head(built: 17, fill: 0.65, palette: 'bg'),

  /// The floating tab bar: the raised grey at 60%.
  tabBar(built: 17, fill: 0.6, palette: 'panelHi'),

  /// The plus above the tab bar's end.
  plus(built: 17, fill: 0.6, palette: 'panelHi'),

  /// The field a message to an agent is written in: the field's grey at
  /// 72%.
  chatField(built: 12, fill: 0.72, palette: 'field'),

  /// Menus, snack bars and what a pointer is over: colour alone, as those
  /// are the platform's own Material.
  raised(palette: 'panelHi', effects: false),

  /// The add field, text fields and the group chips.
  field(palette: 'field', effects: false),

  /// The words, and the quieter words beside them.
  text(palette: 'text', effects: false),
  muted(palette: 'muted', effects: false),
  faint(palette: 'faint', effects: false),

  /// Hairlines and the rims of sheets and dialogs.
  lines(palette: 'border', effects: false);

  /// The blur it was built with; none for the opaque ones.
  final double built;

  /// For a glass, the alpha its colour is laid over its effects at.
  final double fill;

  /// The palette's colour (`AppPalette`) it sets, for the opaque ones, or
  /// is made of, at [fill], for a glass.
  final String? palette;

  /// Whether it has effects at all.
  final bool effects;

  const Surface({
    this.built = 0,
    this.fill = 0,
    this.palette,
    this.effects = true,
  });

  /// Whether its effects are drawn over what passes under it, rather than
  /// over its own painting.
  bool get glass => built > 0;

  /// Whether it has a colour of its own to set: all but the cards.
  bool get coloured => this != cards;

  static Iterable<Surface> get glasses => values.where((s) => s.glass);

  String label(S s) => s.fx('surface_$name');

  /// What it has out of the box, which is what was built: the ground's
  /// grain and the cards' frost, and each glass's blur.
  List<Effect> get stock => switch (this) {
    ground => [Effect(EffectKind.grain)],
    cards => [
      Effect(EffectKind.grain, const {'depth': cardFrost}),
    ],
    _ when glass => [
      Effect(EffectKind.blur, {'radius': built}),
    ],
    _ => const [],
  };

  /// The cards' frost as built, a white of about 3.4% varying by 1.5%:
  /// the grain laid at 6.82%. Picked from pictures over none, then raised
  /// from 1.25%; a grain twice as large and softened read as noise
  /// (2.11.38).
  static const cardFrost = 6.82;
}

/// What kind of setting a [Param] is, which is the control it gets.
enum ParamType {
  /// A number on a slider.
  amount,

  /// A whole number on a slider.
  whole,

  /// One of [Param.choices], as its index.
  choice,

  /// A colour, as its ARGB value.
  colour,

  /// On or off, as 1 or 0.
  toggle,

  /// A picture's path.
  file,
}

/// One setting of an effect.
@immutable
class Param {
  final String key;
  final ParamType type;
  final double least, most;
  final Object stock;

  /// The words of each choice, as [S.fx] keys.
  final List<String> choices;

  /// What its reading is followed by: `°`, `px`.
  final String unit;

  const Param(
    this.key,
    this.type, {
    this.least = 0,
    this.most = 1,
    required this.stock,
    this.choices = const [],
    this.unit = '',
  });

  String label(S s) => s.fx('p_$key');

  String choiceLabel(S s, int index) => s.fx('c_${choices[index]}');

  /// Where the slider stops, for a whole number one at each.
  int? get divisions => switch (type) {
    ParamType.whole => (most - least).round(),
    ParamType.amount when most - least >= 20 => (most - least).round(),
    ParamType.amount => ((most - least) * 100).round(),
    _ => null,
  };

  /// [value] read back within what this takes, or the stock if it is not
  /// what this takes at all.
  Object tidy(Object? value) => switch (type) {
    ParamType.file => value is String ? value : stock,
    ParamType.colour => value is num ? value.toInt() & 0xFFFFFFFF : stock,
    ParamType.choice =>
      value is num ? value.toInt().clamp(0, choices.length - 1) : stock,
    ParamType.toggle => value is num ? (value != 0 ? 1 : 0) : stock,
    ParamType.whole =>
      value is num ? value.round().clamp(least.round(), most.round()) : stock,
    ParamType.amount =>
      value is num ? value.toDouble().clamp(least, most) : stock,
  };
}

/// Blend modes, as Blur my Shell names them, for the colour and the
/// picture.
const blendModes = [
  'normal',
  'multiply',
  'screen',
  'overlay',
  'darken',
  'lighten',
  'plusDarker',
  'plusLighter',
  'colorDodge',
  'colorBurn',
  'hardLight',
  'softLight',
  'difference',
  'exclusion',
  'hue',
  'saturation',
  'color',
  'luminosity',
];

const _samplings = ['boxcar', 'triangular', 'dirac'];

/// Every effect Blur my Shell's pipelines can be made of, with its
/// settings as it has them. Those drawn by a shader of ours ([shader]) need
/// a renderer that can run one over the screen: Impeller, which the phone
/// has and the desktop does not; there they are passed over.
enum EffectKind {
  /// Caldo's own grain (`assets/grain.png`), painted rather than filtered,
  /// so it is drawn everywhere — the desktop too — and costs no copy of
  /// anything. White, dark on a light theme. Its depth is the grain's
  /// alpha: 6.6% on the ground as built.
  grain('grain', null, [
    Param('depth', ParamType.amount, most: 30, stock: 6.6, unit: '%'),
    Param('size', ParamType.whole, least: 1, most: 8, stock: 1, unit: '×'),
  ]),
  blur('blur', null, [
    Param('radius', ParamType.amount, most: 100, stock: 17.0),
    Param('brightness', ParamType.amount, most: 1.5, stock: 1.0),
  ]),
  color('palette', null, [
    Param('colour', ParamType.colour, stock: 0x40000000),
    Param('blend', ParamType.choice, choices: blendModes, stock: 0),
  ]),
  luminosity('brightness', null, [
    Param('shift', ParamType.amount, least: -1, stock: 0.0),
    Param('multiplier', ParamType.amount, most: 2, stock: 1.0),
    Param('contrast', ParamType.amount, most: 2, stock: 1.0),
    Param('centre', ParamType.amount, stock: 0.5),
    Param('saturation', ParamType.amount, most: 2, stock: 1.0),
  ]),
  noise('noise', 'shaders/fx_noise.frag', [
    Param('amount', ParamType.amount, stock: 0.15),
    Param('lightness', ParamType.amount, most: 2, stock: 0.6),
    Param('size', ParamType.whole, least: 1, most: 8, stock: 1, unit: '×'),
  ]),
  pixelize('pixel', 'shaders/fx_scale.frag', [
    Param('factor', ParamType.whole, least: 1, most: 50, stock: 8),
    Param('sampling', ParamType.choice, choices: _samplings, stock: 0),
  ]),
  derivative('edges', 'shaders/fx_derivative.frag', [
    Param(
      'operation',
      ParamType.choice,
      choices: ['step1', 'step2', 'laplacian'],
      stock: 0,
    ),
  ]),
  image('image', 'shaders/fx_image.frag', [
    Param('path', ParamType.file, stock: ''),
    Param('mix', ParamType.amount, stock: 0.5),
    Param('blend', ParamType.choice, choices: blendModes, stock: 0),
    Param(
      'fit',
      ParamType.choice,
      choices: ['tile', 'stretch', 'fitWidth'],
      stock: 0,
    ),
    Param('opacity', ParamType.amount, stock: 1.0),
  ]),
  refraction('glass', 'shaders/fx_refraction.frag', [
    Param('strength', ParamType.amount, stock: 0.5),
    Param('blurRadius', ParamType.amount, most: 48, stock: 4.0),
    Param('bezel', ParamType.amount, least: 1, most: 120, stock: 24.0),
    Param('thickness', ParamType.amount, least: 0.25, most: 20, stock: 2.0),
    Param('zoom', ParamType.amount, least: 0.5, most: 4, stock: 1.0),
    Param('dispersion', ParamType.amount, stock: 0.2),
    Param('glare', ParamType.amount, stock: 0.4),
    Param(
      'glareAngle',
      ParamType.whole,
      least: -180,
      most: 180,
      stock: -45,
      unit: '°',
    ),
    Param('glow', ParamType.amount, stock: 0.15),
    Param('border', ParamType.amount, stock: 0.3),
    Param('shadow', ParamType.amount, stock: 0.2),
    Param('tint', ParamType.amount, stock: 0.0),
    Param('tintColour', ParamType.colour, stock: 0xFFFFFFFF),
  ]),
  wave('wave', 'shaders/fx_wave.frag', [
    Param('frequency', ParamType.amount, most: 100, stock: 20.0),
    Param('amplitude', ParamType.amount, most: 100, stock: 15.0),
    Param('octaves', ParamType.whole, most: 6, stock: 3),
    Param('dispersion', ParamType.amount, most: 100, stock: 0.0),
    Param('grain', ParamType.amount, most: 100, stock: 0.0),
    Param('saturation', ParamType.amount, most: 2, stock: 1.0),
    Param('brightness', ParamType.amount, most: 2, stock: 1.0),
    Param('zoom', ParamType.amount, least: 0.5, most: 2, stock: 1.0),
    Param('flow', ParamType.toggle, stock: 0),
    Param('speed', ParamType.amount, most: 5, stock: 1.0),
  ]),
  downscale('downscale', 'shaders/fx_scale.frag', [
    Param('factor', ParamType.whole, least: 1, most: 50, stock: 2),
    Param('sampling', ParamType.choice, choices: _samplings, stock: 0),
  ], advanced: true),
  upscale('upscale', 'shaders/fx_scale.frag', [
    Param('factor', ParamType.whole, least: 1, most: 50, stock: 2),
  ], advanced: true),
  rgbToHsl('toHsl', 'shaders/fx_hsl.frag', [], advanced: true),
  hslToRgb('toRgb', 'shaders/fx_hsl.frag', [], advanced: true);

  /// Its icon's name in [effectIcons].
  final String icon;

  /// The shader that draws it, if it is not one of the renderer's own
  /// filters.
  final String? shader;
  final List<Param> params;

  /// Only of use with another (Blur my Shell's "advanced effects"): the
  /// image in another colour space, or in a corner.
  final bool advanced;

  const EffectKind(
    this.icon,
    this.shader,
    this.params, {
    this.advanced = false,
  });

  String label(S s) => s.fx('e_$name');
  String hint(S s) => s.fx('h_$name');

  /// Whether it can be drawn here at all.
  bool get drawn => shader == null || Effects.shaders;
}

/// One effect in a surface's run: its kind and its settings, those not set
/// at their stock.
@immutable
class Effect {
  final EffectKind kind;
  final Map<String, Object> _values;

  /// Those of [values] at their stock are not kept, so one set back to
  /// its stock is the same as one never set.
  Effect(this.kind, [Map<String, Object> values = const {}])
    : _values = {
        for (final param in kind.params)
          if (values.containsKey(param.key))
            if (param.tidy(values[param.key]) case final value
                when value != param.stock)
              param.key: value,
      };

  Object operator [](String key) =>
      _values[key] ?? kind.params.firstWhere((param) => param.key == key).stock;

  double number(String key) => (this[key] as num).toDouble();

  Effect withValue(String key, Object value) =>
      Effect(kind, {..._values, key: value});

  Map<String, Object> toJson() => {'kind': kind.name, ..._values};

  static Effect? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = EffectKind.values.asNameMap()[json['kind']];
    if (kind == null) return null;
    return Effect(kind, {
      for (final MapEntry(:key, :value) in json.entries)
        if (key is String && value is Object && key != 'kind') key: value,
    });
  }

  @override
  bool operator ==(Object other) =>
      other is Effect &&
      other.kind == kind &&
      mapEquals(other.toJson(), toJson());

  @override
  int get hashCode => Object.hash(kind, jsonEncode(toJson()));
}

/// Where a run of effects is drawn, for the few that need to know: the
/// glass's rectangle on the screen and its corners in physical pixels, and
/// the time for a flowing wave.
typedef Placing = ({Rect rect, double radius, double time});

/// Building a surface's effects into the one filter the renderer runs over
/// what is under it.
abstract final class Effects {
  /// Whether this renderer can run our shaders over the screen.
  static bool get shaders => ui.ImageFilter.isShaderFilterSupported;

  static final _programs = <String, ui.FragmentProgram>{};
  static Future<void>? _loading;

  /// Ticks when a shader or a picture comes in, so the glass is drawn again
  /// with it.
  static final ready = ValueNotifier(0);

  /// Loads the shaders, once; until they are in, the effects drawn by them
  /// are passed over.
  static Future<void> load() => _loading ??= () async {
    if (!shaders) return;
    for (final kind in EffectKind.values) {
      final asset = kind.shader;
      if (asset == null || _programs.containsKey(asset)) continue;
      try {
        _programs[asset] = await ui.FragmentProgram.fromAsset(asset);
      } catch (_) {
        // One that will not build is passed over, the rest still drawn.
      }
    }
    ready.value++;
  }();

  static final _pictures = <String, ui.Image?>{};

  /// The picture at [path], once it has been read; null until then, and
  /// for one that cannot be.
  static ui.Image? _picture(String path) {
    if (path.isEmpty) return null;
    if (_pictures.containsKey(path)) return _pictures[path];
    _pictures[path] = null;
    () async {
      try {
        final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
        );
        _pictures[path] = (await codec.getNextFrame()).image;
        ready.value++;
      } catch (_) {}
    }();
    return null;
  }

  /// Whether [effects] need to know where they are drawn.
  static bool placed(List<Effect> effects) =>
      effects.any((e) => e.kind == EffectKind.refraction);

  /// Whether any of [effects] is drawn by a shader of ours. Those read a
  /// copy of the screen of their own: in a [BackdropGroup], sharing its
  /// copy, Impeller drew nothing at all for them.
  static bool shaded(List<Effect> effects) =>
      shaders && effects.any((e) => e.kind.shader != null);

  /// Whether [effects] are drawn afresh every frame.
  static bool flowing(List<Effect> effects) =>
      effects.any((e) => e.kind == EffectKind.wave && e['flow'] == 1);

  /// Whether [effects] are a plain blur and nothing else, as built: the
  /// head then fades it out in bands.
  static bool plainBlur(List<Effect> effects) =>
      effects.length == 1 &&
      effects.single.kind == EffectKind.blur &&
      effects.single.number('brightness') == 1;

  /// The strongest blur in [effects], or 0.
  static double mostBlur(List<Effect> effects) => effects.fold(
    0.0,
    (most, e) =>
        e.kind == EffectKind.blur ? math.max(most, e.number('radius')) : most,
  );

  /// Whether [kind] is laid over evenly rather than run over what is
  /// under: the grain, which the head fades out with its colour.
  static bool laid(EffectKind kind) => kind == EffectKind.grain;

  /// The alpha [effects]' grains come to, one over another.
  static double grainOf(List<Effect> effects) =>
      _over(effects, EffectKind.grain, (e) => e.number('depth') / 100);

  /// The size of [effects]' last grain, or 1.
  static double grainSizeOf(List<Effect> effects) => effects
      .lastWhere(
        (e) => e.kind == EffectKind.grain,
        orElse: () => Effect(EffectKind.grain),
      )
      .number('size');

  static double _over(
    List<Effect> effects,
    EffectKind kind,
    double Function(Effect) alpha,
  ) =>
      1 -
      effects
          .where((e) => e.kind == kind)
          .fold(1.0, (clear, e) => clear * (1 - alpha(e).clamp(0, 1)));

  /// [effects] as they are drawn, first to last: filters, a new one at
  /// each shader that comes after a blur, and the grains between them.
  /// Composed after a blur, a shader was handed the blur's own smaller
  /// copy of the screen, and drew grain in blocks the blur's size; run
  /// over what the blur left, it draws at the screen's own pixels. A blur
  /// alone, or a blur and the colour over it, is one stage.
  ///
  /// Each blur at [blurShare] of its own, for the head's bands; each grain
  /// at [grainShare] of its own, for a card that is done. [colour] is a
  /// glass's own, laid over all of them. [ratio] is the screen's pixels to
  /// a point: the settings are in points, the shaders draw in pixels.
  static List<EffectStage> stages(
    List<Effect> effects, {
    required double ratio,
    double blurShare = 1,
    double grainShare = 1,
    Color? colour,
    Placing? at,
  }) {
    final all = <EffectStage>[];
    ui.ImageFilter? stage;
    var blurred = false;
    void close() {
      if (stage case final filter?) all.add(FilterStage(filter));
      stage = null;
      blurred = false;
    }

    for (final effect in effects) {
      if (effect.kind == EffectKind.grain) {
        final alpha = (effect.number('depth') / 100 * grainShare).clamp(
          0.0,
          1.0,
        );
        if (alpha <= 0) continue;
        close();
        all.add(GrainStage(alpha, effect.number('size')));
        continue;
      }
      final one = _filter(effect, ratio, blurShare, at);
      if (one == null) continue;
      if (stage != null && blurred && effect.kind.shader != null) close();
      stage = switch (stage) {
        final inner? => ui.ImageFilter.compose(outer: one, inner: inner),
        null => one,
      };
      if (effect.kind == EffectKind.blur) blurred = true;
    }
    if (colour != null && colour.a > 0) {
      final over = ColorFilter.mode(colour, BlendMode.srcOver);
      stage = switch (stage) {
        final inner? => ui.ImageFilter.compose(outer: over, inner: inner),
        null => over,
      };
    }
    close();
    return all;
  }

  /// Paints [paint] through [stages] on [canvas] within [bounds]: each
  /// filter a layer over what came before it, each grain painted over
  /// what it holds ([grain]). For the ground and the cards, whose effects
  /// are drawn over their own painting.
  static void paintThrough(
    Canvas canvas,
    Rect bounds,
    List<EffectStage> stages,
    VoidCallback paint,
    void Function(GrainStage grain) grain,
  ) {
    void upTo(int i) {
      if (i < 0) return paint();
      switch (stages[i]) {
        case FilterStage(:final filter):
          canvas.saveLayer(bounds, Paint()..imageFilter = filter);
          upTo(i - 1);
          canvas.restore();
        case final GrainStage g:
          upTo(i - 1);
          grain(g);
      }
    }

    upTo(stages.length - 1);
  }

  static ui.ImageFilter? _filter(
    Effect e,
    double ratio,
    double blurShare,
    Placing? at,
  ) {
    switch (e.kind) {
      case EffectKind.grain:
        return null;
      case EffectKind.blur:
        final sigma = e.number('radius') * blurShare;
        final light = e.number('brightness');
        final blur = sigma > 0
            ? ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.mirror,
              )
            : null;
        if (light == 1) return blur;
        final dim = ColorFilter.matrix(_scale(light, light, light));
        return blur == null
            ? dim
            : ui.ImageFilter.compose(outer: dim, inner: blur);
      case EffectKind.color:
        return colourFilter(Color(e['colour'] as int), e['blend'] as int);
      case EffectKind.luminosity:
        return ColorFilter.matrix(
          luminosity(
            shift: e.number('shift'),
            multiplier: e.number('multiplier'),
            contrast: e.number('contrast'),
            centre: e.number('centre'),
            saturation: e.number('saturation'),
          ),
        );
      default:
        return _shaded(e, ratio, at);
    }
  }

  /// The colour effect: [colour] laid over in Blur my Shell's [blend]
  /// mode. All but "plus darker" are the renderer's own; that one is the
  /// colour less one added on, which a matrix does.
  static ColorFilter colourFilter(Color colour, int blend) {
    final mode = switch (blendModes[blend]) {
      'normal' => BlendMode.srcOver,
      'multiply' => BlendMode.multiply,
      'screen' => BlendMode.screen,
      'overlay' => BlendMode.overlay,
      'darken' => BlendMode.darken,
      'lighten' => BlendMode.lighten,
      'plusLighter' => BlendMode.plus,
      'colorDodge' => BlendMode.colorDodge,
      'colorBurn' => BlendMode.colorBurn,
      'hardLight' => BlendMode.hardLight,
      'softLight' => BlendMode.softLight,
      'difference' => BlendMode.difference,
      'exclusion' => BlendMode.exclusion,
      'hue' => BlendMode.hue,
      'saturation' => BlendMode.saturation,
      'color' => BlendMode.color,
      'luminosity' => BlendMode.luminosity,
      _ => null,
    };
    if (mode != null) return ColorFilter.mode(colour, mode);
    final a = colour.a;
    double less(double c) => (c - 1) * a * 255;
    return ColorFilter.matrix([
      1, 0, 0, 0, less(colour.r), //
      0, 1, 0, 0, less(colour.g),
      0, 0, 1, 0, less(colour.b),
      0, 0, 0, 1, 0,
    ]);
  }

  static List<double> _scale(double r, double g, double b) => [
    r, 0, 0, 0, 0, //
    0, g, 0, 0, 0,
    0, 0, b, 0, 0,
    0, 0, 0, 1, 0,
  ];

  /// Blur my Shell's luminosity as one colour matrix: the brightness
  /// multiplied and shifted, the contrast spread about [centre], then the
  /// saturation. Offsets are on 0–255, as the renderer takes them.
  static List<double> luminosity({
    double shift = 0,
    double multiplier = 1,
    double contrast = 1,
    double centre = 0.5,
    double saturation = 1,
  }) {
    // c' = (c·m + shift − centre)·k + centre
    final gain = multiplier * contrast;
    final offset = ((shift - centre) * contrast + centre) * 255;
    // Rec. 709 weights, as a luminance.
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final s = saturation, t = 1 - saturation;
    final rows = [
      [t * lr + s, t * lg, t * lb],
      [t * lr, t * lg + s, t * lb],
      [t * lr, t * lg, t * lb + s],
    ];
    return [
      for (final row in rows) ...[
        for (final w in row) w * gain,
        0,
        // The saturation's rows each sum to one, so the offset passes
        // through as it is.
        offset,
      ],
      0,
      0,
      0,
      1,
      0,
    ];
  }

  static ui.ImageFilter? _shaded(Effect e, double ratio, Placing? at) {
    if (!shaders) return null;
    final program = _programs[e.kind.shader];
    if (program == null) return null;
    final shader = program.fragmentShader();
    // 0 and 1 are the size, which the renderer sets.
    var i = 2;
    void put(double v) => shader.setFloat(i++, v);
    void colour(int argb) {
      final c = Color(argb);
      put(c.r);
      put(c.g);
      put(c.b);
      put(c.a);
    }

    switch (e.kind) {
      case EffectKind.noise:
        put(e.number('amount'));
        put(e.number('lightness'));
        put(e.number('size'));
      case EffectKind.pixelize || EffectKind.downscale || EffectKind.upscale:
        put(switch (e.kind) {
          EffectKind.pixelize => 0,
          EffectKind.downscale => 1,
          _ => 2,
        });
        // Pixelize's cells are in points, as on the screen they are seen;
        // the corner effects' scale is the image's own.
        put(
          e.kind == EffectKind.pixelize
              ? e.number('factor') * ratio
              : e.number('factor'),
        );
        put(e.kind == EffectKind.upscale ? 2 : e.number('sampling'));
      case EffectKind.derivative:
        put(e.number('operation'));
      case EffectKind.rgbToHsl || EffectKind.hslToRgb:
        put(e.kind == EffectKind.rgbToHsl ? 0 : 1);
      case EffectKind.image:
        final picture = _picture(e['path'] as String);
        if (picture == null) return null;
        put(picture.width.toDouble());
        put(picture.height.toDouble());
        put(e.number('mix'));
        put(e.number('blend'));
        put(e.number('fit'));
        put(e.number('opacity'));
        shader.setImageSampler(1, picture);
      case EffectKind.refraction:
        // Nowhere to bend it round until the glass has been placed.
        if (at == null) return null;
        put(at.rect.left);
        put(at.rect.top);
        put(at.rect.width);
        put(at.rect.height);
        put(at.radius);
        put(e.number('strength'));
        put(e.number('blurRadius') * ratio);
        put(e.number('bezel') * ratio);
        put(e.number('thickness'));
        put(e.number('zoom'));
        put(e.number('dispersion'));
        put(e.number('glare'));
        put(e.number('glareAngle') * math.pi / 180);
        put(e.number('glow'));
        put(e.number('border'));
        put(e.number('shadow'));
        put(e.number('tint'));
        colour(e['tintColour'] as int);
      case EffectKind.wave:
        put(e.number('frequency'));
        put(e.number('amplitude') * ratio);
        put(e.number('octaves'));
        put(e.number('dispersion') * ratio);
        put(e.number('grain'));
        put(e.number('saturation'));
        put(e.number('brightness'));
        put(e.number('zoom'));
        put(e['flow'] == 1 ? (at?.time ?? 0) * e.number('speed') : 0);
        put(ratio);
      default:
        return null;
    }
    return ui.ImageFilter.shader(shader);
  }
}

/// One step of a run as drawn ([Effects.stages]).
sealed class EffectStage {
  const EffectStage();
}

/// A filter run over what is under, or over what the steps before drew.
final class FilterStage extends EffectStage {
  final ui.ImageFilter filter;

  const FilterStage(this.filter);
}

/// The grain painted over what the steps before drew, at [alpha], a
/// texel to [size] of the screen's pixels.
final class GrainStage extends EffectStage {
  final double alpha, size;

  const GrainStage(this.alpha, this.size);
}

/// Reads one surface's run as [Look] keeps it; unreadable effects are
/// passed over.
List<Effect> effectsFromJson(Object? json) => [
  if (json is List)
    for (final item in json) ?Effect.fromJson(item),
];
