import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../l10n/strings.dart';

/// Where a [Surface] is listed in Settings › Appearance › Surfaces, like
/// with like: what is everywhere, what pops up, what is touched, what is
/// read, and the colours alone.
enum SurfaceGroup { everywhere, popups, controls, content, chat, colours }

/// Every part of the app Settings › Appearance › Surfaces sets, the like
/// ones as one (asked 2026-12-02: fifty-odd were too many to set): its
/// colour, for the theme in force, and — all but the words, the lines and
/// the signals — a run of effects, as Blur my Shell has one for each part
/// of the shell. One whose effects have a blur is a glass:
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

  /// Menus use the raised grey.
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

  /// The common tab tracks, including task groups and Agents projects.
  /// Stored as `folders` before v7.
  islands(SurfaceGroup.controls, palette: 'field', fill: 0.45),

  /// The pill that follows the selected tab inside an island.
  islandSelection(SurfaceGroup.controls, palette: 'field'),

  /// Filled and outlined form buttons.
  buttons(SurfaceGroup.controls, palette: 'text'),

  /// Today, the counts, a chat's day and the switches between views.
  pills(SurfaceGroup.controls, palette: 'panel'),

  /// Notices and the bars that stand in for the add field: Undo, selection,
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

  /// The header, usage and family islands inside a chat.
  chatIslands(SurfaceGroup.chat, palette: 'field', fill: 0.45),

  /// The full-width highlight behind the chat open in the desktop pane.
  chatSelection(SurfaceGroup.chat, palette: 'text', fill: 0.08, effects: false),

  /// The shared background of adjacent selected messages in a conversation.
  messageSelection(
    SurfaceGroup.chat,
    palette: 'text',
    fill: 0.08,
    effects: false,
  ),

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
  // by the renderer, and encoding them each time was most of that.
  @override
  late final int hashCode = Object.hash(kind, jsonEncode(toJson()));
}

/// Reads one surface's run as the look keeps it; unreadable effects are
/// passed over.
List<Effect> effectsFromJson(Object? json) => [
  if (json is List)
    for (final item in json) ?Effect.fromJson(item),
];
