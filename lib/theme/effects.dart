import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../l10n/strings.dart';

/// Where a [Surface] is listed in Settings › Appearance › Surfaces, like
/// with like: what is everywhere, what pops up, what is touched, what is
/// read, and the colours alone.
enum SurfaceGroup { everywhere, popups, controls, content, colours }

/// Every part of the app Settings › Appearance › Surfaces sets, the like
/// ones as one (asked 2026-12-02: fifty-odd were too many to set): its
/// colour, for the theme in force, and — all but the words, the lines and
/// the signals — a run of effects, as Blur my Shell has one for each part
/// of the shell. One whose effects have a blur is a glass ([Effects.glassy]):
/// they run over what passes under it, with its colour laid over them;
/// without, it is filled with its colour and has its effects drawn over
/// that. Either is let through at its colour's alpha. The colour is never
/// an effect.
///
/// Out of the box each is what was built. Where the parts made one were
/// built apart — a text field and the chat's frosted field, a dialog and a
/// sheet — each keeps what it was built with (`SurfaceBox`'s `colour`,
/// `effects`) until the surface's own is set.
enum Surface {
  /// Every screen.
  ground(SurfaceGroup.everywhere, palette: 'bg', owns: true),

  /// What stands over the top of every screen: the status bar, the
  /// header, the row of groups. The ground, whole, as built; at 65% over a
  /// blur, once one is set.
  head(
    SurfaceGroup.everywhere,
    palette: 'bg',
    blurred: true,
    fill: 0.65,
    solidFill: 1,
  ),

  /// The floating tab bar and the plus above its end: the raised grey,
  /// whole, as built; at 60% over a blur, once one is set.
  bar(
    SurfaceGroup.everywhere,
    palette: 'panelHi',
    blurred: true,
    fill: 0.6,
    solidFill: 1,
  ),

  /// A desktop's menu down the side, and its task form on the other.
  sidebar(SurfaceGroup.everywhere, palette: 'sidebar', owns: true),

  /// Sheets, dialogs and the desktop's search: what rises over a screen.
  /// As built a sheet is the ground, a dialog the panel.
  popups(SurfaceGroup.popups, palette: 'bg'),

  /// Menus and snack bars: the raised grey.
  menus(SurfaceGroup.popups, palette: 'panelHi', owns: true),

  /// What is laid over a screen behind a popup: black at half. With a blur
  /// it frosts the screen behind.
  dim(SurfaceGroup.popups, fixed: Color(0xFF000000), fill: 0.5),

  /// Every text field: the add field, the search, the chat's.
  field(SurfaceGroup.controls, palette: 'field', owns: true),

  /// The group chips, a message's files waiting to go, what is to be sent
  /// later.
  chips(SurfaceGroup.controls, palette: 'field'),

  /// Pills and buttons: Today, the counts, buttons, a chat's day and
  /// subchats, the switches between views.
  pills(SurfaceGroup.controls, palette: 'panel'),

  /// The bars that stand in for the add field: Undo, what is picked out,
  /// putting off, editing a message, a terminal's keys.
  actionBars(SurfaceGroup.controls, palette: 'field'),

  /// The cards: each one's pane, under its words. Their colour is each
  /// task's own.
  cards(SurfaceGroup.content),

  /// The raised grey: Settings' rows, the day under the calendar and its
  /// sheet, the board's lanes, the task form's tiles, the vault's rows.
  panel(SurfaceGroup.content, palette: 'panel', owns: true),

  /// The month's grid.
  calendar(SurfaceGroup.content, palette: 'calendar', owns: true),

  /// What the user wrote in a chat.
  bubble(SurfaceGroup.content, palette: 'panelHi'),

  /// What an agent shows in a chat beside its words: tools at work,
  /// questions, limits, code and tables, messages from other chats.
  chatCards(SurfaceGroup.content, palette: 'panel'),

  /// The words, and the quieter words beside them.
  text(SurfaceGroup.colours, palette: 'text', owns: true, effects: false),
  muted(SurfaceGroup.colours, palette: 'muted', owns: true, effects: false),
  faint(SurfaceGroup.colours, palette: 'faint', owns: true, effects: false),

  /// Hairlines and the rims of sheets and dialogs.
  lines(SurfaceGroup.colours, palette: 'border', owns: true, effects: false),

  /// The colours that say something: danger, overdue, Sundays, holidays,
  /// a usage limit, a task in progress, the priorities ([Signal]).
  signals(SurfaceGroup.colours, effects: false);

  final SurfaceGroup group;

  /// The palette's colour (`AppPalette`) it is made of.
  final String? palette;

  /// Its colour when it is not the palette's: the dim's black.
  final Color? fixed;

