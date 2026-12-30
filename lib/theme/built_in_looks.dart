part of 'look_preset.dart';

// Lift the ground and keep the floating controls one grey above the panels.
final _graphitePreset = LookPreset(
  name: 'Graphite',
  themeMode: ThemeMode.dark,
  accent: AppAccent.byId('slate'),
  look: Look(
    showTabBarOutline: false,
    colours: _surfaceColours(ThemeMode.dark, const {
      Surface.ground: 0xFF1E1F22,
      Surface.sidebar: 0xFF232428,
      Surface.panel: 0xFF28292D,
      Surface.menus: 0xFF2F3035,
      Surface.field: 0xFF35373C,
      Surface.lines: 0xFF3A3C41,
      Surface.outlines: 0xFF43454B,
      Surface.text: 0xFFDEE0E4,
      Surface.muted: 0xFFAEB1B9,
      Surface.faint: 0xFF93969E,
      Surface.buttons: 0xFF42454C,
      Surface.islands: 0xFF2C2D32,
      Surface.selection: 0xFF464950,
      Surface.islandSelection: 0xFF464950,
      Surface.selectedTabIcons: 0xFFE9EBEF,
    }),
  ),
);

final _glassPresets = [
  _layeredGlass(
    'Midnight Glass',
    mode: ThemeMode.dark,
    accent: 'blue',
    groundTint: 0x144A6BD1,
    shellTint: 0x404378B4,
    panelTint: 0x0D4A78D1,
    buttonTint: 0x404A78D1,
    selection: 0x729BE3,
    lighter: 0x527EF5,
    colours: const {
      Surface.buttons: 0xAB2E4355,
      Surface.calendar: 0xFF17212B,
      Surface.chips: 0x174071CC,
      Surface.faint: 0xFF566779,
      Surface.field: 0x174071CC,
      Surface.ground: 0xC417212B,
      Surface.islandSelection: 0x334071CC,
      Surface.lines: 0xFF253242,
      Surface.muted: 0xFF7F91A4,
      Surface.outlines: 0x00395990,
      Surface.panel: 0xD1202C37,
      Surface.pills: 0xD42E4355,
      Surface.selectedTabIcons: 0xFFD6D6D6,
      Surface.selection: 0x2B5385A7,
      Surface.sidebar: 0xFF1D2733,
      Surface.text: 0xFFF5F7FA,
    },
  ),
  _layeredGlass(
    'Daylight Glass',
    mode: ThemeMode.light,
    accent: 'blue',
    groundTint: 0x15A8C8E8,
    shellTint: 0x38B1D0F2,
    panelTint: 0x16ADC8E6,
    buttonTint: 0x2AA8C8EA,
    selection: 0xA7C8ED,
    lighter: 0xE8F4FF,
    colours: const {
      Surface.buttons: 0xFFC9DCF3,
      Surface.calendar: 0xFFE7EFF8,
      Surface.chips: 0xFFCFE0F3,
      Surface.faint: 0xFF5C7189,
      Surface.field: 0xFFD8E5F4,
      Surface.ground: 0xFFE7EFF8,
      Surface.islandSelection: 0xFFCBDDF3,
      Surface.lines: 0xFFB7CADE,
      Surface.muted: 0xFF48617C,
      Surface.outlines: 0x60718EAD,
      Surface.panel: 0xFFF5FAFF,
      Surface.pills: 0xFFDAE8F7,
      Surface.selectedTabIcons: 0xFF193E67,
      Surface.selection: 0xFFBDD3EE,
      Surface.sidebar: 0xFFD5E4F3,
      Surface.text: 0xFF162E47,
    },
  ),
  _layeredGlass(
    'Ember Glass',
    mode: ThemeMode.dark,
    accent: 'slate',
    groundTint: 0x1459493B,
    shellTint: 0x4068676D,
    panelTint: 0x0D86796E,
    buttonTint: 0x4086796E,
    selection: 0xCCD8EA,
    lighter: 0xA69C95,
    colours: const {
      Surface.buttons: 0xAB35312E,
      Surface.calendar: 0xFF151312,
      Surface.chips: 0x1791857C,
      Surface.faint: 0xFF918983,
      Surface.field: 0x1791857C,
      Surface.ground: 0xC4151312,
      Surface.islandSelection: 0x3391857C,
      Surface.lines: 0xFF342F2D,
      Surface.muted: 0xFFB6ACA4,
      Surface.outlines: 0x00625448,
      Surface.panel: 0xD125211F,
      Surface.pills: 0xD435312E,
      Surface.selectedTabIcons: 0xFFF5EFE9,
      Surface.selection: 0x2B948477,
      Surface.sidebar: 0xFF1C1917,
      Surface.text: 0xFFEFEBE6,
    },
  ),
  _layeredGlass(
    'Nightfall Glass',
    mode: ThemeMode.dark,
    accent: 'slate',
    groundTint: 0x145568A3,
    shellTint: 0x40527194,
    panelTint: 0x0D5873A7,
    buttonTint: 0x405873A7,
    selection: 0x879FC8,
    lighter: 0x617ABF,
    colours: const {
      Surface.buttons: 0xAB313E48,
      Surface.calendar: 0xFF171C22,
      Surface.chips: 0x174F6CA0,
      Surface.faint: 0xFF707A84,
      Surface.field: 0x174F6CA0,
      Surface.ground: 0xC4171C22,
      Surface.islandSelection: 0x334F6CA0,
      Surface.lines: 0xFF262D37,
      Surface.muted: 0xFF949FAA,
      Surface.outlines: 0x00415474,
      Surface.panel: 0xD120272E,
      Surface.pills: 0xD4313E48,
      Surface.selectedTabIcons: 0xFFDDDDDD,
      Surface.selection: 0x2B607D91,
      Surface.sidebar: 0xFF1D2229,
      Surface.text: 0xFFF3F4F6,
    },
  ),
];

