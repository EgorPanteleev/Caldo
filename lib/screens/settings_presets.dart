part of 'settings_screen.dart';

/// Settings › Appearance › Presets: the appearance in force kept under a
/// name, and those kept, each put back with a tap — theme, accent and every
/// surface at once. The one the app is drawn as is ticked.
List<Widget> _presets(BuildContext context, SettingsProvider settings, S s) {
  final inForce = settings.presetInForce;
  final wide = Desk.wideOf(context);
  void apply(LookPreset preset) => _applyPreset(context, settings, preset);

  Future<void> more(LookPreset preset) async {
    final action = await choose(
      context,
      title: preset.name,
      selected: null,
      options: [
        Option('apply', s.presetApply, icon: Icons.check_rounded),
        Option('rename', s.presetRename, icon: Icons.edit_outlined),
        Option('copy', s.presetCopy, icon: Icons.copy_rounded),
        Option('delete', s.delete, icon: Icons.delete_outline),
      ],
    );
    if (!context.mounted) return;
    switch (action) {
      case 'apply':
        apply(preset);
      case 'rename':
        final name = await _namePreset(context, settings, preset: preset);
        if (name != null) await settings.renamePreset(preset, name);
      case 'copy':
        await _copyPresets(context, [preset]);
      case 'delete':
        await settings.deletePreset(preset);
    }
  }

  Widget row(LookPreset preset) => SettingsRow(
    leading: _PresetMark(preset.accent),
    title: _presetName(preset, s),
    value: preset.isBuiltIn ? null : _themeNames(s)[preset.themeMode],
    onTap: () => apply(preset),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (preset == inForce)
          Icon(Icons.check_rounded, size: 20, color: AppTheme.of(context).text),
        // The app's own are not renamed or deleted, only put in force.
        if (!preset.isBuiltIn)
          IconButton(
            icon: const Icon(Icons.more_horiz_rounded, size: 20),
            color: AppTheme.of(context).muted,
            tooltip: s.presetRename,
            onPressed: () => more(preset),
          ),
      ],
    ),
  );

  Widget group(String title, List<LookPreset> presets, {bool saved = false}) =>
      wide
      ? _PresetGallery(
          title: title,
          presets: presets,
          active: inForce,
          apply: apply,
          more: saved ? more : null,
        )
      : _Group(
          label: title.toUpperCase(),
          children: [for (final preset in presets) row(preset)],
        );

  return [
    _Group(
      footnote: settings.presets.isEmpty ? s.presetsNone : null,
      children: [
        SettingsRow(
          icon: Icons.bookmark_add_outlined,
          title: s.presetSave,
          onTap: () async {
            final name = await _namePreset(context, settings);
            if (name != null) await settings.savePreset(name);
          },
        ),
        SettingsRow(
          icon: Icons.content_paste_rounded,
          title: s.presetPaste,
          onTap: () => _pastePresets(context, settings),
        ),
        if (settings.presets.length > 1)
          SettingsRow(
            icon: Icons.copy_rounded,
            title: s.presetsCopy,
            onTap: () => _copyPresets(context, settings.presets),
          ),
      ],
    ),
    if (settings.presets.isNotEmpty)
      group(s.presets, settings.presets, saved: true),
    group(s.presetsBuiltIn, LookPreset.builtIn),
  ];
}

void _applyPreset(
  BuildContext context,
  SettingsProvider settings,
  LookPreset preset,
) {
  // Cross-fade as a change from the theme row does.
  void put() => settings.applyPreset(preset);
  final switcher = ThemeSwitcher.of(context);
  switcher == null ? put() : switcher.change(put);
}

class _PresetGallery extends StatelessWidget {
  final String title;
  final List<LookPreset> presets;
  final LookPreset? active;
  final ValueChanged<LookPreset> apply;
  final ValueChanged<LookPreset>? more;

