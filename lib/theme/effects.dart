import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../l10n/strings.dart';
import 'effect_pixels.dart';

/// Where a [Surface] is listed in Settings › Appearance › Surfaces, like
/// with like: what is everywhere, what pops up, what is touched, what is
/// read, and the colours alone.
enum SurfaceGroup { everywhere, popups, controls, content, chat, colours }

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
/// built apart — a dialog and a sheet, for example — each keeps what it
/// was built with (`SurfaceBox`'s `colour`,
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

  /// The pill behind the picked tab in the tab bar: the field's grey a
  /// little toward the muted words ([AppPalette.tabSelection]), whole, as
  /// built; at 60% over a blur, as the bar is, once one is set.
  selection(SurfaceGroup.everywhere, fill: 0.6, solidFill: 1),

  /// The glyph on the picked tab or sidebar entry.
  selectedTabIcons(SurfaceGroup.everywhere, palette: 'text', effects: false),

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

  /// General text fields, including the add field and search. A blur set
  /// on them is a frost drawn over the screen's colour, never a glass
  /// ([frosts]).
  field(SurfaceGroup.controls, palette: 'field', owns: true, frosts: false),

  /// The group chips, a message's files waiting to go, what is to be sent
  /// later.
  chips(SurfaceGroup.controls, palette: 'field'),

  /// The islands: the tracks tabs run in (the groups over Schedule, the
  /// calendar and the board, the projects over Agents) and the pieces of a
  /// chat's head (asked 2026-12-09, as Telegram's). The fields' grey let
  /// half through, as built. Drawn as the fields until set apart (asked
  /// 2026-12-09): a track floating over the chats is a glass worth its
  /// blur, a field is not. Stored as `folders` before v7.
  islands(SurfaceGroup.controls, palette: 'field', fill: 0.45),

  /// Pills and buttons: Today, the counts, buttons, a chat's day, the
  /// switches between views.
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

  /// The compact field for writing a message, with its own frost.
  messageBar(SurfaceGroup.chat, palette: 'field', fill: 0.72, frosts: false),

  /// The chat's Send, Stop and Start button. Its ready state uses the
  /// accent in the absence of a custom colour.
  sendButton(SurfaceGroup.chat, palette: 'panelHi'),

  /// The usage limit and auto-resume card at the foot of the transcript.
  usageLimit(SurfaceGroup.chat, palette: 'panel'),

  /// What the user wrote in a chat.
  bubble(SurfaceGroup.chat, palette: 'panelHi'),

  /// What an agent shows in a chat beside its words: tools at work,
  /// questions, code and tables, messages from other chats.
  chatCards(SurfaceGroup.chat, palette: 'panel'),

  /// The lines in the Agents list. Until set, they follow the root chat's
  /// project colour, with secondary text as the fallback.
  subchatLines(SurfaceGroup.chat, palette: 'muted', effects: false),

  /// The flat tint over the Gallery sheet where a thumbnail is still absent.
  galleryPlaceholders(
    SurfaceGroup.chat,
    palette: 'text',
    fill: 0.08,
    effects: false,
  ),

  /// The words, and the quieter words beside them.
  text(SurfaceGroup.colours, palette: 'text', owns: true, effects: false),
  muted(SurfaceGroup.colours, palette: 'muted', owns: true, effects: false),
  faint(SurfaceGroup.colours, palette: 'faint', owns: true, effects: false),

  /// Hairlines and the rims of sheets and dialogs.
  lines(SurfaceGroup.colours, palette: 'border', owns: true, effects: false),

  /// The outline round the tab bar and its plus, and the fields and bars
  /// that take their place or match them (`AppPalette.rim`).
  outlines(SurfaceGroup.colours, palette: 'rim', owns: true, effects: false),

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

  /// Whether a blur set on it reads what passes under it, as a glass.
  /// The fields' does not (asked 2026-12-09: no need for a true blur
  /// there): each read a copy of the screen for a frost hardly seen, so
  /// theirs is drawn as a frost over the screen's own colour, made whole
  /// (`SurfaceBox.drawnOf`).
  final bool frosts;

  const Surface(
    this.group, {
    this.palette,
    this.fixed,
    this.owns = false,
    this.blurred = false,
    this.fill = 1,
    this.solidFill,
    this.effects = true,
    this.frosts = true,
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

  /// The message bar frosts over a solid fill. The head and the bar were a
  /// blur each until 2.66; any blur reads a copy of the screen drawn so
  /// far, and on a phone that copy was most of what each frame cost the
  /// GPU — Schedule at 110 frames a second, the calendar at 50. A blur is
  /// still there to be set, at that price.
  List<Effect> get stock => this == messageBar ? _messageFrost : const [];

  static final _messageFrost = List<Effect>.unmodifiable([
    Effect(EffectKind.blur, const {'radius': 12.0}),
  ]);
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
    Param('blurRadius', ParamType.amount, most: 48, stock: 10.0),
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
  bool get drawn => shader == null || this == refraction || Effects.shaders;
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

  /// Draws a surface's effect partway from clear to its configured look.
  Effect atStrength(double strength) {
    if (kind == EffectKind.color) {
      final tint = Color(this['colour'] as int);
      return withValue(
        'colour',
        tint.withValues(alpha: tint.a * strength).toARGB32(),
      );
    }
    final neutral = switch (kind) {
      EffectKind.blur => const {'radius': 0.0, 'brightness': 1.0},
      EffectKind.color => const <String, double>{},
      EffectKind.luminosity => const {
        'shift': 0.0,
        'multiplier': 1.0,
        'contrast': 1.0,
        'saturation': 1.0,
      },
      EffectKind.noise => const {'noise': 0.0},
      EffectKind.image => const {'opacity': 0.0},
      EffectKind.refraction => const {
        'strength': 0.0,
        'blurRadius': 0.0,
        'zoom': 1.0,
        'glare': 0.0,
        'glow': 0.0,
        'border': 0.0,
        'shadow': 0.0,
        'tint': 0.0,
      },
    };
    return Effect(kind, {
      ..._values,
      for (final MapEntry(key: key, value: clear) in neutral.entries)
        key: clear + (number(key) - clear) * strength,
    });
  }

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
    // Tiles, made or still being made, were made without it: let go of,
    // their holders built or painted again from new ones.
    _slots.clear();
    _idle.clear();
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
      effects.any((e) => e.kind == EffectKind.refraction && _hasShaderWork(e));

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
    EffectKind.refraction =>
      effect.number('strength') > 0 ||
          effect.number('zoom') != 1 ||
          effect.number('glare') > 0 ||
          effect.number('glow') > 0 ||
          effect.number('border') > 0 ||
          effect.number('shadow') > 0 ||
          effect.number('tint') > 0,
    _ => effect.kind.shader != null,
  };

  /// Whether [effects] make a glass: a blur, or the liquid glass, which
  /// has one of its own, reads what is under it — over a surface's own
  /// fill either would draw nothing. Asked 2026-12-07 in place of a switch.
  static bool glassy(List<Effect> effects) => effects.any(
    (e) => e.kind == EffectKind.blur || e.kind == EffectKind.refraction,
  );

  static bool liquidGlass(List<Effect> effects) =>
      effects.any((e) => e.kind == EffectKind.refraction);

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

  /// The blur, as a share of its own, of the [serial]th glass: a hair
  /// short of it, each of eight in turn a hair further. Where every glass
  /// reading one copy of the screen ([BackdropGroup]) has the same filter,
  /// Impeller filters the whole copy once for them all — the whole screen,
  /// for a head, a bar and a plus that cover a fifth of it, or the cards
  /// in sight; that cost a frame on Agents a third more than filtering
  /// each glass's own. Consecutive glasses with the same blur settings
  /// get different filters, so a group containing both can filter each
  /// glass's area separately. The eight values repeat to reuse filters.
  static double apart(int serial) => 1 - (serial % 8 + 1) / 10000;

  /// The head's, apart from every other glass's ([apart]): it reads the
  /// shell's copy with the tab bar and the plus.
  static const headApart = 0.998;

  /// The plus uses the bar's surface and shares the shell's backdrop copy.
  static const plusApart = 0.997;

  /// Runs built lately, the latest last.
  static final _built = <_StagesKey, List<ui.ImageFilter>>{};

  /// How many are kept: the head's bands, the bar, each size of card on a
  /// screen, a liquid glass moving.
  static const _kept = 96;

  /// [effects] with each colour just before a blur that can as well come
  /// after it ([_passesBlur]) put after it, for the same picture at less
  /// cost: before, the colour is laid over every pixel the blur reads, at
  /// the screen's own size, in each of the head's bands; after, over the
  /// blur's small copy of what it covers.
  @visibleForTesting
  static List<Effect> blurFirst(List<Effect> effects) {
    if (!effects.any(_passesBlur)) return effects;
    final ordered = <Effect>[];
    final waiting = <Effect>[];
    for (final effect in effects) {
      if (_passesBlur(effect)) {
        waiting.add(effect);
        continue;
      }
      // A blur that dims or brightens does so after it, which a colour
      // laid over does not pass.
      if (effect.kind == EffectKind.blur && effect.number('brightness') == 1) {
        ordered
          ..add(effect)
          ..addAll(waiting);
      } else {
        ordered
          ..addAll(waiting)
          ..add(effect);
      }
      waiting.clear();
    }
    return ordered..addAll(waiting);
  }

  /// Whether [effect] makes the same of a blur of what is under as a blur
  /// makes of it: a colour laid over in a blend that is a sum of each
  /// pixel's own, never past black or white — the same weighted sum the
  /// blur takes, taken before or after. What is under a glass is the
  /// screen, whole. The rest of the blends bend at a pixel's own
  /// brightness, and plus lighter and darker clip there.
  static bool _passesBlur(Effect effect) =>
      effect.kind == EffectKind.color &&
      const {
        'normal',
        'multiply',
        'screen',
        'hardLight',
        'exclusion',
      }.contains(blendModes[effect['blend'] as int]);

  static List<ui.ImageFilter> _stages(
    List<Effect> effects, {
    required double ratio,
    required double blurShare,
    required Color? colour,
    required Placing? at,
  }) {
    final all = <ui.ImageFilter>[];
    ui.ImageFilter? stage;
    var blurred = false, withShader = false, withLens = false;
    void close() {
      if (stage case final filter?) {
        all.add(filter);
        if (withShader) _withShaders[filter] = true;
        if (withLens) _withLenses[filter] = true;
      }
      stage = null;
      blurred = false;
      withShader = false;
      withLens = false;
    }

    void add(ui.ImageFilter filter, {bool blur = false, EffectKind? shader}) {
      if (blurred && shader != null) close();
      stage = switch (stage) {
        final inner? => ui.ImageFilter.compose(outer: filter, inner: inner),
        null => filter,
      };
      blurred |= blur;
      withShader |= shader != null;
      withLens |= shader == EffectKind.refraction;
    }

    for (final effect in blurFirst(effects)) {
      if (effect.kind == EffectKind.refraction) {
        // Frost the backdrop with a Gaussian before the lens bends it and
        // lights the rim. The frost also draws without runtime shaders.
        final sigma = effect.number('blurRadius') * blurShare;
        if (sigma > 0) add(_gaussian(sigma), blur: true);
      }
      if (_filter(effect, ratio, blurShare, at) case final filter?) {
        add(
          filter,
          blur: effect.kind == EffectKind.blur,
          shader: effect.kind.shader == null ? null : effect.kind,
        );
      }
    }
    if (colour != null && colour.a > 0) {
      add(ColorFilter.mode(colour, BlendMode.srcOver));
    }
    close();
    return all;
  }

  /// Stages ([stages]) with a shader of ours in them.
  static final _withShaders = Expando<bool>();

  /// Whether [stage], one of [stages]', has a shader of ours in it, and so
  /// must read a copy of the screen of its own ([shaded]).
  static bool shadedStage(ui.ImageFilter stage) => _withShaders[stage] ?? false;

  static final _withLenses = Expando<bool>();

  /// Whether this stage's shader uses screen coordinates.
  static bool placedStage(ui.ImageFilter stage) => _withLenses[stage] ?? false;

  /// Paints [shape] filled with [colour] and [effects] drawn over that
  /// fill alone: a surface without a blur, a card's pane.
  ///
  /// A fill is the same everywhere, so what the effects make of it is too —
  /// one colour, painted as it is ([fillOf]) — but for the noise, which
  /// only differs pixel by pixel. That is drawn once, into a tile
  /// ([tileOf]), and the shape is painted with the tile laid edge to edge:
  /// one plain draw. Run as filters over a layer of its own,
  /// as before, each card and each solid surface cost a pass of the GPU
  /// off the screen, every frame; with noise on the cards, the ground and
  /// the calendar, those were most of what a frame of a scroll cost.
  /// [ratio] is the screen's pixels to a point: the tile is drawn a pixel
  /// of it to a pixel of the screen. Until the tile is made, the effects
  /// are run over a layer as they were; its [TileSlot] tells when it is in.
  /// [opacity] lets it through at that much; [origin], where the tile is
  /// laid from, is the shape's corner unless a surface painted in parts
  /// lays them all from one; those parts are not [smooth]ed at their
  /// edges. [grainBounds] limits the tile work for partially visible surfaces.
  static void paintSolid(
    Canvas canvas,
    RRect shape,
    Color colour,
    List<Effect> effects,
    double ratio, {
    double opacity = 1,
    Offset? origin,
    bool smooth = true,
    Rect? grainBounds,
  }) {
    final stages = Effects.stages(
      effects,
      ratio: ratio,
      // A layer's shader is handed the layer, not the screen.
      at: (
        rect: Offset.zero & shape.outerRect.size * ratio,
        radius: shape.tlRadiusX * ratio,
      ),
    );
    if (stages.isEmpty) {
      if (colour.a > 0) {
        canvas.drawRRect(
          shape,
          Paint()
            ..color = colour.withValues(alpha: colour.a * opacity)
            ..isAntiAlias = smooth,
        );
      }
      return;
    }
    if (fillOf(effects, colour) case final fill?) {
      if (fill.a > 0) {
        canvas.drawRRect(
          shape,
          Paint()
            ..color = fill.withValues(alpha: fill.a * opacity)
            ..isAntiAlias = smooth,
        );
      }
      return;
    }
    if (tileOf(effects, colour, ratio)?.tile case final tile?) {
      tile.paint(
        canvas,
        shape,
        origin: origin ?? shape.outerRect.topLeft,
        ratio: ratio,
        opacity: opacity,
        smooth: smooth,
        bounds: grainBounds,
      );
      return;
    }
    canvas.save();
    canvas.clipRRect(shape);
    if (opacity < 1) {
      canvas.saveLayer(
        shape.outerRect,
        Paint()..color = Color.fromRGBO(0, 0, 0, opacity),
      );
    }
    paintThrough(canvas, shape.outerRect, stages, () {
      if (colour.a > 0) canvas.drawRRect(shape, Paint()..color = colour);
    });
    if (opacity < 1) canvas.restore();
    canvas.restore();
  }

  /// Whether [effects] over a fill are drawn from a tile ([paintSolid]):
  /// all but a picture, laid out by the surface's size, and the liquid
  /// glass, which reads where it is.
  static bool tiled(List<Effect> effects) => !effects.any(
    (e) => e.kind == EffectKind.image || e.kind == EffectKind.refraction,
  );

  /// The one colour [effects] make of a fill of [colour] where they have
  /// no noise ([paintSolid]); null where they have, or are not [tiled].
  static Color? fillOf(List<Effect> effects, Color colour) {
    if (!tiled(effects) || shaded(effects)) return null;
    final fill = effectFill([
      colour.r,
      colour.g,
      colour.b,
      colour.a,
    ], pixelSteps(effects));
    return Color.from(
      alpha: fill[3],
      red: fill[0],
      green: fill[1],
      blue: fill[2],
    );
  }

  /// The tile [effects] over a fill of [colour] are drawn from
  /// ([paintSolid]), made or being made; null for those a tile can't stand
  /// in for ([tiled]), that draw nothing over the fill, or that are one
  /// colour all over ([fillOf]). A painter that listens to it is painted
  /// again when it is in, and holds it.
  static TileSlot? tileOf(List<Effect> effects, Color colour, double ratio) {
    if (!tiled(effects) || !shaded(effects)) return null;
    if (stages(effects, ratio: ratio).isEmpty) return null;
    // The noise is the only thing that differs from pixel to pixel; a
    // tile this size repeats too far apart to be seen in it.
    return _slot(
      _TileKey(effects, colour, folded: false),
      colour,
      () => pixelSteps(effects),
    );
  }

  /// The slot kept as [key]; else a new one, and [colour] run through
  /// [steps]' into a tile [_noiseTile] pixels square begun for it. Its
  /// pixels are worked out here ([effectPixels]) and uploaded as a
  /// picture's are, with rows to spare above and below ([paddedTile]).
  static TileSlot _slot(
    _TileKey key,
    Color colour,
    List<PixelStep> Function() steps,
  ) {
    if (_slots[key] case final kept?) {
      if (_idle.remove(key)) _idle.add(key);
      return kept;
    }
    final slot = TileSlot._(key);
    _slots[key] = slot;
    _letGo(slot);
    _making++;
    _begun++;
    const size = _noiseTile, pad = EffectTile.pad;
    ui.decodeImageFromPixels(
      paddedTile(
        effectPixels([colour.r, colour.g, colour.b, colour.a], steps(), size),
        size,
        pad,
      ),
      size,
      size + 2 * pad,
      ui.PixelFormat.rgba8888,
      (image) {
        _making--;
        // Let go of while it was made: nothing will draw it.
        if (!identical(_slots[key], slot)) {
          image.dispose();
          return;
        }
        slot._in(EffectTile._(image));
      },
    );
    return slot;
  }

  /// Every slot held, and those kept unheld, by what they draw.
  static final _slots = <_TileKey, TileSlot>{};

  /// The slots nothing holds, the latest last: kept for a while, to be
  /// taken up again.
  static final _idle = <_TileKey>{};

  /// [slot] is held: kept however many others are.
  static void _held(TileSlot slot) {
    if (identical(_slots[slot._key], slot)) _idle.remove(slot._key);
  }

  /// [slot] is held no longer, or never was: kept among the latest
  /// [_keptTiles] unheld. Those over are let go of once the frame is
  /// done, not at once: a painter made in a build holds its slot only as
  /// it is set in place, after the build has made every other.
  static void _letGo(TileSlot slot) {
    if (!identical(_slots[slot._key], slot)) return;
    _idle
      ..remove(slot._key)
      ..add(slot._key);
    if (_idle.length > _keptTiles && !_trimming) {
      _trimming = true;
      scheduleMicrotask(() {
        _trimming = false;
        while (_idle.length > _keptTiles) {
          // Let go of, not disposed: a painter may hold its tile yet. Its
          // image goes when nothing does.
          _slots.remove(_idle.first);
          _idle.remove(_idle.first);
        }
      });
    }
  }

  static var _trimming = false;

  /// Tiles begun and not yet in.
  static var _making = 0;

  /// Tiles begun so far.
  static var _begun = 0;

  /// Whether a tile begun is not in yet.
  @visibleForTesting
  static bool get makingTiles => _making > 0;

  /// How many tiles have been begun so far.
  @visibleForTesting
  static int get tilesBegun => _begun;

  /// [effects] as [_filter] draws them over a fill, pixel by pixel: a blur
  /// of one colour all over is that colour.
  @visibleForTesting
  static List<PixelStep> pixelSteps(List<Effect> effects) => [
    for (final e in blurFirst(effects))
      ?switch (e.kind) {
        EffectKind.blur when e.number('brightness') != 1 => MatrixStep(
          _scale(
            e.number('brightness'),
            e.number('brightness'),
            e.number('brightness'),
          ),
        ),
        EffectKind.color => _colourStep(
          Color(e['colour'] as int),
          e['blend'] as int,
        ),
        EffectKind.luminosity => MatrixStep(
          luminosity(
            shift: e.number('shift'),
            multiplier: e.number('multiplier'),
            contrast: e.number('contrast'),
            centre: e.number('centre'),
            saturation: e.number('saturation'),
          ),
        ),
        // Drawn as the shader is, and only where it would be.
        EffectKind.noise
            when shaders &&
                _hasShaderWork(e) &&
                _programs.containsKey(e.kind.shader) =>
          NoiseStep(e.number('noise'), e.number('lightness')),
        _ => null,
      },
  ];

  /// The colour effect as [colourFilter] draws it, pixel by pixel.
  static PixelStep _colourStep(Color colour, int blend) {
    if (_blendOf(blend) case final mode?) {
      return BlendStep([
        colour.r,
        colour.g,
        colour.b,
        colour.a,
      ], PixelBlend.values.byName(mode.name));
    }
    return MatrixStep(_plusDarker(colour));
  }

  /// How strong [noise] is drawn over a glass's [colour] when folded into
  /// it ([foldNoise]): (1 − a) / a of its own. Null where the colour can't
  /// carry it, or it is not noise that draws anything.
  static double? foldedStrength(Effect noise, Color colour) {
    if (noise.kind != EffectKind.noise || !_hasShaderWork(noise)) return null;
    final alpha = colour.a;
    if (alpha <= 0) return null;
    final strength = noise.number('noise') * (1 - alpha) / alpha;
    final lightness = noise.number('lightness');
    // How far the noise moves a pixel each way, as the shader has it: its
    // own, and folded.
    final down = -(lightness - 2).clamp(-1.0, 0.0) * 0.2;
    final up = lightness.clamp(0.0, 1.0) * 0.2;
    final darkest = -down * strength, lightest = up * strength;
    // The tile is as the copy was but where either would be taken past
    // black or white. The copy stops short at what is under: over black
    // its darkening shows not at all, where the tile's still shows, by
    // (1 − a) of the noise's own. The tile stops short at its colour, by
    // what it is taken past, at a. The two add up at worst, each way.
    // Three steps of the screen's are let pass.
    const steps = 3 / 255;
    final under = (1 - alpha) * noise.number('noise');
    for (final c in [colour.r, colour.g, colour.b]) {
      final darker = under * down + math.max(0, -(c + darkest)) * alpha;
      final lighter = under * up + math.max(0, c + lightest - 1) * alpha;
      if (math.max(darker, lighter) > steps) return null;
    }
    return strength;
  }

  /// The noise at the end of a glass's [effects] folded into its [colour]
  /// ([foldedStrength]): the colour, its speckles in it, a tile to be laid
  /// over the glass in the colour's place, made or being made. Null where
  /// it can't be. Whatever builds the glass ([foldNoise]) listens to it,
  /// to be built again with it when it is in.
  static TileSlot? foldedSlot(List<Effect> effects, Color colour) {
    if (!shaders || !_programs.containsKey(EffectKind.noise.shader)) {
      return null;
    }
    final run = blurFirst(effects);
    if (run.isEmpty) return null;
    final noise = run.last;
    final strength = foldedStrength(noise, colour);
    if (strength == null) return null;
    return _slot(
      _TileKey([noise], colour, folded: true),
      colour,
      () => [NoiseStep(strength, noise.number('lightness'))],
    );
  }

  /// [effects] of a glass in [colour] as they are drawn ([blurFirst]),
  /// their noise at the end folded into the colour as a [tile]
  /// ([foldedSlot]), once it is made, and left out of the [rest] where it can be: it comes
  /// after a blur, so it read a copy of the screen of its own, after the
  /// blur's — for example, the tab bar's, the plus's or the head's.
  /// But it only moves each pixel lighter or darker by a little, and the
  /// glass's colour is laid over it at its alpha a: so what shows is the
  /// colour at a, over what is under at 1 − a, moved by (1 − a) of the
  /// noise — the same as the colour, moved by (1 − a) / a of the noise,
  /// laid over what is under. That is a tile, drawn once.
  static ({List<Effect> rest, EffectTile? tile}) foldNoise(
    List<Effect> effects,
    Color colour,
  ) {
    final run = blurFirst(effects);
    if (foldedSlot(effects, colour)?.tile case final tile?) {
      return (rest: run.sublist(0, run.length - 1), tile: tile);
    }
    return (rest: run, tile: null);
  }

  /// A glass of [effects] and [colour] as it is drawn: the stages to run
  /// over what is under it ([stages]), the colours then laid [over] what
  /// they draw, first to last, and a [tile] over those: its own colour
  /// with its noise folded in ([foldNoise]).
  ///
  /// Colours laid over in the normal blend at the end of the run are laid
  /// over as they are, as the glass's own is: run as a filter, each was a
  /// pass of the GPU off the screen.
  static ({List<ui.ImageFilter> stages, List<Color> over, EffectTile? tile})
  glassOf(
    List<Effect> effects,
    Color colour, {
    required double ratio,
    double blurShare = 1,
    Placing? at,
    bool opaqueBackdrop = false,
  }) {
    final (:rest, :tile) = foldNoise(effects, colour);
    final (:run, :over) = laidOver(rest);
    final own = tile == null ? colour : const Color(0x00000000);
    if (opaqueBackdrop && run.isNotEmpty && run.last.kind == EffectKind.blur) {
      final blur = run.last;
      final brightness = blur.number('brightness');
      final before = run.take(run.length - 1);
      if (brightness < 1 && before.every(_laidOver)) {
        // A Gaussian of an opaque backdrop commutes with a flat tint.
        // Dimming is then a black coat, so Impeller only filters the blur.
        var tint = const Color(0x00000000);
        for (final effect in before) {
          tint = Color.alphaBlend(Color(effect['colour'] as int), tint);
        }
        tint = Color.alphaBlend(
          Color.from(alpha: 1 - brightness, red: 0, green: 0, blue: 0),
          tint,
        );
        for (final colour in over) {
          tint = Color.alphaBlend(colour, tint);
        }
        tint = Color.alphaBlend(own, tint);
        return (
          stages: stages(
            [blur.withValue('brightness', 1.0)],
            ratio: ratio,
            blurShare: blurShare,
          ),
          over: [tint],
          tile: tile,
        );
      }
    }
    return (
      stages: stages(run, ratio: ratio, blurShare: blurShare, at: at),
      over: [...over, if (own.a > 0) own],
      tile: tile,
    );
  }

  /// Whether [effect] is a colour laid over in the normal blend: over what
  /// is under a glass, which is whole, the same as painting it over.
  static bool _laidOver(Effect effect) =>
      effect.kind == EffectKind.color && effect['blend'] == 0;

  /// [effects], of a glass whose blur is graded — the head's — as its one
  /// blur and what comes after it ([after]), which is the same however much
  /// it is blurred: drawn once over the bands, not again in each. Null
  /// where it has more blurs than one, or anything that must come before.
  static ({Effect blur, List<Effect> after})? gradedBlur(List<Effect> effects) {
    final run = blurFirst(effects);
    if (run.isEmpty || run.first.kind != EffectKind.blur) return null;
    final after = run.sublist(1);
    if (after.any((e) => e.kind == EffectKind.blur)) return null;
    return (blur: run.first, after: after);
  }

  /// The colours at the end of [effects] laid over in the normal blend,
  /// which are painted over rather than run ([glassOf]), and the rest.
  static ({List<Effect> run, List<Color> over}) laidOver(List<Effect> effects) {
    var run = effects;
    final over = <Color>[];
    while (run.isNotEmpty && _laidOver(run.last)) {
      over.insert(0, Color(run.last['colour'] as int));
      run = run.sublist(0, run.length - 1);
    }
    return (run: run, over: over);
  }

  /// How many tiles nothing holds are kept: a third of a megabyte each. Those held are kept however many: a screen of cards of
  /// fifty colours drawn again on each tile's coming in, letting go of
  /// another to draw it, made them again and again (asked 2026-12-08).
  static const _keptTiles = 48;

  /// A noisy tile's side, in pixels.
  static const _noiseTile = 256;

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
        final blur = sigma > 0 ? _gaussian(sigma) : null;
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

  static ui.ImageFilter _gaussian(double sigma) => ui.ImageFilter.blur(
    sigmaX: sigma,
    sigmaY: sigma,
    tileMode: TileMode.mirror,
  );

  /// The colour effect: [colour] laid over in Blur my Shell's [blend]
  /// mode. All but "plus darker" are the renderer's own; that one is the
  /// colour less one added on, which a matrix does.
  static ColorFilter colourFilter(Color colour, int blend) {
    if (_blendOf(blend) case final mode?) return ColorFilter.mode(colour, mode);
    return ColorFilter.matrix(_plusDarker(colour));
  }

  /// The renderer's blend for Blur my Shell's [blend]; null for "plus
  /// darker", which it has none of.
  static BlendMode? _blendOf(int blend) => switch (blendModes[blend]) {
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

  /// "Plus darker": [colour] less one added on.
  static List<double> _plusDarker(Color colour) {
    final a = colour.a;
    double less(double c) => (c - 1) * a * 255;
    return [
      1, 0, 0, 0, less(colour.r), //
      0, 1, 0, 0, less(colour.g),
      0, 0, 1, 0, less(colour.b),
      0, 0, 0, 1, 0,
    ];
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
        put(e.number('bezel') * ratio);
        put(e.number('thickness'));
        put(e.number('zoom'));
        put(e.number('dispersion'));
        put(e.number('glare'));
        final angle = e.number('glareAngle') * math.pi / 180;
        put(math.cos(angle));
        put(math.sin(angle));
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

/// What an [EffectTile] was drawn from: [effects] over [colour], or, as a
/// glass's, its noise [folded] into it ([Effects.foldedSlot]).
@immutable
class _TileKey {
  final List<Effect> effects;
  final Color colour;
  final bool folded;

  const _TileKey(this.effects, this.colour, {required this.folded});

  @override
  bool operator ==(Object other) =>
      other is _TileKey &&
      other.colour == colour &&
      other.folded == folded &&
      listEquals(other.effects, effects);

  @override
  int get hashCode => Object.hash(Object.hashAll(effects), colour, folded);
}

/// A tile ([EffectTile]) as it is made and once it is in ([tile]): tells
/// those listening when it comes in, and is kept while any listen — the
/// painters drawn from it, as their `repaint`, and the glasses built with
/// it ([Effects.foldNoise]).
class TileSlot extends ChangeNotifier {
  final _TileKey _key;
  EffectTile? _tile;

  TileSlot._(this._key);

  /// The tile, once it is in.
  EffectTile? get tile => _tile;

  void _in(EffectTile tile) {
    _tile = tile;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    final held = hasListeners;
    super.addListener(listener);
    if (!held) Effects._held(this);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) Effects._letGo(this);
  }
}

/// A fill with its effects drawn over it, a pixel of the screen to a pixel
/// of [image], to be laid edge to edge: [Effects._noiseTile] square,
/// between [pad] rows above and below ([paddedTile]).
class EffectTile {
  final ui.Image image;

  EffectTile._(this.image);

  /// The rows spared above and below the tile. On a phone the first block
  /// of a picture's memory, 64 × 16 pixels, came back stale on the screen:
  /// laid edge to edge by an [ImageShader], which draws every pixel of
  /// its picture, the tile had a corner of blocks every 256 pixels across
  /// the head and the bar, whether it was drawn off the screen or its
  /// pixels uploaded (asked 2026-12-08). Twice as many as that block, each
  /// way, should the memory start at the picture's foot.
  static const pad = 32;

  /// Paints [shape] laid with it from [origin] on, for a screen of [ratio]
  /// pixels to a point, at [opacity]: as sprites, each the part of a tile
  /// that lies in the shape and the optional visible [bounds], all in one
  /// draw. The full rounded shape clips the result, [smooth] at its edge.
  void paint(
    Canvas canvas,
    RRect shape, {
    required Offset origin,
    required double ratio,
    double opacity = 1,
    bool smooth = true,
    Rect? bounds,
  }) {
    final visible = bounds == null
        ? shape.outerRect
        : shape.outerRect.intersect(bounds);
    if (visible.isEmpty) return;
    final sprites = spritesOf(visible, origin, ratio, image.width, pad);
    if (sprites.isEmpty) return;
    final rounded = !shape.isRect;
    if (rounded) {
      canvas.save();
      canvas.clipRRect(shape, doAntiAlias: smooth);
    }
    canvas.drawAtlas(
      image,
      [for (final s in sprites) s.at],
      [for (final s in sprites) s.from],
      null,
      null,
      null,
      // Taken pixel for pixel, never smoothed: the noise is a pixel's.
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, opacity)
        ..filterQuality = FilterQuality.none,
    );
    if (rounded) canvas.restore();
  }

  /// The sprites [bounds] is laid with from a tile [size] pixels square,
  /// [pad] rows down its picture, laid edge to edge from [origin] on a
  /// screen of [ratio] pixels to a point: where each goes, and the part of
  /// the picture it is.
  @visibleForTesting
  static List<({RSTransform at, Rect from})> spritesOf(
    Rect bounds,
    Offset origin,
    double ratio,
    int size,
    int pad,
  ) {
    final side = size / ratio;
    // Fractions of a pixel off a tile's edge count as on it.
    const near = 1e-6;
    int first(double from, double o) => ((from - o) / side + near).floor();
    int end(double to, double o) => ((to - o) / side - near).ceil();
    final sprites = <({RSTransform at, Rect from})>[];
    for (
      var j = first(bounds.top, origin.dy);
      j < end(bounds.bottom, origin.dy);
      j++
    ) {
      final tileTop = origin.dy + j * side;
      final top = math.max(bounds.top, tileTop);
      final bottom = math.min(bounds.bottom, tileTop + side);
      if (bottom - top <= near) continue;
      for (
        var i = first(bounds.left, origin.dx);
        i < end(bounds.right, origin.dx);
        i++
      ) {
        final tileLeft = origin.dx + i * side;
        final left = math.max(bounds.left, tileLeft);
        final right = math.min(bounds.right, tileLeft + side);
        if (right - left <= near) continue;
        sprites.add((
          at: RSTransform(1 / ratio, 0, left, top),
          from: Rect.fromLTRB(
            (left - tileLeft) * ratio,
            pad + (top - tileTop) * ratio,
            (right - tileLeft) * ratio,
            pad + (bottom - tileTop) * ratio,
          ),
        ));
      }
    }
    return sprites;
  }
}

/// Reads one surface's run as [Look] keeps it; unreadable effects are
/// passed over.
List<Effect> effectsFromJson(Object? json) => [
  if (json is List)
    for (final item in json) ?Effect.fromJson(item),
];