  /// Whether its colour, when set, is laid over the palette's, so what
  /// reads the palette — what no surface draws yet — follows it.
  final bool owns;

  /// Whether it was built with a blur, and so a glass, until 2.66: what a
  /// look kept from before then read it as ([Look]'s `_glassAsBlurs`).
  final bool blurred;

  /// The alpha its colour is laid at as built, as a glass.
  final double fill;

  /// The alpha its colour is laid at as built with no blur under it: the
  /// head and the bar, which were glass, are whole without one. At 94%
  /// the cards passing under still read through the words on them.
  final double? solidFill;

  /// Whether it has effects at all.
  final bool effects;

  const Surface(
    this.group, {
    this.palette,
    this.fixed,
    this.owns = false,
    this.blurred = false,
    this.fill = 1,
    this.solidFill,
    this.effects = true,
  });

  /// The alpha its colour is laid at as built, as a [glass] or not.
  double fillAs({required bool glass}) => glass ? fill : solidFill ?? fill;

  /// The blur a glass was built with, and the one a look kept from before
  /// one was a glass's own is read with.
  static const blur = 17.0;

  /// Whether it has a colour of its own to set: all but the cards, whose
  /// colour is each task's, and the signals, which are several.
  bool get coloured => this != cards && this != signals;

  /// The surfaces of [group], in their order.
  static Iterable<Surface> of(SurfaceGroup group) =>
      values.where((s) => s.group == group);

  /// Those with effects.
  static Iterable<Surface> get withEffects => values.where((s) => s.effects);

  String label(S s) => s.fx('surface_$name');

  /// What it has out of the box: nothing. The head and the bar were a
  /// blur each until 2.66; any blur reads a copy of the screen drawn so
  /// far, and on a phone that copy was most of what each frame cost the
  /// GPU — Schedule at 110 frames a second, the calendar at 50. A blur is
  /// still there to be set, at that price.
  List<Effect> get stock => const [];
}

/// The colours that say something, set on the Signals page: the same in
/// both themes.
enum Signal {
  danger(Color(0xFFE5686B)),
  overdue(Color(0xFFE05252)),
  weekend(Color(0xFFE06C75)),
  holiday(Color(0xFF35A06A)),
  limit(Color(0xFFE0A040)),
  inProgress(Color(0xFF579DFF)),
  priorityHigh(Color(0xFFEF4444)),
  priorityMedium(Color(0xFFF59E0B)),
  priorityLow(Color(0xFF60A5FA));

  /// As built.
  final Color stock;

  const Signal(this.stock);

  String label(S s) => s.fx('signal_$name');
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

/// The effects a surface's run is made of: those of Blur my Shell's that
/// read as a look rather than a trick. Its pixelize, edges, vapour wave and
/// colour-space and corner effects were dropped, and Caldo's own grain
/// (asked 2026-12-07); a look kept with one passes it over
/// ([Effect.fromJson]). Those drawn by a shader of ours ([shader]) need
/// a renderer that can run one over the screen: Impeller, which the phone
/// has and the desktop does not; there they are passed over.
enum EffectKind {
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

  /// Blur my Shell's noise, its two settings as it has them: how far each
  /// pixel strays from its colour, and whether lighter, darker or both.
  /// Random at every pixel and read off what is under, so it needs a
  /// shader.
  noise('noise', 'shaders/fx_noise.frag', [
    Param('noise', ParamType.amount, stock: 0.4),
    Param('lightness', ParamType.amount, most: 2, stock: 1.0),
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
  ]);

  /// Its icon's name in [effectIcons].
  final String icon;

  /// The shader that draws it, if it is not one of the renderer's own
  /// filters.
  final String? shader;
  final List<Param> params;

  const EffectKind(this.icon, this.shader, this.params);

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
    // The noise's strength was once named its amount, and its lightness
    // was the grey it was mixed with, which reads as nothing now.
    if (json case {'kind': 'noise', 'amount': final Object amount}) {
      return Effect(EffectKind.noise, {'noise': amount});
    }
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

