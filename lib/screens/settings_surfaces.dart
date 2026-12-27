part of 'settings_screen.dart';

/// Settings › Appearance › Surfaces: every part of the app, each on a page
/// of its own ([_SurfacePage]) — its colour, then its effects, for those
/// drawn by a painter of ours — and the cards' ink, edge and corners, each
/// on a slider shown as it moves and kept when let go, under a little
/// screen drawn with them — the page itself has no glass over it to judge
/// a blur by.
class _SurfacesPage extends StatelessWidget {
  const _SurfacesPage();

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final s = S.of(context);
    return AppScaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: SurfacesPreview.changesOf(context, settings),
          builder: (context, _) {
            final look = settings.shownLook;
            final base = settings.baseLook;
            return _AppearanceControls.scrollable(
              title: s.surfaces,
              preview: const SurfacesPreview(),
              controls: CustomScrollView(
                slivers: [
                  SliverList.list(children: _surfaces(context, settings, s)),
                  ..._pipelines(context, settings, s),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: _Group(
                        children: [
                          SettingsRow(
                            icon: Icons.restart_alt_rounded,
                            title: _backTo(settings, s),
                            onTap: look == look.resetTo(base)
                                ? null
                                : () =>
                                      settings.update(look: look.resetTo(base)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

List<Widget> _surfaces(BuildContext context, SettingsProvider settings, S s) {
  final look = settings.shownLook;
  final base = settings.baseLook;
  String share(double v) => '${(v * 100).round()}%';
  String plain(double v) => v.round().toString();
  _LookSlider slider({
    required IconData icon,
    required String title,
    required double Function(Look) read,
    required Look Function(Look, double) write,
    required double most,
    double least = 0,
    int? divisions,
    String Function(double)? reads,
  }) => _LookSlider(
    icon: icon,
    title: title,
    value: read(look),
    resetLabel: _backTo(settings, s),
    onReset: read(look) == read(base)
        ? null
        : () => settings.update(look: write(settings.shownLook, read(base))),
    least: least,
    most: most,
    divisions: divisions,
    reads: reads ?? share,
    onTry: (v) => settings.tryLook(write(settings.shownLook, v)),
    onKeep: (v) => settings.update(look: write(settings.shownLook, v)),
  );
  return [
    // Apart by where they are, so like stands with like: what is
    // everywhere, what pops up, what is touched, what is read, and the
    // colours alone.
    for (final group in SurfaceGroup.values)
      _Group(
        label: s.fx('group_${group.name}').toUpperCase(),
        children: [
          for (final surface in Surface.of(group))
            if (surface == Surface.islands)
              _islandsRow(context, s)
            else if (!_nestedSurfaces.containsValue(surface) &&
                surface != Surface.chatIslands)
              _surfaceRow(context, look, surface),
        ],
      ),
    _Group(
      label: s.lookCards.toUpperCase(),
      children: [
        slider(
          icon: Icons.opacity_rounded,
          title: s.lookCardInk,
          read: (l) => l.cardInk,
          write: (l, v) => l.copyWith(cardInk: v),
          most: 2.5,
          divisions: 50,
        ),
        slider(
          icon: Icons.check_box_outlined,
          title: s.lookDoneInk,
          read: (l) => l.doneInk,
          write: (l, v) => l.copyWith(doneInk: v),
          most: 4,
          divisions: 40,
        ),
        slider(
          icon: Icons.crop_square_rounded,
          title: s.lookCardRim,
          read: (l) => l.cardRim,
          write: (l, v) => l.copyWith(cardRim: v),
          most: 1.75,
          divisions: 35,
        ),
        slider(
          icon: Icons.rounded_corner_rounded,
          title: s.lookCorners,
          read: (l) => l.corners,
          write: (l, v) => l.copyWith(corners: v),
          most: 28,
          divisions: 28,
          reads: plain,
        ),
      ],
    ),
  ];
}

SettingsRow _islandsRow(BuildContext context, S s) => SettingsRow(
  icon: _surfaceIcons[Surface.islands],
  title: s.fx('islands'),
  onTap: () => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _Page(
        title: (s) => s.fx('islands'),
        rows: (context, settings, _) => [
          _Group(
            children: [
              for (final surface in [Surface.islands, Surface.chatIslands])
                _surfaceRow(context, settings.shownLook, surface),
            ],
          ),
        ],
      ),
    ),
  ),
);

const _nestedSurfaces = {
  Surface.islands: Surface.islandSelection,
  Surface.pills: Surface.dayViewSelection,
  Surface.replyIcon: Surface.replyCircle,
};

/// Some defaults follow another colour. Keep an explicit pick even if it
/// happens to match that colour today.
String? _defaultLabel(S s, Surface surface) => switch (surface) {
  Surface.subchatLines => s.fx('subchatProjectColour'),
  Surface.replyIcon => s.chatDefault,
  Surface.replyCircle => s.accent,
  _ => null,
};

Color _pickerColour(BuildContext context, Look look, Surface surface) {
  final brightness = Theme.of(context).brightness;
  return look.colourOf(surface, brightness) ??
      switch (surface) {
        Surface.replyIcon => ChatReplyIndicator.defaultInk(
          look.colourOf(Surface.replyCircle, brightness),
        ),
        Surface.replyCircle => AppTheme.accentOf(context).color,
        _ => look.stockIn(surface, AppTheme.of(context), brightness),
      };
}

SettingsRow _surfaceRow(BuildContext context, Look look, Surface surface) {
  final s = S.of(context);
  final brightness = Theme.of(context).brightness;
  final label = look.colourSet(surface, brightness)
      ? null
      : _defaultLabel(s, surface);
  final colour = _pickerColour(context, look, surface);
  return SettingsRow(
    icon: _surfaceIcons[surface],
    title: surface.label(s),
    value: [
      ?look.pipelineOf(surface)?.name,
      if (surface.coloured) label ?? ListStyle.idOf(colour),
      if (surface.effects) _effectsLine(s, look.effectsOf(surface)),
    ].join(' · '),
    trailing: surface.coloured && label == null ? _SurfaceSwatch(colour) : null,
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => _SurfacePage(surface: surface)),
    ),
  );
}

/// What a way back in Appearance is called: back to the preset it puts
/// back ([SettingsProvider.basePreset]), else to as built.
String _backTo(SettingsProvider settings, S s) => switch (settings.basePreset) {
  final preset? => s.lookResetTo(_presetName(preset, s)),
  null => s.lookReset,
};

/// The pipelines kept, each opened on a page of its own, and a new one.
List<Widget> _pipelines(BuildContext context, SettingsProvider settings, S s) {
  final look = settings.shownLook;
  final brightness = Theme.of(context).brightness;
  Widget row(int index) {
    if (index == look.pipelines.length) {
      return SettingsRow(
        icon: Icons.add_rounded,
        title: s.fx('pipeNew'),
        onTap: () async {
          final name = await _namePipeline(context);
          if (name == null || !context.mounted) return;
          final look = settings.shownLook;
          final pipeline = Pipeline.create(
            id: look.nextPipelineId(base: settings.baseLook),
            name: name,
          );
          await settings.update(look: look.withPipeline(pipeline));
          if (context.mounted) _openPipeline(context, pipeline);
        },
      );
    }
    final pipeline = look.pipelines[index];
    return SettingsRow(
      icon: _pipelineIcon,
      title: pipeline.name,
      value: [
        _effectsLine(s, pipeline.effects),
        switch (look.usersOf(pipeline)) {
          [] => s.fx('pipeUnused'),
          final users => users.map((u) => u.label(s)).join(', '),
        },
      ].join(' · '),
      trailing: switch (pipeline.baseOf(brightness)) {
        final colour? => _SurfaceSwatch(colour),
        null => null,
      },
      onTap: () => _openPipeline(context, pipeline),
    );
  }

  // One continuous panel, including for grain or glass, with lazy rows.
  return [
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 16, 0),
        child: SectionLabel(s.fx('pipelines').toUpperCase()),
      ),
    ),
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverSurface(
        surface: Surface.panel,
        colour: AppTheme.of(context).panel,
        radius: SettingsPanel.radius,
        sliver: SliverList.builder(
          itemCount: look.pipelines.length + 1,
          itemBuilder: (_, index) => Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.vertical(
              top: index == 0 ? SettingsPanel.radius.topLeft : Radius.zero,
              bottom: index == look.pipelines.length
                  ? SettingsPanel.radius.bottomLeft
                  : Radius.zero,
            ),
            clipBehavior: index == 0 || index == look.pipelines.length
                ? Clip.antiAlias
                : Clip.none,
            child: row(index),
          ),
        ),
      ),
    ),
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        child: SettingsPanel.note(context, s.fx('pipesHint')),
      ),
    ),
  ];
}