Map<String, int> _surfaceColours(ThemeMode mode, Map<Surface, int> colours) => {
  for (final MapEntry(key: surface, :value) in colours.entries)
    '${mode.name}.${surface.name}': value,
};

/// Keep Midnight's pipeline identities and assignments across glass presets.
LookPreset _layeredGlass(
  String name, {
  required ThemeMode mode,
  required String accent,
  required int groundTint,
  required int shellTint,
  required int panelTint,
  required int buttonTint,
  required int selection,
  required int lighter,
  required Map<Surface, int> colours,
}) {
  final dark = mode == ThemeMode.dark;
  final shell = dark ? 0x101010 : 0xF5FAFF;
  final shellTintRgb = shellTint & 0xFFFFFF;
  final panel = colours[Surface.panel]! & 0xFFFFFF;
  final panelEffects = _texture(panelTint);
  final selectionEffects = [
    Effect(EffectKind.blur, const {'radius': 0.0}),
  ];
  return LookPreset(
    name: name,
    themeMode: mode,
    accent: AppAccent.byId(accent),
    look: Look(
      showTabBarOutline: false,
      colours: _surfaceColours(mode, colours),
      effects: {
        Surface.ground: _texture(groundTint),
        Surface.selection: selectionEffects,
        Surface.field: const [],
        Surface.cards: const [],
        Surface.panel: panelEffects,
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
            _tint(dark ? 0x33000000 | shellTintRgb : 0x2CBBD8F2),
            _blur(25, dark ? 0.78 : 1.02),
          ],
        ),
        Pipeline(
          id: 3,
          name: 'Selection',
          colours: {mode.name: selection},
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
          colours: {mode.name: dark ? panel : 0xDCEBF9},
          opacity: 1,
          effects: _texture(buttonTint),
        ),
        Pipeline(
          id: 6,
          name: 'Lighter Blur',
          restoreKey: '863f549d-ad30-4659-96e1-648e0346c15e',
          colours: {mode.name: lighter},
          opacity: dark ? 0.1 : 0.62,
          effects: [
            _tint(dark ? 0x3B000000 | shellTintRgb : 0x3BA9CCF6),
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