  const _PresetGallery({
    required this.title,
    required this.presets,
    required this.active,
    required this.apply,
    this.more,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: SectionLabel(title.toUpperCase()),
          ),
          LayoutBuilder(
            builder: (context, box) {
              const gap = 8.0;
              final minimum = more == null ? 124.0 : 132.0;
              final capacity = ((box.maxWidth + gap) / (minimum + gap)).floor();
              // When built-ins wrap, keep the three plain looks above the glass.
              int columns(int index) {
                if (more != null) return capacity.clamp(1, 3);
                if (capacity >= presets.length) return presets.length;
                if (index < 3) return capacity.clamp(1, 3);
                return capacity >= 4 ? 4 : capacity.clamp(1, 2);
              }

              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final (index, preset) in presets.indexed)
                    SizedBox(
                      width: (box.maxWidth + gap) / columns(index) - gap,
                      child: _PresetTile(
                        preset: preset,
                        name: _presetName(preset, s),
                        active: preset == active,
                        onTap: () => apply(preset),
                        onMore: more == null ? null : () => more!(preset),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PresetTile extends StatelessWidget {
  final LookPreset preset;
  final String name;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onMore;

  const _PresetTile({
    required this.preset,
    required this.name,
    required this.active,
    required this.onTap,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    const radius = BorderRadius.all(Radius.circular(14));
    return SurfaceBox(
      surface: Surface.panel,
      colour: p.panel,
      radius: radius,
      rim: BorderSide(color: active ? p.muted : p.border),
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            Tooltip(
              message: name,
              excludeFromSemantics: true,
              child: Semantics(
                button: true,
                selected: active,
                child: InkWell(
                  borderRadius: radius,
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _PresetPreview(preset),
                        Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(
                            6,
                            10,
                            onMore == null ? 4 : 40,
                            10,
                          ),
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (active)
              PositionedDirectional(
                top: 10,
                end: 10,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.bg,
                      shape: BoxShape.circle,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(Icons.check_rounded, size: 14, color: p.text),
                    ),
                  ),
                ),
              ),
            if (onMore != null)
              PositionedDirectional(
                bottom: 0,
                end: 0,
                child: IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 40,
                    height: 36,
                  ),
                  icon: const Icon(Icons.more_horiz_rounded, size: 19),
                  color: p.muted,
                  tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
                  onPressed: onMore,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A miniature of the desktop's sidebar and task column in the preset's
/// palette. Live effects stay in the Surfaces preview.
class _PresetPreview extends StatelessWidget {
  final LookPreset preset;

  const _PresetPreview(this.preset);

  @override
  Widget build(BuildContext context) {
    final brightness = switch (preset.themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => MediaQuery.platformBrightnessOf(context),
    };
    final look = preset.look;
    final palette = AppTheme.paletteFor(brightness, look);
    Color composite(Surface surface, Color backdrop) =>
        Color.alphaBlend(look.colourIn(surface, palette, brightness), backdrop);

    final base = Look.defaults.stockIn(Surface.ground, palette, brightness);
    final ground = composite(Surface.ground, base);
    final sidebar = composite(Surface.sidebar, ground);
    final panel = composite(Surface.panel, ground);
    final accent = Tweaks.instance.applyToAccent(preset.accent).color;
    return ClipRRect(
      borderRadius: BorderRadius.circular(9),
      child: SizedBox(
        height: 72,
        child: CustomPaint(
          painter: _PresetPreviewPainter(
            ground: ground,
            sidebar: sidebar,
            panel: panel,
            muted: palette.muted,
            text: palette.text,
            accent: accent,
          ),
        ),
      ),
    );
  }
}

class _PresetPreviewPainter extends CustomPainter {
  final Color ground, sidebar, panel, muted, text, accent;

  const _PresetPreviewPainter({
    required this.ground,
    required this.sidebar,
    required this.panel,
    required this.muted,
    required this.text,
    required this.accent,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rail = size.width * 0.30;
    final content = rail + 7;
    final width = size.width - content - 7;
    final paint = Paint();
    void block(double x, double y, double w, double h, Color fill, double r) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        paint..color = fill,
      );
    }

    canvas.drawRect(Offset.zero & size, paint..color = ground);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, rail, size.height),
      paint..color = sidebar,
    );
    if (size.width < 48) return;
    block(5, 9, rail * 0.53, 4, text, 2);
    block(5, 22, rail - 10, 11, accent.withValues(alpha: 0.28), 4);
    block(8, 26, rail * 0.42, 3, accent, 1.5);
    block(8, 41, rail * 0.42, 3, muted, 1.5);
    block(8, 51, rail * 0.34, 3, muted, 1.5);
    block(content, 11, width * 0.48, 4, text, 2);
    block(content, 22, width, 16, panel, 4);
    block(content + 4, 27, 6, 6, accent, 3);
    block(content + 14, 28, (width - 18) * 0.7, 3, text, 1.5);
    block(content, 42, width, 16, panel, 4);
    block(content + 4, 47, 6, 6, muted, 3);
    block(content + 14, 48, (width - 18) * 0.5, 3, muted, 1.5);
  }

  @override
  bool shouldRepaint(_PresetPreviewPainter old) =>
      ground != old.ground ||
      sidebar != old.sidebar ||
      panel != old.panel ||
      muted != old.muted ||
      text != old.text ||
      accent != old.accent;
}

/// Copies presets for import into another Caldo installation.
Future<void> _copyPresets(
  BuildContext context,
  List<LookPreset> presets,
) async {
  final s = S.of(context);
  await Clipboard.setData(ClipboardData(text: LookPreset.toText(presets)));
  if (context.mounted) _say(context, s.copied);
}

/// Imports presets from the clipboard.
Future<void> _pastePresets(
  BuildContext context,
  SettingsProvider settings,
) async {
  final s = S.of(context);
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  final presets = LookPreset.fromText(text ?? '');
  if (!context.mounted) return;
  if (presets.isEmpty) {
    _say(context, s.presetPasteNone);
    return;
  }
  await settings.addPresets(presets);
  if (context.mounted) {
    _say(context, s.presetsPasted(presets.map((p) => p.name).join(', ')));
  }
}

/// Localize Dark and White only in the built-in list.
String _presetName(LookPreset preset, S s) => !preset.isBuiltIn
    ? preset.name
    : switch (preset.name) {
        'Dark' => s.themeDark,
        'White' => s.presetWhite,
        _ => preset.name,
      };

/// The preset's accent in a little round, where a row has its icon.
class _PresetMark extends StatelessWidget {
  final AppAccent accent;

  const _PresetMark(this.accent);

  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      gradient: accent.gradient,
      shape: BoxShape.circle,
    ),
  );
}

/// Asks for a preset's name — a new one's, or with [preset] a new name for
/// it — or null if put away.
Future<String?> _namePreset(
  BuildContext context,
  SettingsProvider settings, {
  LookPreset? preset,
}) => showAppSheet<String>(
  context,
  child: _PresetNameSheet(
    taken: {
      for (final p in settings.presets)
        if (p.name != preset?.name) p.name,
    },
    name: preset?.name,
  ),
);

class _PresetNameSheet extends StatefulWidget {
  /// The other presets' names, which a save in one of them replaces.
  final Set<String> taken;
  final String? name;

  /// The sheet's title, when it names something other than a preset.
  final String? title;

  const _PresetNameSheet({required this.taken, this.name, this.title});

  @override
  State<_PresetNameSheet> createState() => _PresetNameSheetState();
}

class _PresetNameSheetState extends State<_PresetNameSheet> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    // An empty name keeps the sheet up, as a tick on an empty field does.
    if (name.isEmpty) return;
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final replaces = widget.taken.contains(_name.text.trim());
    return Padding(
      // A sheet is not lifted the way a screen is, so it makes the
      // keyboard's room out of its own height.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title ??
                  (widget.name == null ? s.presetNew : s.presetRename),
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            FieldSurface(
              child: TextField(
                key: presetNameFieldKey,
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(labelText: s.presetName),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
            ),
            if (replaces)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  s.presetReplaces,
                  style: TextStyle(color: p.muted, fontSize: 12.5),
                ),
              ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                SheetAction(
                  label: s.cancel,
                  onTap: () => Navigator.of(context).pop(),
                ),
                SheetAction(label: s.save, onTap: _save),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The name field in the preset sheet.
const presetNameFieldKey = Key('preset-name-field');