const _pipelineIcon = Icons.account_tree_outlined;

void _openPipeline(BuildContext context, Pipeline pipeline) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => _PipelinePage(id: pipeline.id)));

/// Asks for a pipeline's name — a new one's, or with [name] a new name for
/// it — or null if put away. Names may repeat: a pipeline is held by its id.
Future<String?> _namePipeline(
  BuildContext context, {
  String? name,
  String? title,
}) {
  final s = S.of(context);
  return showAppSheet<String>(
    context,
    child: _PresetNameSheet(
      taken: const {},
      name: name,
      title: title ?? s.fx(name == null ? 'pipeNew' : 'pipeRename'),
    ),
  );
}

/// A colour in a little round, as a row's trailing.
class _SurfaceSwatch extends StatelessWidget {
  final Color colour;

  const _SurfaceSwatch(this.colour);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 8, right: 4),
    child: Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: colour,
        shape: BoxShape.circle,
        border: Border.all(color: AppTheme.of(context).border),
      ),
    ),
  );
}

/// Keeps the sample in view while the controls beneath it scroll.
class _AppearanceControls extends StatelessWidget {
  final String title;
  final SurfacesPreview? preview;
  final Widget controls;

  _AppearanceControls({
    required this.title,
    required this.preview,
    required List<Widget> children,
  }) : controls = ListView(
         padding: const EdgeInsets.only(bottom: 24),
         children: children,
       );

  const _AppearanceControls.scrollable({
    required this.title,
    required this.preview,
    required this.controls,
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ScreenHeader(title: title, showBack: true),
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) {
            final room = box.maxHeight * 0.4;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview case final sample?)
                  if (room >= SurfacesPreview.totalHeight)
                    sample
                  else
                    SizedBox(
                      height: room,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SizedBox(width: box.maxWidth, child: sample),
                      ),
                    ),
                Expanded(child: controls),
              ],
            );
          },
        ),
      ),
    ],
  );
}

