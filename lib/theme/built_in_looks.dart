part of 'look_preset.dart';

final _builtInCollection = [
  _layeredGlass('Midnight Glass', ThemeMode.dark, const {
    Surface.bubble: 0xB52B5278,
    Surface.buttons: 0xAB2E4355,
    Surface.calendar: 0xFF17212B,
    Surface.chatCards: 0x8C445667,
    Surface.chips: 0x174071CC,
    Surface.faint: 0xFF566779,
    Surface.field: 0x174071CC,
    Surface.ground: 0xC417212B,
    Surface.islandSelection: 0x334071CC,
    Surface.lines: 0xFF253242,
    Surface.messageBar: 0x174A78D1,
    Surface.muted: 0xFF7F91A4,
    Surface.outlines: 0x00395990,
    Surface.panel: 0xD1202C37,
    Surface.pills: 0xD42E4355,
    Surface.replyCircle: 0xFFACDAFF,
    Surface.selectedTabIcons: 0xFFD6D6D6,
    Surface.selection: 0x2B5385A7,
    Surface.sendButton: 0xFF2A6B9B,
    Surface.sidebar: 0xFF1D2733,
    Surface.subchatLines: 0xFF193B5D,
    Surface.text: 0xFFF5F7FA,
    Surface.usageLimit: 0x8C445667,
  }),
  _layeredGlass('Daylight Glass', ThemeMode.light, const {
    Surface.bubble: 0xEBCCDEF4,
    Surface.buttons: 0xFFC9DCF3,
    Surface.calendar: 0xFFE7EFF8,
    Surface.chatCards: 0xE0F5F9FE,
    Surface.chips: 0xFFCFE0F3,
    Surface.faint: 0xFF5C7189,
    Surface.field: 0xFFD8E5F4,
    Surface.ground: 0xFFE7EFF8,
    Surface.islandSelection: 0xFFCBDDF3,
    Surface.lines: 0xFFB7CADE,
    Surface.messageBar: 0xFFF0F6FD,
    Surface.muted: 0xFF48617C,
    Surface.outlines: 0x60718EAD,
    Surface.panel: 0xFFF5FAFF,
    Surface.pills: 0xFFDAE8F7,
    Surface.replyCircle: 0xFF2A5FAE,
    Surface.selectedTabIcons: 0xFF193E67,
    Surface.selection: 0xFFBDD3EE,
    Surface.sendButton: 0xFFBDD3EE,
    Surface.sidebar: 0xFFD5E4F3,
    Surface.subchatLines: 0xFF647F9B,
    Surface.text: 0xFF162E47,
    Surface.usageLimit: 0xE0F5F9FE,
  }),
  _palettePreset(
    'Graphite',
    ThemeMode.dark,
    'violet',
    const {
      Surface.ground: 0xFF18191B,
      Surface.sidebar: 0xFF202124,
      Surface.panel: 0xFF282A2E,
      Surface.head: 0xFF18191B,
      Surface.bar: 0xFF303238,
      Surface.field: 0xFF33353B,
      Surface.menus: 0xFF323439,
      Surface.popups: 0xFF282A2E,
      Surface.islands: 0xFF282A2E,
      Surface.chatIslands: 0xFF303238,
      Surface.messageBar: 0xFF303238,
      Surface.selection: 0xFF494C55,
      Surface.islandSelection: 0xFF494C55,
      Surface.selectedTabIcons: 0xFFE1D9FF,
      Surface.replyCircle: 0xFFCDD1DB,
      Surface.bubble: 0xFF373447,
      Surface.lines: 0xFF42444A,
      Surface.text: 0xFFF5F5F6,
      Surface.muted: 0xFFAAADB6,
      Surface.faint: 0xFF9397A2,
    },
    effects: const {Surface.messageBar: []},
    corners: 10,
    fillSelectedTabIcons: false,
  ),
  _palettePreset(
    'Forest',
    ThemeMode.dark,
    'green',
    const {
      Surface.ground: 0xFF12211A,
      Surface.sidebar: 0xFF1C2E24,
      Surface.panel: 0xFF22352B,
      Surface.field: 0xFF293F34,
      Surface.messageBar: 0xFF263D31,
      Surface.selection: 0xFF3B5D49,
      Surface.islandSelection: 0xFF3B5D49,
      Surface.selectedTabIcons: 0xFFD6F6E0,
      Surface.replyCircle: 0xFFA4E8BC,
      Surface.pills: 0xFF34513F,
      Surface.bubble: 0xFF2A4B39,
      Surface.lines: 0xFF3B5146,
      Surface.text: 0xFFF2F7F1,
      Surface.muted: 0xFFACC3B3,
      Surface.faint: 0xFF89A89A,
    },
    floating: Pipeline(
      id: 1,
      name: 'Forest frost',
      colours: const {'dark': 0x263B30},
      opacity: 0.78,
      effects: [
        Effect(EffectKind.blur, const {'radius': 22.0}),
      ],
    ),
  ),
  _palettePreset(
    'Cocoa',
    ThemeMode.dark,
    'amber',
    const {
      Surface.ground: 0xFF251B17,
      Surface.sidebar: 0xFF36271F,
      Surface.panel: 0xFF392A23,
      Surface.head: 0xFF251B17,
      Surface.bar: 0xFF443127,
      Surface.field: 0xFF473429,
      Surface.menus: 0xFF48352A,
      Surface.popups: 0xFF392A23,
      Surface.islands: 0xFF3D2D24,
      Surface.chatIslands: 0xFF443127,
      Surface.messageBar: 0xFF443127,
      Surface.selection: 0xFF664734,
      Surface.islandSelection: 0xFF664734,
      Surface.selectedTabIcons: 0xFFFFDEB9,
      Surface.replyCircle: 0xFFFFCF96,
      Surface.bubble: 0xFF573D30,
      Surface.lines: 0xFF574437,
      Surface.text: 0xFFFFF1E5,
      Surface.muted: 0xFFD0B6A3,
      Surface.faint: 0xFFB29987,
    },
    effects: {
      Surface.ground: [
        Effect(EffectKind.noise, const {'noise': 0.10}),
      ],
      Surface.panel: [
        Effect(EffectKind.noise, const {'noise': 0.07}),
      ],
      Surface.messageBar: const [],
    },
    corners: 16,
  ),
  _palettePreset(
    'Rose Paper',
    ThemeMode.light,
    'pink',
    const {
      Surface.ground: 0xFFFAF1F1,
      Surface.sidebar: 0xFFF3E3E7,
      Surface.panel: 0xFFFFFAFA,
      Surface.head: 0xFFFAF1F1,
      Surface.bar: 0xFFFFF8F9,
      Surface.field: 0xFFF0DFE5,
      Surface.menus: 0xFFF5E7EB,
      Surface.popups: 0xFFFFFAFA,
      Surface.islands: 0xFFF0DFE5,
      Surface.chatIslands: 0xFFFFF8F9,
      Surface.messageBar: 0xFFFFF8F9,
      Surface.selection: 0xFFEDD3DF,
      Surface.islandSelection: 0xFFEDD3DF,
      Surface.selectedTabIcons: 0xFF743350,
      Surface.replyCircle: 0xFFB43A6D,
      Surface.bubble: 0xFFF4DEE8,
      Surface.lines: 0xFFDCC1CC,
      Surface.text: 0xFF36242C,
      Surface.muted: 0xFF6D4D5C,
      Surface.faint: 0xFF7D5B6C,
    },
    effects: const {Surface.messageBar: []},
    corners: 18,
  ),
];

