part of 'settings_screen.dart';

/// Settings › Appearance › Presets: the appearance in force kept under a
/// name, and those kept, each put back with a tap — theme, accent and every
/// surface at once. The one the app is drawn as is ticked.
List<Widget> _presets(BuildContext context, SettingsProvider settings, S s) {
  final inForce = settings.presetInForce;
  void apply(LookPreset preset) {
    // Cross-faded as a change of theme is from its own row.
    void put() => settings.applyPreset(preset);
    final switcher = ThemeSwitcher.of(context);
    switcher == null ? put() : switcher.change(put);
  }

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

  Widget row(LookPreset preset) => _Row(
    leading: _PresetMark(preset.accent),
    title: _presetName(preset, s),
    value: _themeNames(s)[preset.themeMode],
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

  return [
    _Group(
      footnote: settings.presets.isEmpty ? s.presetsNone : null,
      children: [
        _Row(
          icon: Icons.bookmark_add_outlined,
          title: s.presetSave,
          onTap: () async {
            final name = await _namePreset(context, settings);
            if (name != null) await settings.savePreset(name);
          },
        ),
        _Row(
          icon: Icons.content_paste_rounded,
          title: s.presetPaste,
          onTap: () => _pastePresets(context, settings),
        ),
        if (settings.presets.length > 1)
          _Row(
            icon: Icons.copy_rounded,
            title: s.presetsCopy,
            onTap: () => _copyPresets(context, settings.presets),
          ),
      ],
    ),
    if (settings.presets.isNotEmpty)
      _Group(
        label: s.presets.toUpperCase(),
        children: [for (final preset in settings.presets) row(preset)],
      ),
    _Group(
      label: s.presetsBuiltIn.toUpperCase(),
      children: [for (final preset in LookPreset.builtIn) row(preset)],
    ),
  ];
}

/// Puts [presets] on the clipboard as text ([LookPreset.toText]), to be
/// pasted into a chat with an agent or into another Caldo.
Future<void> _copyPresets(
  BuildContext context,
  List<LookPreset> presets,
) async {
  final s = S.of(context);
  await Clipboard.setData(ClipboardData(text: LookPreset.toText(presets)));
  if (context.mounted) _say(context, s.presetsCopied);
}

/// Keeps the presets on the clipboard, as [_copyPresets] puts them there
/// or an agent writes them, among those kept.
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

/// [preset]'s name as shown: one the app comes with in the words of the
/// language in force, one kept as it was named.
String _presetName(LookPreset preset, S s) => !preset.isBuiltIn
    ? preset.name
    : switch (preset.name) {
        'Dark' => s.themeDark,
        'Light' => s.themeLight,
        _ => s.presetIndigo,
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