const _surfaceIcons = {
  Surface.ground: Icons.texture_rounded,
  Surface.head: Icons.web_asset_rounded,
  Surface.bar: Icons.space_bar_rounded,
  Surface.selection: Icons.radio_button_checked_rounded,
  Surface.selectedTabIcons: Icons.star_outline_rounded,
  Surface.sidebar: Icons.view_sidebar_outlined,
  Surface.popups: Icons.web_stories_outlined,
  Surface.menus: Icons.layers_outlined,
  Surface.dim: Icons.gradient_rounded,
  Surface.field: Icons.input_rounded,
  Surface.chips: Icons.label_outline_rounded,
  Surface.islands: Icons.panorama_wide_angle_outlined,
  Surface.chatIslands: Icons.panorama_wide_angle_outlined,
  Surface.chatSelection: Icons.view_list_outlined,
  Surface.messageSelection: Icons.check_circle_outline_rounded,
  Surface.islandSelection: Icons.radio_button_checked_rounded,
  Surface.buttons: Icons.smart_button_outlined,
  Surface.pills: Icons.label_outline_rounded,
  Surface.dayViewSelection: Icons.view_agenda_outlined,
  Surface.actionBars: Icons.undo_rounded,
  Surface.messageBar: Icons.chat_bubble_outline_rounded,
  Surface.sendButton: Icons.arrow_circle_up_rounded,
  Surface.replyIcon: Icons.reply_rounded,
  Surface.replyCircle: Icons.circle_outlined,
  Surface.usageLimit: Icons.timelapse_rounded,
  Surface.cards: Icons.view_agenda_outlined,
  Surface.panel: Icons.view_day_outlined,
  Surface.calendar: Icons.calendar_month_outlined,
  Surface.bubble: Icons.chat_bubble_outline_rounded,
  Surface.chatCards: Icons.build_circle_outlined,
  Surface.subchatLines: Icons.subdirectory_arrow_right_rounded,
  Surface.galleryPlaceholders: Icons.image_outlined,
  Surface.text: Icons.text_fields_rounded,
  Surface.muted: Icons.short_text_rounded,
  Surface.faint: Icons.notes_rounded,
  Surface.lines: Icons.horizontal_rule_rounded,
  Surface.outlines: Icons.rounded_corner_rounded,
  Surface.signals: Icons.traffic_outlined,
};

const _effectIcons = {
  'noise': Icons.scatter_plot_outlined,
  'blur': Icons.blur_on_rounded,
  'palette': Icons.palette_outlined,
  'brightness': Icons.brightness_6_outlined,
  'image': Icons.image_outlined,
  'glass': Icons.water_drop_outlined,
};

/// A glass's effects in a line, in the order they are drawn.
String _effectsLine(S s, List<Effect> effects) => effects.isEmpty
    ? s.fx('none')
    : effects.map((e) => e.kind.label(s)).join(' → ');

String _pipelineColourLabel(S s, Color? colour) =>
    colour == null ? s.fx('pipeSurfaceColour') : ListStyle.idOf(colour);

/// One surface: the pipeline it uses, if any, its colour for the theme in
/// force, picked and at an opacity, then its effects — a blur among them
/// makes it a glass — as Blur my Shell's pipelines are: a run
/// drawn first to last ([_EffectRun]). On a pipeline, the colour and the
/// effects set here are the pipeline's, for every surface using it. Shown
/// on the little screen above as they change, as the sliders are.
class _SurfacePage extends StatelessWidget {
  final Surface surface;