Map<String, int> _surfaceColours(ThemeMode mode, Map<Surface, int> colours) => {
  for (final MapEntry(key: surface, :value) in colours.entries)
    '${mode.name}.${surface.name}': value,
};

LookPreset _palettePreset(
  String name,
  ThemeMode mode,
  String accent,
  Map<Surface, int> colours, {
  Map<Surface, List<Effect>> effects = const {},
  Pipeline? floating,
  double corners = 14,
  bool fillSelectedTabIcons = true,
}) => LookPreset(
  name: name,
  themeMode: mode,
  accent: AppAccent.byId(accent),
  look: Look(
    colours: _surfaceColours(mode, colours),
    effects: effects,
    corners: corners,
    fillSelectedTabIcons: fillSelectedTabIcons,
    showTabBarOutline: false,
    pipelines: [?floating],
    uses: {
      if (floating != null)
        for (final surface in LookPreset.floating) surface: floating.id,
    },
  ),
);

/// Midnight keeps the supplied surface fallbacks and pipeline identities.
/// Daylight uses the same assignments with brighter tints and stronger fills.
LookPreset _layeredGlass(
  String name,
  ThemeMode mode,
  Map<Surface, int> colours,
) {
  final dark = mode == ThemeMode.dark;
  final shell = dark ? 0x101010 : 0xF5FAFF;
  final shellTint = dark ? 0x404378B4 : 0x38B1D0F2;
  final panel = dark ? 0x202C37 : 0xF5FAFF;
  final panelEffects = _texture(dark ? 0x0D4A78D1 : 0x16ADC8E6);
  final selectionEffects = [
    Effect(EffectKind.blur, const {'radius': 0.0}),
  ];
  return LookPreset(
    name: name,
    themeMode: mode,
    accent: AppAccent.byId('blue'),
    look: Look(
      showTabBarOutline: false,
      colours: _surfaceColours(mode, colours),
      effects: {
        Surface.ground: _texture(dark ? 0x144A6BD1 : 0x15A8C8E8),
        Surface.selection: selectionEffects,
        Surface.field: const [],
        Surface.cards: const [],
        Surface.panel: panelEffects,
        Surface.messageBar: const [],
      },
      pipelines: [
        Pipeline(
          id: 1,
          name: 'Blur',
          colours: {mode.name: shell},
          opacity: dark ? 0.1 : 0.68,
          effects: [_tint(shellTint), _blur(16, dark ? 0.95 : 1.02)],
        ),
        Pipeline(
          id: 2,
          name: 'Blur top',
          colours: {mode.name: shell},
          opacity: dark ? 0.1 : 0.76,
          effects: [
            _tint(dark ? 0x334378B4 : 0x2CBBD8F2),
            _blur(25, dark ? 0.78 : 1.02),
          ],
        ),
        Pipeline(
          id: 3,
          name: 'Selection',
          colours: {mode.name: dark ? 0x729BE3 : 0xA7C8ED},
          opacity: dark ? 31 / 255 : 0.82,
          effects: selectionEffects,
        ),
        Pipeline(
          id: 4,
          name: 'Panels',
          colours: {mode.name: panel},
          opacity: dark ? 209 / 255 : 0.94,
          effects: panelEffects,
        ),
        Pipeline(
          id: 5,
          name: 'Buttons',
          colours: {mode.name: dark ? 0x202C37 : 0xDCEBF9},
          opacity: 1,
          effects: _texture(dark ? 0x404A78D1 : 0x2AA8C8EA),
        ),
        Pipeline(
          id: 6,
          name: 'Lighter Blur',
          restoreKey: '863f549d-ad30-4659-96e1-648e0346c15e',
          colours: {mode.name: dark ? 0x527EF5 : 0xE8F4FF},
          opacity: dark ? 0.1 : 0.62,
          effects: [
            _tint(dark ? 0x3B4378B4 : 0x3BA9CCF6),
            _blur(20, dark ? 0.95 : 1.04),
          ],
        ),
        Pipeline(
          id: 7,
          name: 'Liquid glass',
          restoreKey: 'aea8f8a7-5ced-4c89-9c2b-9a5e127599f9',
          colours: {mode.name: shell},
          opacity: dark ? 0.2 : 0.35,
          effects: [
            _tint(shellTint),
            Effect(EffectKind.refraction, const {
              'blurRadius': 16.0,
              'bezel': 1.0,
              'thickness': 2.12,
              'zoom': 1.01,
              'glare': 0.3,
              'glareAngle': -47,
              'glow': 0.4,
              'border': 0.29,
            }),
          ],
        ),
      ],
      uses: const {
        Surface.head: 2,
        Surface.bar: 1,
        Surface.selection: 3,
        Surface.popups: 1,
        Surface.menus: 1,
        Surface.islands: 1,
        Surface.islandSelection: 3,
        Surface.buttons: 5,
        Surface.pills: 5,
        Surface.actionBars: 1,
        Surface.panel: 4,
        Surface.chatIslands: 7,
        Surface.messageBar: 1,
        Surface.sendButton: 3,
      },
    ),
  );
}

Effect _tint(int argb) => Effect(EffectKind.color, {'colour': argb});

Effect _blur(double radius, double brightness) =>
    Effect(EffectKind.blur, {'radius': radius, 'brightness': brightness});

List<Effect> _texture(int argb) => [
  _tint(argb),
  Effect(EffectKind.noise, const {'noise': 0.12}),
];