  // Kept: a run is looked up by its effects on every frame it is built
  // ([Effects.stages]), and encoding them each time was most of that.
  @override
  late final int hashCode = Object.hash(kind, jsonEncode(toJson()));
}

/// Where a run of effects is drawn, for the liquid glass: the glass's
/// rectangle on the screen and its corners in physical pixels.
typedef Placing = ({Rect rect, double radius});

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
    _changed();
  }();

  /// A shader or a picture has come in: what was built without it is
  /// built again.
  static void _changed() {
    _built.clear();
    ready.value++;
  }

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
        _changed();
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
      shaders && effects.any(_hasShaderWork);

  /// A shader with no contribution costs no backdrop copy.
  static bool _hasShaderWork(Effect effect) => switch (effect.kind) {
    EffectKind.noise => effect.number('noise') > 0,
    EffectKind.image =>
      effect.number('mix') > 0 && effect.number('opacity') > 0,
    _ => effect.kind.shader != null,
  };

  /// Whether [effects] make a glass: a blur, or the liquid glass, which
  /// has one of its own, reads what is under it — over a surface's own
  /// fill either would draw nothing. Asked 2026-12-07 in place of a switch.
  static bool glassy(List<Effect> effects) => effects.any(
    (e) => e.kind == EffectKind.blur || e.kind == EffectKind.refraction,
  );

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

  /// [effects] as they are drawn, first to last: filters, a new one at
  /// each shader that comes after a blur. Composed after a blur, a shader
  /// was handed the blur's own smaller copy of the screen, and drew in
  /// blocks the blur's size; run over what the blur left, it draws at the
  /// screen's own pixels. A blur alone, or a blur and the colour over it,
  /// is one stage.
  ///
  /// Each blur at [blurShare] of its own, for the head's bands. [colour]
  /// is a glass's own, laid over all of them. [ratio] is the screen's
  /// pixels to a point: the settings are in points, the shaders draw in
  /// pixels.
  ///
  /// The same run asked for again is handed the same filters: a surface is
  /// built again on every frame of the calendar opening and a card painted
  /// on every frame of a scroll, and new filters each time were a shader
  /// made afresh for each, and a layer the renderer could not keep.
  static List<ui.ImageFilter> stages(
    List<Effect> effects, {
    required double ratio,
    double blurShare = 1,
    Color? colour,
    Placing? at,
  }) {
    // Only the liquid glass reads where it is: a run without it is the
    // same wherever it is drawn.
    final key = _StagesKey(
      effects,
      ratio,
      blurShare,
      colour,
      placed(effects) ? at : null,
    );
    final kept = _built.remove(key);
    if (kept != null) return _built[key] = kept;
    final made = _stages(
      effects,
      ratio: ratio,
      blurShare: blurShare,
      colour: colour,
      at: at,
    );
    _built[key] = made;
    if (_built.length > _kept) _built.remove(_built.keys.first);
    return made;
  }

  /// Runs built lately, the latest last.
  static final _built = <_StagesKey, List<ui.ImageFilter>>{};

  /// How many are kept: the head's bands, the bar, each size of card on a
  /// screen, a liquid glass moving.
  static const _kept = 96;

  static List<ui.ImageFilter> _stages(
    List<Effect> effects, {
    required double ratio,
    required double blurShare,
    required Color? colour,
    required Placing? at,
  }) {
    final all = <ui.ImageFilter>[];
    ui.ImageFilter? stage;
    var blurred = false;
    void close() {
      if (stage case final filter?) all.add(filter);
      stage = null;
      blurred = false;
    }

    for (final effect in effects) {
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
  /// filter a layer over what came before it. For the surfaces without a
  /// blur and the cards, whose effects are drawn over their own painting.
  static void paintThrough(
    Canvas canvas,
    Rect bounds,
    List<ui.ImageFilter> stages,
    VoidCallback paint,
  ) {
    for (final filter in stages.reversed) {
      canvas.saveLayer(bounds, Paint()..imageFilter = filter);
    }
    paint();
    for (var i = 0; i < stages.length; i++) {
      canvas.restore();
    }
  }

  static ui.ImageFilter? _filter(
    Effect e,
    double ratio,
    double blurShare,
    Placing? at,
  ) {
    switch (e.kind) {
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
    if (!shaders || !_hasShaderWork(e)) return null;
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
        put(e.number('noise'));
        put(e.number('lightness'));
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
      default:
        return null;
    }
    return ui.ImageFilter.shader(shader);
  }
}

/// What [Effects.stages] were built from.
@immutable
class _StagesKey {
  final List<Effect> effects;
  final double ratio, blurShare;
  final Color? colour;
  final Placing? at;

  _StagesKey(this.effects, this.ratio, this.blurShare, this.colour, this.at);

  @override
  bool operator ==(Object other) =>
      other is _StagesKey &&
      other.ratio == ratio &&
      other.blurShare == blurShare &&
      other.colour == colour &&
      other.at == at &&
      listEquals(other.effects, effects);

  @override
  late final int hashCode = Object.hash(
    Object.hashAll(effects),
    ratio,
    blurShare,
    colour,
    at,
  );
}

/// Reads one surface's run as [Look] keeps it; unreadable effects are
/// passed over.
List<Effect> effectsFromJson(Object? json) => [
  if (json is List)
    for (final item in json) ?Effect.fromJson(item),
];