  const _SurfacePage({required this.surface});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final colourFirst =
        surface.group == SurfaceGroup.chat ||
        surface == Surface.buttons ||
        surface == Surface.pills ||
        surface == Surface.dayViewSelection ||
        surface == Surface.islands ||
        surface == Surface.islandSelection;
    return ListenableBuilder(
      // A look being tried is drawn here alone (`tryLook`).
      listenable: SurfacesPreview.changesOf(context, settings),
      builder: (context, _) => AppScaffold(
        body: SafeArea(
          child: _AppearanceControls(
            title: surface.label(S.of(context)),
            preview: surface == Surface.subchatLines
                ? null
                : SurfacesPreview(surface: surface),
            children: [
              if (surface == Surface.selectedTabIcons)
                _tabIconStyle(context, settings),
              if (_nestedSurfaces[surface] case final nested?)
                _Group(
                  children: [_surfaceRow(context, settings.shownLook, nested)],
                ),
              if (surface.effects && !colourFirst)
                ..._pipeline(context, settings),
              if (surface.coloured) ..._colour(context, settings),
              if (surface == Surface.signals) ..._signals(context, settings),
              if (surface.effects && colourFirst)
                ..._pipeline(context, settings),
              if (surface.effects) ..._effects(context, settings),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabIconStyle(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final filled = settings.shownLook.fillSelectedTabIcons;
    final base = settings.baseLook.fillSelectedTabIcons;
    final title = s.fx('tabIconStyle');
    String label(bool fill) => s.fx(fill ? 'tabIconFilled' : 'tabIconOutline');
    Future<void> keep(bool fill) => settings.update(
      look: settings.shownLook.copyWith(fillSelectedTabIcons: fill),
    );
    return _Group(
      children: [
        SettingsRow(
          icon: filled ? Icons.star_rounded : Icons.star_outline_rounded,
          title: title,
          value: label(filled),
          trailing: filled == base
              ? null
              : IconButton(
                  tooltip: _backTo(settings, s),
                  icon: const Icon(Icons.restart_alt_rounded, size: 20),
                  onPressed: () => keep(base),
                ),
          onTap: () async {
            final picked = await choose<bool>(
              context,
              title: title,
              selected: filled,
              options: [
                Option(true, label(true), icon: Icons.star_rounded),
                Option(false, label(false), icon: Icons.star_outline_rounded),
              ],
            );
            if (picked != null) await keep(picked);
          },
        ),
      ],
    );
  }

  /// The pipeline it uses, picked from those kept, or its own colour and
  /// effects kept as a new one.
  List<Widget> _pipeline(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final look = settings.shownLook;
    final pipeline = look.pipelineOf(surface);
    final base = settings.baseLook;
    final savedPipeline = base.pipelineOf(surface);
    final others = pipeline == null
        ? const <Surface>[]
        : [...look.usersOf(pipeline).where((u) => u != surface)];
    return [
      _Group(
        label: s.fx('pipeline').toUpperCase(),
        footnote: pipeline == null
            ? null
            : [
                s.fx('pipeShared'),
                if (others.isNotEmpty)
                  '${s.fx('pipeAlso')}: '
                      '${others.map((u) => u.label(s)).join(', ')}.',
              ].join(' '),
        children: [
          SettingsRow(
            icon: _pipelineIcon,
            title: s.fx('pipeline'),
            value: pipeline?.name ?? s.fx('pipeNone'),
            trailing: pipeline == null
                ? null
                : IconButton(
                    tooltip: s.fx('pipeEdit'),
                    icon: Icon(
                      Icons.tune_rounded,
                      size: 20,
                      color: AppTheme.of(context).muted,
                    ),
                    onPressed: () => _openPipeline(context, pipeline),
                  ),
            onTap: () async {
              final picked = await choose<int>(
                context,
                title: s.fx('pipeline'),
                selected: pipeline?.id ?? 0,
                options: [
                  Option(0, s.fx('pipeNone'), icon: _surfaceIcons[surface]),
                  for (final p in look.pipelines)
                    Option(
                      p.id,
                      p.name,
                      icon: _pipelineIcon,
                      detail: _effectsLine(s, p.effects),
                    ),
                ],
              );
              if (picked == null) return;
              final now = settings.shownLook;
              settings.update(
                look: now.using(surface, now.pipelineById(picked)),
              );
            },
          ),
          if (!look.assignmentAs(base, surface))
            SettingsRow(
              icon: Icons.restart_alt_rounded,
              title: _backTo(settings, s),
              value: savedPipeline?.name ?? s.fx('pipeNone'),
              onTap: () => settings.update(
                look: settings.shownLook.withAssignmentOf(base, surface),
              ),
            ),
          if (pipeline == null)
            SettingsRow(
              icon: Icons.save_alt_rounded,
              title: s.fx('pipeSave'),
              onTap: () async {
                final name = await _namePipeline(context);
                if (name == null || !context.mounted) return;
                final brightness = Theme.of(context).brightness;
                final look = settings.shownLook;
                settings.update(
                  look: look.savePipeline(
                    name,
                    surface: surface,
                    brightness: brightness,
                    colour: look.colourIn(
                      surface,
                      AppTheme.of(context),
                      brightness,
                    ),
                    base: settings.baseLook,
                  ),
                );
              },
            ),
        ],
      ),
    ];
  }

  /// The colour and opacity controls edit the surface or its shared pipeline.
  List<Widget> _colour(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    final look = settings.shownLook;
    final pipeline = look.pipelineOf(surface);
    final colour = _pickerColour(context, look, surface);
    final stock = look.stockIn(surface, p, brightness);
    final base = settings.baseLook;
    final savedPipeline = pipeline == null
        ? null
        : base.presetPipelineFor(pipeline);
    final canRestore = pipeline == null || savedPipeline != null;
    final defaultLabel = _defaultLabel(s, surface);
    String label(Look from, Color drawn) =>
        defaultLabel != null && !from.colourSet(surface, brightness)
        ? defaultLabel
        : ListStyle.idOf(drawn);
    final back = base.colourIn(
      surface,
      AppTheme.paletteFor(brightness, base),
      brightness,
    );
    final set = !look.colourAs(base, surface, brightness);
    Look lookWith(Color c) => settings.shownLook.withColour(
      surface,
      brightness,
      // The outlined button is clear at stock.
      defaultLabel == null &&
              surface != Surface.buttons &&
              pipeline == null &&
              c.toARGB32() == stock.toARGB32()
          ? null
          : c,
    );
    VoidCallback? restoreOpacity() {
      if (pipeline == null) {
        return colour.a == back.a
            ? null
            : () => settings.update(
                look: lookWith(colour.withValues(alpha: back.a)),
              );
      }
      if (savedPipeline == null || pipeline.opacity == savedPipeline.opacity) {
        return null;
      }
      return () => settings.update(
        look: settings.shownLook.withPipeline(
          pipeline.copyWith(opacity: () => savedPipeline.opacity),
        ),
      );
    }

    return [
      _Group(
        label: s.fx('colour').toUpperCase(),
        footnote: s.fx(
          brightness == Brightness.dark ? 'colourDark' : 'colourLight',
        ),
        children: [
          SettingsRow(
            leading: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: colour.withValues(alpha: 1),
                shape: BoxShape.circle,
                border: Border.all(color: p.border),
              ),
            ),
            title: s.fx('colour'),
            value: label(look, colour),
            onTap: () async {
              final id = await showCustomColourSheet(
                context,
                start: colour.withValues(alpha: 1),
              );
              final rgb = id == null
                  ? null
                  : int.tryParse(id.substring(1), radix: 16);
              if (rgb == null) return;
              settings.update(
                look: lookWith(Color((colour.toARGB32() & 0xFF000000) | rgb)),
              );
            },
          ),
          // Let through at it, blurred or not: the dim is black at half.
          if (surface.effects ||
              surface == Surface.outlines ||
              surface == Surface.chatSelection ||
              surface == Surface.messageSelection ||
              surface == Surface.galleryPlaceholders)
            _LookSlider(
              icon: Icons.opacity_rounded,
              title: s.fx('p_opacity'),
              value: colour.a,
              resetLabel: _backTo(settings, s),
              onReset: restoreOpacity(),
              most: 1,
              divisions: 100,
              reads: (v) => '${(v * 100).round()}%',
              onTry: (v) =>
                  settings.tryLook(lookWith(colour.withValues(alpha: v))),
              onKeep: (v) =>
                  settings.update(look: lookWith(colour.withValues(alpha: v))),
            ),
          if (canRestore)
            SettingsRow(
              icon: Icons.restart_alt_rounded,
              title: _backTo(settings, s),
              value: savedPipeline == null
                  ? label(base, back)
                  : _pipelineColourLabel(s, savedPipeline.baseOf(brightness)),
              onTap: set
                  ? () => settings.update(
                      look: settings.shownLook.withColourOf(
                        base,
                        surface,
                        brightness,
                      ),
                    )
                  : null,
            ),
        ],
      ),
    ];
  }

  /// Each signal's colour, the same in both themes, and back as built.
  List<Widget> _signals(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final look = settings.shownLook;
    final base = settings.baseLook;
    return [
      _Group(
        footnote: s.fx('signalsHint'),
        children: [
          for (final signal in Signal.values)
            SettingsRow(
              leading: _SurfaceSwatch(AppColors.signal(signal)),
              title: signal.label(s),
              value: ListStyle.idOf(AppColors.signal(signal)),
              onTap: () async {
                final id = await showCustomColourSheet(
                  context,
                  start: AppColors.signal(signal),
                );
                final rgb = id == null
                    ? null
                    : int.tryParse(id.substring(1), radix: 16);
                if (rgb == null) return;
                settings.update(
                  look: settings.shownLook.withSignal(
                    signal,
                    Color(0xFF000000 | rgb),
                  ),
                );
              },
            ),
        ],
      ),
      _Group(
        children: [
          SettingsRow(
            icon: Icons.restart_alt_rounded,
            title: _backTo(settings, s),
            onTap: look.signalsAs(base)
                ? null
                : () => settings.update(
                    look: settings.shownLook.withSignalsOf(base),
                  ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _effects(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final look = settings.shownLook;
    final effects = look.effectsOf(surface);
    final pipeline = look.pipelineOf(surface);
    final glass = look.glassOf(surface);
    final base = settings.baseLook;
    final savedEffects = pipeline == null
        ? base.effectsOf(surface)
        : base.presetPipelineFor(pipeline)?.effects;
    final glasses = [
      for (final other in Surface.withEffects)
        if (look.glassOf(other)) other,
    ];
    Look lookWith(List<Effect>? list) =>
        settings.shownLook.withEffects(surface, list);
    return [
      _Group(
        label: s.fx('effects').toUpperCase(),
        footnote: [
          s.fx(glass ? 'order' : 'orderOwn'),
          if (!surface.frosts) s.fx('frost'),
          if (!Effects.shaders) s.fx('notHere'),
        ].join(' '),
        children: [
          _EffectRun(
            effects: effects,
            savedEffects: savedEffects,
            resetLabel: _backTo(settings, s),
            onTry: (list) => settings.tryLook(lookWith(list)),
            onKeep: (list) => settings.update(look: lookWith(list)),
          ),
        ],
      ),
      if (savedEffects != null)
        _Group(
          children: [
            // One without a blur has its effects drawn over its own
            // painting, not over what is under: copied there, they
            // would change what it is.
            if (pipeline == null && glass)
              SettingsRow(
                icon: Icons.copy_all_rounded,
                title: s.fx('everywhere'),
                onTap:
                    glasses.every(
                      (other) => listEquals(
                        settings.shownLook.effectsOf(other),
                        effects,
                      ),
                    )
                    ? null
                    : () {
                        var look = settings.shownLook;
                        for (final other in glasses) {
                          look = look.withEffects(other, effects);
                        }
                        settings.update(look: look);
                      },
              ),
            SettingsRow(
              icon: Icons.restart_alt_rounded,
              title: _backTo(settings, s),
              value: _effectsLine(s, savedEffects),
              onTap: look.effectsAs(base, surface)
                  ? null
                  : () => settings.update(
                      look: settings.shownLook.withEffectsOf(base, surface),
                    ),
            ),
          ],
        ),
    ];
  }
}

/// A pipeline kept (Settings › Appearance › Surfaces › Pipelines): its
/// name, its base colour for the theme in force and the opacity it is
/// laid at, its effects, and the surfaces using it, each switched on or
/// off here. Shown on the little screen above on the first surface using
/// it.
class _PipelinePage extends StatelessWidget {
  final int id;

  const _PipelinePage({required this.id});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return ListenableBuilder(
      listenable: SurfacesPreview.changesOf(context, settings),
      builder: (context, _) {
        final s = S.of(context);
        final look = settings.shownLook;
        final pipeline = look.pipelineById(id);
        // Deleted, while the page goes.
        if (pipeline == null) return const AppScaffold(body: SizedBox());
        final base = settings.baseLook;
        final savedPipeline = base.presetPipelineFor(pipeline);
        final resetLabel = _backTo(settings, s);
        final users = look.usersOf(pipeline);
        void tryIt(Pipeline p) =>
            settings.tryLook(settings.shownLook.withPipeline(p));
        void keep(Pipeline p) =>
            settings.update(look: settings.shownLook.withPipeline(p));
        return AppScaffold(
          body: SafeArea(
            child: _AppearanceControls(
              title: pipeline.name,
              preview: SurfacesPreview(
                surface: users.firstOrNull,
                unusedPipeline: users.isEmpty ? pipeline : null,
              ),
              children: [
                _Group(
                  children: [
                    if (savedPipeline != null)
                      SettingsRow(
                        icon: Icons.restart_alt_rounded,
                        title: resetLabel,
                        onTap: look == look.withPipelineOf(base, id)
                            ? null
                            : () => settings.update(
                                look: settings.shownLook.withPipelineOf(
                                  base,
                                  id,
                                ),
                              ),
                      ),
                    SettingsRow(
                      icon: Icons.edit_outlined,
                      title: s.fx('pipeRename'),
                      value: pipeline.name,
                      onTap: () async {
                        final name = await _namePipeline(
                          context,
                          name: pipeline.name,
                        );
                        if (name != null) keep(pipeline.copyWith(name: name));
                      },
                    ),
                    SettingsRow(
                      icon: Icons.copy_rounded,
                      title: s.fx('pipeDuplicate'),
                      onTap: () async {
                        final name = await _namePipeline(
                          context,
                          name: s.pipelineCopyName(pipeline.name),
                          title: s.fx('pipeDuplicate'),
                        );
                        if (name == null || !context.mounted) return;
                        final saved = settings.look;
                        final source = saved.pipelineById(id);
                        if (source == null) return;
                        final copy = source.copyAs(
                          id: saved.nextPipelineId(base: settings.baseLook),
                          name: name,
                        );
                        await settings.update(look: saved.withPipeline(copy));
                        if (context.mounted) _openPipeline(context, copy);
                      },
                    ),
                  ],
                ),
                _colour(
                  context,
                  pipeline,
                  savedPipeline,
                  resetLabel,
                  tryIt,
                  keep,
                ),
                _Group(
                  label: s.fx('effects').toUpperCase(),
                  footnote: [
                    s.fx('pipeOrder'),
                    if (!Effects.shaders) s.fx('notHere'),
                  ].join(' '),
                  children: [
                    _EffectRun(
                      effects: pipeline.effects,
                      savedEffects: savedPipeline?.effects,
                      resetLabel: resetLabel,
                      onTry: (list) => tryIt(pipeline.copyWith(effects: list)),
                      onKeep: (list) => keep(pipeline.copyWith(effects: list)),
                    ),
                    if (savedPipeline != null)
                      SettingsRow(
                        icon: Icons.restart_alt_rounded,
                        title: resetLabel,
                        value: _effectsLine(s, savedPipeline.effects),
                        onTap:
                            listEquals(pipeline.effects, savedPipeline.effects)
                            ? null
                            : () => keep(
                                pipeline.copyWith(
                                  effects: savedPipeline.effects,
                                ),
                              ),
                      ),
                  ],
                ),
                _Group(
                  label: s.fx('pipeUsedBy').toUpperCase(),
                  children: [
                    for (final surface in Surface.values)
                      if (surface.effects)
                        _SwitchRow(
                          icon: _surfaceIcons[surface]!,
                          title: surface.label(s),
                          // Where it is on another, which a switch here
                          // takes it from.
                          hint: switch (look.pipelineOf(surface)) {
                            final other? when other.id != id => other.name,
                            _ => null,
                          },
                          value: users.contains(surface),
                          onChanged: (on) => settings.update(
                            look: settings.shownLook.using(
                              surface,
                              on ? pipeline : null,
                            ),
                          ),
                        ),
                  ],
                ),
                _Group(
                  footnote: s.fx('pipeDeleteHint'),
                  children: [
                    SettingsRow(
                      icon: Icons.delete_outline,
                      title: s.fx('pipeDelete'),
                      onTap: () {
                        Navigator.of(context).pop();
                        settings.update(
                          look: settings.shownLook.withoutPipeline(pipeline),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _colour(
    BuildContext context,
    Pipeline pipeline,
    Pipeline? saved,
    String resetLabel,
    ValueChanged<Pipeline> tryIt,
    ValueChanged<Pipeline> keep,
  ) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    final base = pipeline.baseOf(brightness);
    final savedColour = saved?.baseOf(brightness);
    final fill = Surface.head.fill;
    Pipeline withOpacity(double? v) => pipeline.copyWith(opacity: () => v);
    return _Group(
      label: s.fx('colour').toUpperCase(),
      footnote: [
        s.fx(brightness == Brightness.dark ? 'colourDark' : 'colourLight'),
        s.fx('pipeOpacity'),
      ].join(' '),
      children: [
        SettingsRow(
          leading: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: base,
              shape: BoxShape.circle,
              border: Border.all(color: p.border),
            ),
          ),
          title: s.fx('pipeBaseColour'),
          value: _pipelineColourLabel(s, base),
          onTap: () async {
            final id = await showCustomColourSheet(
              context,
              start: base ?? p.panel,
            );
            final rgb = id == null
                ? null
                : int.tryParse(id.substring(1), radix: 16);
            if (rgb == null) return;
            keep(pipeline.withBase(brightness, Color(0xFF000000 | rgb)));
          },
        ),
        if (saved != null)
          SettingsRow(
            icon: Icons.restart_alt_rounded,
            title: resetLabel,
            value: _pipelineColourLabel(s, savedColour),
            onTap: base == savedColour
                ? null
                : () => keep(pipeline.withBase(brightness, savedColour)),
          ),
        _LookSlider(
          icon: Icons.opacity_rounded,
          title: s.fx('p_opacity'),
          value: pipeline.opacity ?? fill,
          resetLabel: resetLabel,
          onReset: saved == null || pipeline.opacity == saved.opacity
              ? null
              : () => keep(withOpacity(saved.opacity)),
          most: 1,
          divisions: 100,
          reads: (v) => pipeline.opacity == null
              ? s.fx('pipeSurfaceOpacity')
              : '${(v * 100).round()}%',
          onTry: (v) => tryIt(withOpacity(v)),
          onKeep: (v) => keep(withOpacity(v)),
        ),
      ],
    );
  }
}

/// A run of effects, as Blur my Shell's pipelines are: drawn first to
/// last, each added from the list of them, dragged into its place, opened
/// for its settings or taken out — a surface's own, or a pipeline's.
class _EffectRun extends StatefulWidget {
  final List<Effect> effects;
  final List<Effect>? savedEffects;
  final String resetLabel;

  /// The run while a slider moves, and as kept.
  final ValueChanged<List<Effect>> onTry, onKeep;

  const _EffectRun({
    required this.effects,
    required this.savedEffects,
    required this.resetLabel,
    required this.onTry,
    required this.onKeep,
  });

  @override
  State<_EffectRun> createState() => _EffectRunState();
}

class _EffectRunState extends State<_EffectRun> {
  /// The effect open for its settings, by its place in the run.
  int? _open;
  bool _reveal = false;
  final _firstControl = GlobalKey();

  void _show(int? index) {
    setState(() {
      _open = index;
      _reveal = index != null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final effects = widget.effects;
    // Effects have no saved ID. Match repeated kinds in their run order.
    final savedByKind = <EffectKind, List<Effect>>{};
    for (final effect in widget.savedEffects ?? const <Effect>[]) {
      (savedByKind[effect.kind] ??= []).add(effect);
    }
    final matches = [
      for (final effect in effects)
        switch (savedByKind[effect.kind]) {
          final saved? when saved.isNotEmpty => saved.removeAt(0),
          _ => null,
        },
    ];
    void keep(List<Effect> list) => widget.onKeep(list);
    if (_reveal && _open! < effects.length) {
      _reveal = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final control = _firstControl.currentContext;
        if (control == null) return;
        Scrollable.ensureVisible(
          control,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (effects.isEmpty)
          SettingsRow(icon: Icons.layers_clear_outlined, title: s.fx('none')),
        if (effects.isNotEmpty)
          ReorderableListView(
            shrinkWrap: true,
            primary: false,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorderStart: (_) => HapticFeedback.mediumImpact(),
            onReorder: (from, to) {
              final target = to > from ? to - 1 : to;
              if (from == target) return;
              final list = effects.indexed.toList();
              list.insert(target, list.removeAt(from));
              setState(() {
                if (_open != null) {
                  _open = list.indexWhere((entry) => entry.$1 == _open);
                }
              });
              keep([for (final (_, effect) in list) effect]);
            },
            children: [
              for (var i = 0; i < effects.length; i++)
                _EffectTile(
                  // By value: an ObjectKey of a record made each build
                  // was a new key at each slider step, and the tile,
                  // built afresh, dropped the drag.
                  key: ValueKey((i, effects[i].kind)),
                  index: i,
                  effect: effects[i],
                  saved: matches[i],
                  resetLabel: widget.resetLabel,
                  open: _open == i,
                  firstControlKey: _open == i ? _firstControl : null,
                  onToggle: () => _show(_open == i ? null : i),
                  onTry: (e) => widget.onTry([...effects]..[i] = e),
                  onKeep: (e) => keep([...effects]..[i] = e),
                  onRemove: () {
                    final open = _open;
                    if (open == i) {
                      _show(null);
                    } else if (open != null && open > i) {
                      setState(() => _open = open - 1);
                    }
                    keep([...effects]..removeAt(i));
                  },
                ),
            ],
          ),
        SettingsRow(
          icon: Icons.add_rounded,
          title: s.fx('add'),
          onTap: () async {
            final kind = await _pickEffect(context);
            if (!mounted || kind == null) return;
            final current = widget.effects;
            _show(kind.params.isEmpty ? null : current.length);
            keep([...current, Effect(kind)]);
          },
        ),
      ],
    );
  }
}

/// The list of effects to add one from.
Future<EffectKind?> _pickEffect(BuildContext context) {
  final s = S.of(context);
  return choose<EffectKind>(
    context,
    title: s.fx('add'),
    selected: null,
    options: [
      for (final kind in EffectKind.values)
        Option(
          kind,
          Effects.supports(kind)
              ? '${kind.label(s)} — ${kind.hint(s)}'
              : '${kind.label(s)} — ${s.fx('notDrawn')}',
          icon: _effectIcons[kind.icon],
        ),
    ],
  );
}

/// Tap the header to open the settings, or hold it to move the effect.
class _EffectTile extends StatelessWidget {
  final int index;
  final Effect effect;
  final Effect? saved;
  final String resetLabel;
  final bool open;
  final Key? firstControlKey;
  final VoidCallback onToggle;
  final ValueChanged<Effect> onTry, onKeep;
  final VoidCallback onRemove;

  const _EffectTile({
    super.key,
    required this.index,
    required this.effect,
    required this.saved,
    required this.resetLabel,
    required this.open,
    required this.firstControlKey,
    required this.onToggle,
    required this.onTry,
    required this.onKeep,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final kind = effect.kind;
    final params = kind.params;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ReorderableDelayedDragStartListener(
            index: index,
            child: Semantics(
              expanded: params.isEmpty ? null : open,
              child: SettingsRow(
                leading: Icon(
                  _effectIcons[kind.icon],
                  size: 21,
                  color: Effects.supports(kind) ? p.muted : p.faint,
                ),
                title: '${index + 1}. ${kind.label(s)}',
                value: Effects.supports(kind) ? kind.hint(s) : s.fx('notDrawn'),
                warn: !Effects.supports(kind),
                selected: open,
                onTap: params.isEmpty ? null : onToggle,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (params.isNotEmpty)
                      AnimatedRotation(
                        turns: open ? .5 : 0,
                        duration: controlMotionOf(context),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: p.muted,
                        ),
                      ),
                    if (saved case final baseline? when baseline != effect)
                      IconButton(
                        tooltip: resetLabel,
                        icon: Icon(
                          Icons.undo_rounded,
                          size: 20,
                          color: p.muted,
                        ),
                        onPressed: () => onKeep(baseline),
                      ),
                    IconButton(
                      tooltip: s.remove,
                      icon: Icon(Icons.close_rounded, size: 20, color: p.muted),
                      onPressed: onRemove,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (params.isNotEmpty)
            ControlReveal(
              open: open,
              enter: true,
              child: Column(
                children: [
                  KeyedSubtree(
                    key: firstControlKey,
                    child: _param(context, params.first),
                  ),
                  for (final param in params.skip(1)) _param(context, param),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _param(BuildContext context, Param param) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final title = param.label(s);
    final value = effect[param.key];
    final baseline = saved?[param.key];
    String reads(double v) => param.type == ParamType.whole
        ? '${v.round()}${param.unit}'
        : param.most - param.least > 4
        ? '${v.round()}${param.unit}'
        : v.toStringAsFixed(2);
    switch (param.type) {
      case ParamType.amount || ParamType.whole:
        return _LookSlider(
          icon: Icons.tune_rounded,
          title: title,
          value: (value as num).toDouble(),
          resetLabel: resetLabel,
          onReset: baseline == null || baseline == value
              ? null
              : () => onKeep(effect.withValue(param.key, baseline)),
          least: param.least,
          most: param.most,
          divisions: param.divisions,
          reads: reads,
          onTry: (v) => onTry(effect.withValue(param.key, v)),
          onKeep: (v) => onKeep(effect.withValue(param.key, v)),
        );
      case ParamType.choice:
        final at = value as int;
        return SettingsRow(
          icon: Icons.list_rounded,
          title: title,
          value: param.choiceLabel(s, at),
          onTap: () async {
            final picked = await choose<int>(
              context,
              title: title,
              selected: at,
              options: [
                for (var i = 0; i < param.choices.length; i++)
                  Option(i, param.choiceLabel(s, i)),
              ],
            );
            if (picked != null) onKeep(effect.withValue(param.key, picked));
          },
        );
      case ParamType.toggle:
        return _SwitchRow(
          icon: Icons.play_circle_outline_rounded,
          title: title,
          value: value == 1,
          onChanged: (on) => onKeep(effect.withValue(param.key, on ? 1 : 0)),
        );
      case ParamType.colour:
        final colour = Color(value as int);
        int withAlpha(double a) =>
            colour.withValues(alpha: a).toARGB32() & 0xFFFFFFFF;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsRow(
              leading: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: colour.withValues(alpha: 1),
                  shape: BoxShape.circle,
                  border: Border.all(color: p.border),
                ),
              ),
              title: title,
              value: ListStyle.idOf(colour),
              onTap: () async {
                final id = await showCustomColourSheet(
                  context,
                  start: colour.withValues(alpha: 1),
                );
                final rgb = id == null
                    ? null
                    : int.tryParse(id.substring(1), radix: 16);
                if (rgb == null) return;
                onKeep(
                  effect.withValue(
                    param.key,
                    (colour.toARGB32() & 0xFF000000) | rgb,
                  ),
                );
              },
            ),
            _LookSlider(
              icon: Icons.opacity_rounded,
              title: s.fx('p_opacity'),
              value: colour.a,
              resetLabel: resetLabel,
              onReset: switch (baseline) {
                final int argb when (argb >>> 24) != (value >>> 24) =>
                  () => onKeep(
                    effect.withValue(param.key, withAlpha(Color(argb).a)),
                  ),
                _ => null,
              },
              most: 1,
              divisions: 100,
              reads: (v) => '${(v * 100).round()}%',
              onTry: (v) => onTry(effect.withValue(param.key, withAlpha(v))),
              onKeep: (v) => onKeep(effect.withValue(param.key, withAlpha(v))),
            ),
          ],
        );
      case ParamType.file:
        final file = value as String;
        return SettingsRow(
          icon: Icons.image_outlined,
          title: s.fx('pickImage'),
          value: file.isEmpty ? s.fx('noImage') : path.basename(file),
          warn: file.isEmpty,
          onTap: () async {
            final picked = await _pickPicture();
            if (picked != null) onKeep(effect.withValue(param.key, picked));
          },
        );
    }
  }
}

/// Has the user pick a picture for the image effect and keeps a copy of
/// it beside the attachments, in a folder of the look's own, as a task's
/// attachment is copied rather than linked. Its path, or null if none was
/// picked.
Future<String?> _pickPicture() async {
  final attachments = Attachments.instance;
  final from = attachments.dir;
  if (from == null) return null;
  final picked = await attachments.pick(AttachFrom.photos);
  if (picked.attached.isEmpty) return null;
  final copy = attachments.fileOf(picked.attached.first);
  if (copy == null || !copy.existsSync()) return null;
  final into = Directory(path.join(path.dirname(from), 'look'));
  await into.create(recursive: true);
  final kept = path.join(
    into.path,
    '${DateTime.now().millisecondsSinceEpoch}-${path.basename(copy.path)}',
  );
  await copy.copy(kept);
  // The attachment's own copy belongs to no task; the next start's sweep
  // would take it, and it is taken now.
  try {
    path.equals(copy.parent.path, from)
        ? await copy.delete()
        : await copy.parent.delete(recursive: true);
  } catch (_) {}
  return kept;
}

/// One number of the look on a slider: put in force as it moves
/// ([onTry]), kept when let go ([onKeep]), with a preset restore.
class _LookSlider extends StatelessWidget {
  final IconData icon;
  final String title;
  final double value, least, most;
  final String resetLabel;
  final VoidCallback? onReset;
  final int? divisions;
  final String Function(double) reads;
  final ValueChanged<double> onTry;
  final ValueChanged<double> onKeep;

  const _LookSlider({
    required this.icon,
    required this.title,
    required this.value,
    required this.resetLabel,
    required this.onReset,
    this.least = 0,
    required this.most,
    this.divisions,
    required this.reads,
    required this.onTry,
    required this.onKeep,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                SizedBox(
                  width: 24,
                  child: Icon(icon, size: 21, color: p.muted),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      color: p.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth * .4),
                  child: Text(
                    reads(value),
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      color: onReset != null ? p.text : p.muted,
                      fontSize: 13,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                // Reserve the button's room so the reading does not jump.
                SizedBox(
                  width: 44,
                  height: 44,
                  child: onReset != null
                      ? IconButton(
                          icon: Icon(
                            Icons.undo_rounded,
                            size: 20,
                            color: p.muted,
                          ),
                          tooltip: resetLabel,
                          onPressed: onReset,
                        )
                      : null,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(
              left: SettingsRow.textStart - 16 - 16,
            ),
            child: Semantics(
              label: title,
              child: Slider(
                value: value.clamp(least, most),
                min: least,
                max: most,
                divisions: divisions,
                onChanged: onTry,
                onChangeEnd: onKeep,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
