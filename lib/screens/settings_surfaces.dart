part of 'settings_screen.dart';

/// Settings › Appearance › Surfaces: every part of the app, each on a page
/// of its own ([_SurfacePage]) — its colour, then its effects, for those
/// drawn by a painter of ours — and the cards' ink, edge and corners, each
/// on a slider shown as it moves and kept when let go, under a little
/// screen drawn with them — the page itself has no glass over it to judge
/// a blur by.
List<Widget> _surfaces(BuildContext context, SettingsProvider settings, S s) {
  final look = settings.shownLook;
  final base = settings.baseLook;
  final brightness = Theme.of(context).brightness;
  final p = AppTheme.of(context);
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
    stock: read(base),
    least: least,
    most: most,
    divisions: divisions,
    reads: reads ?? share,
    onTry: (v) => settings.tryLook(write(settings.shownLook, v)),
    onKeep: (v) => settings.update(look: write(settings.shownLook, v)),
  );
  SettingsRow row(Surface surface) => SettingsRow(
    icon: _surfaceIcons[surface],
    title: surface.label(s),
    value: [
      ?look.pipelineOf(surface)?.name,
      if (surface == Surface.subchatLines &&
          look.colourOf(surface, brightness) == null)
        s.fx('subchatProjectColour')
      else if (surface.coloured)
        ListStyle.idOf(look.colourIn(surface, p, brightness)),
      if (surface.effects) _effectsLine(s, look.effectsOf(surface)),
    ].join(' · '),
    trailing:
        surface.coloured &&
            (surface != Surface.subchatLines ||
                look.colourOf(surface, brightness) != null)
        ? _SurfaceSwatch(look.colourIn(surface, p, brightness))
        : null,
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => _SurfacePage(surface: surface)),
    ),
  );
  return [
    // Apart by where they are, so like stands with like: what is
    // everywhere, what pops up, what is touched, what is read, and the
    // colours alone.
    for (final group in SurfaceGroup.values)
      _Group(
        label: s.fx('group_${group.name}').toUpperCase(),
        children: [for (final surface in Surface.of(group)) row(surface)],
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
    ..._pipelines(context, settings, s),
    _Group(
      children: [
        SettingsRow(
          icon: Icons.restart_alt_rounded,
          title: _backTo(settings, s),
          onTap: look == look.resetTo(base)
              ? null
              : () => settings.update(look: look.resetTo(base)),
        ),
      ],
    ),
  ];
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
  return [
    _Group(
      label: s.fx('pipelines').toUpperCase(),
      footnote: s.fx('pipesHint'),
      children: [
        for (final pipeline in look.pipelines)
          SettingsRow(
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
          ),
        SettingsRow(
          icon: Icons.add_rounded,
          title: s.fx('pipeNew'),
          onTap: () async {
            final name = await _namePipeline(context);
            if (name == null || !context.mounted) return;
            final look = settings.shownLook;
            final pipeline = Pipeline(id: look.nextPipelineId, name: name);
            await settings.update(look: look.withPipeline(pipeline));
            if (context.mounted) _openPipeline(context, pipeline);
          },
        ),
      ],
    ),
  ];
}

const _pipelineIcon = Icons.account_tree_outlined;

void _openPipeline(BuildContext context, Pipeline pipeline) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => _PipelinePage(id: pipeline.id)));

/// Asks for a pipeline's name — a new one's, or with [name] a new name for
/// it — or null if put away. Names may repeat: a pipeline is held by its id.
Future<String?> _namePipeline(BuildContext context, {String? name}) {
  final s = S.of(context);
  return showAppSheet<String>(
    context,
    child: _PresetNameSheet(
      taken: const {},
      name: name,
      title: s.fx(name == null ? 'pipeNew' : 'pipeRename'),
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
  final _SurfacesPreview? preview;
  final List<Widget> children;

  const _AppearanceControls({
    required this.title,
    required this.preview,
    required this.children,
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
                  if (room >= _SurfacesPreview.totalHeight)
                    sample
                  else
                    SizedBox(
                      height: room,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SizedBox(width: box.maxWidth, child: sample),
                      ),
                    ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 24),
                    children: children,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );
}

/// A screen in small, drawn as the look stands, showing the parts a
/// surface is made of where they are in the app: the cards under the
/// head's glass, the bar and the plus at the foot, for the ground, the
/// head, the bar and the cards; the sidebar and the form beside a screen;
/// a sheet, a dialog and the dim behind them; a menu and a snack bar; the
/// fields; the chips; the pills and buttons; the bars that stand in for
/// the add field; Settings' rows and the day's panel; a month; a chat; the
/// words and lines; the signals. Each part drawn by its own surface, so
/// what is set is seen on them all as it changes. No ring picks one out
/// (asked off, 2026-12-02): the parts of the one being set are what the
/// example is of. With no [surface], the whole: the head, the cards, the
/// bar and the plus.
class _SurfacesPreview extends StatelessWidget {
  final Surface? surface;
  final Pipeline? unusedPipeline;

  const _SurfacesPreview({this.surface, this.unusedPipeline});

  static const _open = Color(0xFF7B61E8);
  static const _done = Color(0xFF35A06A);
  static const _work = Color(0xFFE0A33A);
  static const _height = 168.0;
  static const totalHeight = _height + 16;

  Look? get _sampleLook => switch (unusedPipeline) {
    final pipeline? =>
      Look.defaults.withPipeline(pipeline).using(Surface.bar, pipeline),
    null => null,
  };

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return ListenableBuilder(
      listenable: settings.tried,
      builder: (context, _) {
        final theme = Theme.of(context);
        // The palette as the look being tried has it, so a colour is seen
        // here before it reaches the app.
        final p = AppTheme.paletteFor(theme.brightness, settings.shownLook);
        return Theme(
          data: theme.copyWith(
            extensions: [
              for (final e in theme.extensions.values)
                if (e is! AppPalette) e,
              p,
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  height: _height,
                  child: Builder(builder: (context) => _screen(context, p)),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _screen(BuildContext context, AppPalette p) => switch (surface) {
    Surface.sidebar => _sidebar(context, p),
    Surface.popups || Surface.dim => _popups(context, p),
    Surface.menus => _menus(context, p),
    Surface.field => _fields(context, p),
    Surface.chips => _chips(context, p),
    Surface.islands => _islands(context, p),
    Surface.pills => _pills(context, p),
    Surface.actionBars => _actionBars(context, p),
    Surface.messageBar || Surface.sendButton => _messageBar(context, p),
    Surface.usageLimit => _usageLimit(context, p),
    Surface.galleryPlaceholders => _galleryPlaceholder(context),
    Surface.panel => _panel(context, p),
    Surface.calendar => _calendar(context, p),
    Surface.bubble || Surface.chatCards => _chat(context, p),
    Surface.text ||
    Surface.muted ||
    Surface.faint ||
    Surface.lines => _words(context, p),
    Surface.signals => _signals(context, p),
    _ => _schedule(context, p),
  };

  Widget _galleryPlaceholder(BuildContext context) {
    final fill = gallerySheetColourOf(context);
    final colour = GalleryPlaceholder.colourOver(
      context,
      fill,
      look: context.watch<SettingsProvider>().shownLook,
    );
    return ColoredBox(
      color: fill,
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox.square(
            dimension: 110,
            child: GalleryPlaceholder(colour),
          ),
        ),
      ),
    );
  }

  Widget _ground(Widget child) {
    final target = unusedPipeline != null ? Surface.bar : surface;
    final look = _sampleLook ?? Look.current;
    // A flat backdrop gives the blur and bend nothing to show in a sample.
    final detail =
        target != null &&
        target != Surface.ground &&
        look.glassOf(target) &&
        Effects.liquidGlass(look.effectsOf(target));
    return SurfaceBox(
      child: detail
          ? DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0x007B61E8),
                    Color(0x407B61E8),
                    Color(0x407B61E8),
                    Color(0x4035A06A),
                    Color(0x4035A06A),
                    Color(0x0035A06A),
                  ],
                  stops: [0.20, 0.32, 0.42, 0.52, 0.58, 0.70],
                ),
              ),
              child: child,
            )
          : child,
    );
  }

  /// [child] on [on], cut to [radius], with what the place it stands for
  /// was built with.
  Widget _on(
    Surface on,
    Widget child, {
    double radius = 0,
    BorderRadius? corners,
    bool oval = false,
    Color? colour,
    List<Effect>? effects,
    BorderSide? rim,
  }) => SurfaceBox(
    surface: on,
    radius: corners ?? BorderRadius.circular(radius),
    oval: oval,
    colour: colour,
    effects: effects,
    previewLook: on == Surface.bar ? _sampleLook : null,
    rim: rim,
    child: child,
  );

  /// A word in [role]'s colour; on the words' page, the other roles put
  /// back so the one being set stands out.
  Text _word(
    AppPalette p,
    String words,
    Surface role, {
    double size = 14,
    FontWeight weight = FontWeight.w500,
    TextDecoration? decoration,
    Color? colour,
  }) {
    final shade = colour ?? Tweaks.stockOf(p, role.palette!);
    final wordsPage =
        surface == Surface.text ||
        surface == Surface.muted ||
        surface == Surface.faint ||
        surface == Surface.lines;
    final back = wordsPage && surface != role;
    return Text(
      words,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: back ? shade.withValues(alpha: shade.a * 0.3) : shade,
        fontSize: size,
        fontWeight: weight,
        decoration: decoration,
      ),
    );
  }

  Widget _card(
    BuildContext context,
    AppPalette p,
    String title,
    Color colour, {
    bool done = false,
    EdgeInsets margin = const EdgeInsets.fromLTRB(14, 0, 14, 8),
  }) => Padding(
    padding: margin,
    child: CardGlass(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        decoration: CardPane(
          ink: colour.withValues(
            alpha: done
                ? TaskCard.doneInkOf(TaskCard.doneInk)
                : TaskCard.inkOf(TaskCard.ink),
          ),
        ),
        foregroundDecoration: BoxDecoration(
          border: Border.all(
            color: TaskCard.rimOf(colour, faded: done),
            width: 1.5,
          ),
          borderRadius: BorderRadius.circular(TaskCard.radius),
        ),
        child: _word(
          p,
          title,
          done ? Surface.muted : Surface.text,
          size: 15,
          decoration: done ? TextDecoration.lineThrough : null,
        ),
      ),
    ),
  );

  List<Widget> _cards(BuildContext context, AppPalette p) {
    final s = S.of(context);
    return [
      _card(context, p, s.lookSampleTask, _open),
      _card(context, p, s.lookSampleNext, AppTheme.accentOf(context).color),
      _card(context, p, s.lookSampleDone, _done, done: true),
    ];
  }

  /// The cards from [top] down, on the ground.
  Widget _underCards(BuildContext context, AppPalette p, {double top = 12}) =>
      Stack(
        children: [
          Positioned.fill(child: _ground(const SizedBox.expand())),
          Positioned(
            left: 0,
            right: 0,
            top: top,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _cards(context, p),
            ),
          ),
        ],
      );

  /// Cards on the ground under the glasses: the head's across the top, and
  /// the bar and the plus at the foot.
  Widget _schedule(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final look = context.read<SettingsProvider>().shownLook;
    const head = 46.0;
    final rim = BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth);
    final bar = BarRoom.tint(p);
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p, top: head - 26)),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: head,
          child: _on(
            Surface.head,
            colour: p.bg.withValues(alpha: GlassTop.fill),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _word(
                  p,
                  s.schedule,
                  Surface.text,
                  size: 20,
                  weight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 18,
          right: 86,
          bottom: 13,
          height: 52,
          child: _on(
            Surface.bar,
            radius: 26,
            colour: bar,
            rim: rim,
            // The first tab picked, on its pill, as the bar draws it.
            Padding(
              padding: const EdgeInsets.all(1 + BarRoom.rimWidth),
              child: Row(
                children: [
                  for (final (i, item) in [
                    tasksItem,
                    for (final screen in standaloneTabs)
                      screenItems[screen.index],
                    screenItems.last,
                  ].indexed)
                    Expanded(
                      child: i == 0
                          ? _on(
                              Surface.selection,
                              radius: 26,
                              Center(
                                child: NavigationIcon(
                                  item: item,
                                  selected: true,
                                  previewLook: look,
                                ),
                              ),
                            )
                          : Center(
                              child: NavigationIcon(
                                item: item,
                                selected: false,
                                previewLook: look,
                              ),
                            ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 21,
          bottom: 13,
          width: 52,
          height: 52,
          child: _on(
            Surface.bar,
            oval: true,
            radius: 26,
            colour: bar,
            rim: rim,
            Icon(Icons.add_rounded, color: p.text, size: 26),
          ),
        ),
      ],
    );
  }

  /// The desktop's menu down the side, cards on the ground, and the task
  /// form's panel on the other side.
  Widget _sidebar(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget item(IconData icon, String name, {bool on = false}) => Container(
      height: 30,
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: on
          ? BoxDecoration(
              color: p.panelHi,
              borderRadius: BorderRadius.circular(8),
            )
          : null,
      child: Row(
        children: [
          Icon(icon, size: 16, color: on ? p.text : p.muted),
          const SizedBox(width: 8),
          Expanded(
            child: _word(
              p,
              name,
              on ? Surface.text : Surface.muted,
              size: 12.5,
            ),
          ),
        ],
      ),
    );
    final edge = BorderSide(color: p.border);
    return _ground(
      Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 112,
            decoration: BoxDecoration(border: Border(right: edge)),
            child: _on(
              Surface.sidebar,
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  children: [
                    item(Icons.check_circle_outline_rounded, s.tasks, on: true),
                    item(Icons.calendar_month_outlined, s.calendar),
                    item(Icons.smart_toy_outlined, s.agents),
                    item(Icons.settings_outlined, s.settings),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final card in _cards(context, p).take(2)) card],
              ),
            ),
          ),
          Container(
            width: 104,
            decoration: BoxDecoration(border: Border(left: edge)),
            child: _on(
              Surface.sidebar,
              colour:
                  Look.current.colourSet(
                    Surface.sidebar,
                    Theme.of(context).brightness,
                  )
                  ? null
                  : p.bg,
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 12, 10, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _word(
                      p,
                      s.lookSampleNext,
                      Surface.text,
                      size: 13,
                      weight: FontWeight.w600,
                    ),
                    const SizedBox(height: 10),
                    for (final (icon, words) in [
                      (Icons.event_outlined, s.today),
                      (Icons.schedule_rounded, '09:00'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Icon(icon, size: 15, color: p.muted),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _word(p, words, Surface.muted, size: 12),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A sheet risen from the foot and a dialog over the cards, the dim
  /// between.
  Widget _popups(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget action(String words, {Color? colour}) => Padding(
      padding: const EdgeInsets.only(left: 12),
      child: _word(
        p,
        words,
        Surface.text,
        size: 13,
        weight: FontWeight.w600,
        colour: colour,
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p)),
        Positioned.fill(
          child: _on(
            Surface.dim,
            colour: Colors.black.withValues(alpha: 0.5),
            const SizedBox.expand(),
          ),
        ),
        // A dialog, built in the panel's grey.
        Positioned(
          right: 14,
          top: 12,
          width: 190,
          child: _on(
            Surface.popups,
            radius: 14,
            colour: p.panel,
            effects: const [],
            rim: BorderSide(color: p.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _word(
                    p,
                    '${s.delete}?',
                    Surface.text,
                    size: 14,
                    weight: FontWeight.w700,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Flexible(child: action(s.cancel)),
                      Flexible(
                        child: action(s.delete, colour: AppColors.danger),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 74,
          child: _on(
            Surface.popups,
            corners: const BorderRadius.vertical(top: Radius.circular(18)),
            Column(
              children: [
                Container(
                  width: 34,
                  height: 4,
                  margin: const EdgeInsets.only(top: 8, bottom: 10),
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Expanded(
                        child: _word(
                          p,
                          s.lookSampleTask,
                          Surface.text,
                          size: 15,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Flexible(child: action(s.cancel)),
                      Flexible(child: action(s.save)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// A card's menu open over the cards, and a snack bar at the foot.
  Widget _menus(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final accent = AppTheme.accentOf(context).color;
    Widget item(IconData icon, String name, {bool danger = false}) => SizedBox(
      height: 28,
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(icon, size: 16, color: danger ? AppColors.danger : p.muted),
          const SizedBox(width: 10),
          _word(
            p,
            name,
            Surface.text,
            size: 13.5,
            weight: FontWeight.w400,
            colour: danger ? AppColors.danger : null,
          ),
          const SizedBox(width: 14),
        ],
      ),
    );
    final shadow = [
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.35),
        blurRadius: 14,
        offset: const Offset(0, 4),
      ),
    ];
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p)),
        Positioned(
          right: 22,
          top: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              boxShadow: shadow,
            ),
            child: _on(
              Surface.menus,
              radius: 12,
              rim: BorderSide(color: p.border),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    item(Icons.event_outlined, s.moveToDay),
                    item(Icons.check_rounded, s.markDone),
                    item(Icons.delete_outline_rounded, s.delete, danger: true),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 10,
          right: 10,
          bottom: 8,
          height: 38,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              boxShadow: shadow,
            ),
            child: _on(
              Surface.menus,
              radius: 10,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: _word(
                        p,
                        s.lookSampleDone,
                        Surface.text,
                        size: 13.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                    _word(
                      p,
                      s.undo,
                      Surface.text,
                      size: 13.5,
                      weight: FontWeight.w600,
                      colour: accent,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The group and project islands floating over cards.
  Widget _islands(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget track(List<(String, Color?)> tabs) => Island(
      onGround: true,
      child: IslandRow(
        children: [
          for (final (i, (name, dot)) in tabs.indexed)
            IslandTab(label: name, color: dot, selected: i == 0, onTap: () {}),
        ],
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p, top: 58)),
        Positioned(
          left: 0,
          right: 0,
          top: 8,
          child: track([
            (s.allGroups, null),
            (s.tasks, _open),
            (s.calendar, _work),
          ]),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 10,
          child: track([(s.allProjects, null), ('Caldo', _work)]),
        ),
      ],
    );
  }

  /// A text field over the cards, the add field, and the chat's field
  /// frosted over them, as each was built.
  Widget _fields(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget words(String text, {IconData? icon, IconData? end}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 17, color: p.muted),
            const SizedBox(width: 8),
          ],
          Expanded(child: _word(p, text, Surface.muted, size: 14)),
          if (end != null) Icon(end, size: 18, color: p.muted),
        ],
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p, top: 54)),
        Positioned(
          left: 14,
          right: 14,
          top: 10,
          height: 36,
          child: _on(
            Surface.field,
            radius: 10,
            words(s.searchHint, icon: Icons.search_rounded),
          ),
        ),
        Positioned(
          left: 10,
          bottom: 10,
          width: 150,
          height: 44,
          child: _on(
            Surface.field,
            radius: 22,
            words(s.addTask, end: Icons.arrow_upward_rounded),
          ),
        ),
        Positioned(
          left: 168,
          right: 10,
          bottom: 10,
          height: 44,
          child: _on(
            Surface.field,
            radius: 22,
            colour: p.field.withValues(alpha: 0.72),
            effects: [
              Effect(EffectKind.blur, const {'radius': 12.0}),
            ],
            rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
            words(s.lookSampleNext, end: Icons.send_rounded),
          ),
        ),
      ],
    );
  }

  /// The group chips, a message's files waiting to go, and what is to be
  /// sent later.
  Widget _chips(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget chip(String? name, {Color? dot, bool on = false}) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: SizedBox(
        height: 28,
        child: on
            ? _on(Surface.chips, radius: 14, _chipWords(p, name, dot, on))
            : DecoratedBox(
                decoration: ShapeDecoration(
                  shape: StadiumBorder(side: BorderSide(color: p.border)),
                ),
                child: _chipWords(p, name, dot, on),
              ),
      ),
    );
    Widget file(IconData icon, String name) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: SizedBox(
        height: 34,
        child: _on(
          Surface.chips,
          radius: 10,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: p.muted),
                const SizedBox(width: 6),
                _word(p, name, Surface.text, size: 12.5),
                const SizedBox(width: 6),
                Icon(Icons.close_rounded, size: 14, color: p.faint),
              ],
            ),
          ),
        ),
      ),
    );
    return _ground(
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: Row(
                children: [
                  chip(s.allGroups, on: true),
                  chip(s.tasks, dot: _open),
                  chip(s.calendar, dot: _work),
                  chip(null),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: Row(
                children: [
                  file(Icons.image_outlined, 'plants.jpg'),
                  file(Icons.description_outlined, 'notes.md'),
                ],
              ),
            ),
            const Spacer(),
            SizedBox(
              height: 40,
              child: _on(
                Surface.chips,
                radius: 12,
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.schedule_send_outlined,
                        size: 17,
                        color: p.muted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: _word(p, s.lookSampleTask, Surface.text)),
                      _word(p, '18:00', Surface.muted, size: 12.5),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chipWords(AppPalette p, String? name, Color? dot, bool on) => Padding(
    padding: EdgeInsets.symmetric(horizontal: name == null ? 7 : 12),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot != null) ...[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
        ],
        name == null
            ? Icon(Icons.add, size: 16, color: p.muted)
            : _word(p, name, on ? Surface.text : Surface.muted, size: 13),
      ],
    ),
  );

  /// The pills and buttons, each in the grey it was built in: Today, a
  /// count, a button, a chat's day and its way down, the views'
  /// switch and the projects' tabs.
  Widget _pills(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final rim = BorderSide(color: p.border);
    Widget pill(
      Widget child, {
      Color? colour,
      double height = 30,
      bool round = false,
      BorderSide? edge,
    }) => SizedBox(
      height: height,
      width: round ? height : null,
      child: _on(
        Surface.pills,
        radius: height / 2,
        oval: round,
        colour: colour,
        rim: edge,
        round
            ? Center(child: child)
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(widthFactor: 1, child: child),
              ),
      ),
    );
    Widget icon(IconData icon) => Icon(icon, size: 17, color: p.text);
    return _ground(
      Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            pill(_word(p, s.today, Surface.text, size: 13), edge: rim),
            pill(
              _word(p, '2', Surface.text, size: 13),
              round: true,
              height: 26,
              edge: rim,
            ),
            pill(
              _word(
                p,
                s.save,
                Surface.text,
                size: 13,
                weight: FontWeight.w600,
                colour: p.bg,
              ),
              colour: p.text,
              height: 34,
            ),
            pill(
              _word(p, s.today, Surface.muted, size: 12),
              colour: p.panelHi,
              height: 24,
            ),
            pill(
              icon(Icons.arrow_downward_rounded),
              colour: p.panelHi,
              round: true,
              height: 34,
              edge: rim,
            ),
            pill(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _word(p, s.dayAsList, Surface.text, size: 12.5),
                  const SizedBox(width: 14),
                  _word(p, s.dayAsHours, Surface.muted, size: 12.5),
                ],
              ),
              colour: p.field,
            ),
            pill(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _word(p, s.allGroups, Surface.text, size: 12.5),
                  const SizedBox(width: 14),
                  _word(p, 'Caldo', Surface.muted, size: 12.5),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The bars that stand in for the add field: Undo, what is picked out,
  /// a card being put off, and a message being edited.
  Widget _actionBars(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final accent = AppTheme.accentOf(context).color;
    Widget bar(Widget child, {double radius = 22}) => SizedBox(
      height: 32,
      child: _on(
        Surface.actionBars,
        radius: radius,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: child,
        ),
      ),
    );
    return _ground(
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            bar(
              Row(
                children: [
                  Expanded(
                    child: _word(p, s.lookSampleDone, Surface.text, size: 13),
                  ),
                  _word(
                    p,
                    s.undo,
                    Surface.text,
                    size: 13,
                    weight: FontWeight.w600,
                    colour: accent,
                  ),
                ],
              ),
            ),
            bar(
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  for (final icon in [
                    Icons.event_outlined,
                    Icons.folder_outlined,
                    Icons.check_rounded,
                    Icons.smart_toy_outlined,
                  ])
                    Icon(icon, size: 18, color: p.text),
                  Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: AppColors.danger,
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 36,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: _on(
                      Surface.actionBars,
                      radius: TaskCard.radius,
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          _word(p, s.today, Surface.text, size: 12.5),
                          const SizedBox(width: 14),
                          Icon(Icons.event_outlined, size: 17, color: p.text),
                          const SizedBox(width: 14),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    right: 130,
                    child: _card(
                      context,
                      p,
                      s.lookSampleTask,
                      _open,
                      margin: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ),
            bar(
              radius: 12,
              Row(
                children: [
                  Icon(Icons.edit_outlined, size: 16, color: p.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _word(p, s.lookSampleNext, Surface.muted, size: 13),
                  ),
                  Icon(Icons.close_rounded, size: 16, color: p.muted),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A group of settings' rows on the panel.
  Widget _group(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget row(IconData icon, String title, String value) => SizedBox(
      height: 36,
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(icon, size: 18, color: p.muted),
          const SizedBox(width: 12),
          Expanded(child: _word(p, title, Surface.text)),
          const SizedBox(width: 8),
          Flexible(child: _word(p, value, Surface.muted, size: 12.5)),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 18, color: p.faint),
          const SizedBox(width: 6),
        ],
      ),
    );
    return _on(
      Surface.panel,
      radius: 12,
      colour: p.panel,
      Column(
        children: [
          row(Icons.calendar_month_outlined, s.calendar, s.today),
          row(Icons.check_circle_outline_rounded, s.tasks, s.allGroups),
          row(Icons.smart_toy_outlined, s.agents, s.lookSampleNext),
        ],
      ),
    );
  }

  /// Settings' rows, and a day's panel with a card on it.
  Widget _panel(BuildContext context, AppPalette p) => _ground(
    Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 3, child: _group(context, p)),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: SizedBox(
              height: 144,
              child: _on(
                Surface.panel,
                radius: 12,
                colour: p.panel,
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 10, bottom: 8),
                        child: _word(
                          p,
                          S.of(context).today,
                          Surface.text,
                          size: 13,
                          weight: FontWeight.w700,
                        ),
                      ),
                      _card(
                        context,
                        p,
                        S.of(context).lookSampleTask,
                        _open,
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  /// A month's weeks on the calendar's own ground, and the day's cards on
  /// the panel under it.
  Widget _calendar(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final accent = AppTheme.accentOf(context).color;
    const today = 18;
    // Lines under a day, as the month draws its tasks.
    const lines = {
      17: [_open],
      18: [_open, _work],
      20: [_done],
      24: [_work],
      27: [_open, _done],
    };
    Widget day(int n, int column) {
      final weekend = column == 6;
      final number = Text(
        '$n',
        style: TextStyle(
          color: n == today
              ? p.bg
              : weekend
              ? AppColors.weekend
              : p.text,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      );
      return Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            n == today
                ? Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: p.text,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: number,
                  )
                : number,
            const SizedBox(height: 3),
            for (final colour in lines[n] ?? const <Color>[])
              Container(
                width: 22,
                height: 2.5,
                margin: const EdgeInsets.only(bottom: 2),
                decoration: BoxDecoration(
                  color: colour,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
          ],
        ),
      );
    }

    return _ground(
      Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _on(
              Surface.calendar,
              radius: 10,
              colour: p.calendar,
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
                child: Column(
                  children: [
                    _word(
                      p,
                      Dates.monthTitle(DateTime.now()),
                      Surface.text,
                      size: 13,
                      weight: FontWeight.w700,
                    ),
                    const SizedBox(height: 6),
                    for (final week in [16, 23])
                      SizedBox(
                        height: 30,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var i = 0; i < 7; i++) day(week + i, i),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: _on(
                Surface.panel,
                radius: 12,
                colour: p.panel,
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _card(
                    context,
                    p,
                    s.lookSampleTask,
                    accent,
                    margin: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A chat: the user's own message, and what an agent shows beside its
  /// words — a tool at work, and a block of code.
  Widget _chat(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final rim = BorderSide(color: p.border);
    return _ground(
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: _on(
                Surface.bubble,
                radius: 18,
                colour: p.panelHi,
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
                  child: _word(p, s.lookSampleTask, Surface.text),
                ),
              ),
            ),
            const SizedBox(height: 8),
            _on(
              Surface.chatCards,
              radius: 12,
              colour: p.panel,
              rim: rim,
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Icon(Icons.terminal_rounded, size: 16, color: p.muted),
                    const SizedBox(width: 8),
                    _word(p, 'Read', Surface.text, size: 13),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _word(
                        p,
                        'lib/main.dart',
                        Surface.muted,
                        size: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _on(
                Surface.chatCards,
                radius: 10,
                colour: p.panel,
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(
                    "final words = 'Water the plants';\nprint(words);",
                    style: TextStyle(
                      color: p.text,
                      fontFamily: 'monospace',
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The words in their three shades, with a rule below for Lines.
  Widget _words(BuildContext context, AppPalette p) {
    final s = S.of(context);
    return _ground(
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _group(context, p),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
              child: _word(p, s.searchHint, Surface.faint, size: 12),
            ),
            if (surface == Surface.lines)
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                color: p.border,
              ),
          ],
        ),
      ),
    );
  }

  /// Each signal where it is seen: Overdue over a card, a Sunday, a
  /// holiday's card, In progress, the priorities' flags, a limit and
  /// Delete.
  Widget _signals(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget label(String words, Color colour) => _word(
      p,
      words,
      Surface.text,
      size: 13,
      weight: FontWeight.w700,
      colour: colour,
    );
    return _ground(
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                label(s.overdue, AppColors.overdue),
                const Spacer(),
                for (final (n, colour) in [
                  ('17', p.text),
                  ('18', p.text),
                  ('19', AppColors.weekend),
                ])
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: label(n, colour),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
              decoration: TaskCard.paneOf(AppColors.holiday),
              foregroundDecoration: TaskCard.rimDecoration(AppColors.holiday),
              child: _word(p, s.lookSampleDone, Surface.text),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const InProgressBadge(),
                const SizedBox(width: 12),
                for (final colour in [
                  AppColors.priorityHigh,
                  AppColors.priorityMedium,
                  AppColors.priorityLow,
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(Icons.flag, size: 16, color: colour),
                  ),
              ],
            ),
            const Spacer(),
            Row(
              children: [
                Icon(
                  Icons.hourglass_bottom_rounded,
                  size: 16,
                  color: AppColors.limit,
                ),
                const SizedBox(width: 6),
                label(s.fx('signal_limit'), AppColors.limit),
                const Spacer(),
                label(s.delete, AppColors.danger),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The message bar with empty and ready Send buttons. The button page
  /// also shows Start and Stop, which share the same surface.
  Widget _messageBar(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget button(IconData icon, {bool written = false}) => SizedBox.square(
      dimension: 40,
      child: ChatSendSurface(
        ready: written,
        quiet: !written && icon == Icons.arrow_upward_rounded,
        child: Icon(icon, size: 20),
      ),
    );
    Widget field(String text, Surface role, Widget end) => SizedBox(
      height: 48,
      child: _on(
        Surface.messageBar,
        radius: 24,
        rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Row(
            children: [
              Expanded(child: _word(p, text, role, size: 14)),
              Icon(Icons.attach_file_rounded, color: p.muted, size: 20),
              const SizedBox(width: 8),
              end,
            ],
          ),
        ),
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p)),
        Positioned(
          left: 10,
          right: 10,
          bottom: 10,
          child: Column(
            children: [
              if (surface == Surface.sendButton) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    button(Icons.play_arrow_rounded),
                    const SizedBox(width: 8),
                    button(Icons.stop_rounded),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              field(
                s.lookSampleNext,
                Surface.text,
                button(Icons.arrow_upward_rounded, written: true),
              ),
              const SizedBox(height: 6),
              field(
                s.chatMessage,
                Surface.muted,
                button(Icons.arrow_upward_rounded),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _usageLimit(BuildContext context, AppPalette p) {
    final s = S.of(context);
    final reset = MaterialLocalizations.of(context).formatTimeOfDay(
      const TimeOfDay(hour: 14, minute: 11),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p)),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: _on(
            Surface.usageLimit,
            radius: 14,
            rim: BorderSide(color: p.border),
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.timelapse_rounded,
                        size: 18,
                        color: AppColors.limit,
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _word(p, s.chatLimitTitle, Surface.text),
                            const SizedBox(height: 2),
                            _word(
                              p,
                              s.usageResets(reset),
                              Surface.muted,
                              size: 12.5,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 1, color: p.border),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: _word(p, s.chatCarryOnReset, Surface.text),
                      ),
                      Switch(
                        value: false,
                        onChanged: (_) {},
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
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
  Surface.pills: Icons.smart_button_outlined,
  Surface.actionBars: Icons.undo_rounded,
  Surface.messageBar: Icons.chat_bubble_outline_rounded,
  Surface.sendButton: Icons.arrow_circle_up_rounded,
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
        surface.group == SurfaceGroup.chat || surface == Surface.pills;
    return ListenableBuilder(
      // A look being tried is drawn here alone (`tryLook`).
      listenable: settings.tried,
      builder: (context, _) => AppScaffold(
        body: SafeArea(
          child: _AppearanceControls(
            title: surface.label(S.of(context)),
            preview: surface == Surface.subchatLines
                ? null
                : _SurfacesPreview(surface: surface),
            children: [
              if (surface == Surface.selectedTabIcons)
                _tabIconStyle(context, settings),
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
            value: pipeline?.name ?? s.fx('pipeOwn'),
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
                  Option(0, s.fx('pipeOwn'), icon: _surfaceIcons[surface]),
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
                look: now.using(
                  surface,
                  now.pipelines.where((p) => p.id == picked).firstOrNull,
                ),
              );
            },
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
                  ),
                );
              },
            ),
        ],
      ),
    ];
  }

  /// Its colour: picked, at an opacity, and back to as built —
  /// or, on a pipeline with a base, back to its own. Set for the theme in
  /// force, as the palette has one of each.
  List<Widget> _colour(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    final look = settings.shownLook;
    final pipeline = look.pipelineOf(surface);
    final colour = look.colourIn(surface, p, brightness);
    final stock = look.stockIn(surface, p, brightness);
    final base = settings.baseLook;
    final projectDefault = surface == Surface.subchatLines;
    String label(Look from, Color drawn) =>
        projectDefault && from.colourOf(surface, brightness) == null
        ? s.fx('subchatProjectColour')
        : ListStyle.idOf(drawn);
    // Where the way back goes: the preset's colour, else as built.
    final back = base.colourOf(surface, brightness) ?? stock;
    final set = !look.colourAs(base, surface, brightness);
    Look lookWith(Color c) => settings.shownLook.withColour(
      surface,
      brightness,
      // Pipelines keep the chosen base. Connectors keep even a colour
      // matching the picker default, as null follows the project.
      !projectDefault && pipeline == null && c.toARGB32() == stock.toARGB32()
          ? null
          : c,
    );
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
                sample: surface.label(s),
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
              surface == Surface.galleryPlaceholders)
            _LookSlider(
              icon: Icons.opacity_rounded,
              title: s.fx('p_opacity'),
              value: colour.a,
              stock: back.a,
              most: 1,
              divisions: 100,
              reads: (v) => '${(v * 100).round()}%',
              onTry: (v) =>
                  settings.tryLook(lookWith(colour.withValues(alpha: v))),
              onKeep: (v) =>
                  settings.update(look: lookWith(colour.withValues(alpha: v))),
            ),
          if (pipeline == null)
            SettingsRow(
              icon: Icons.restart_alt_rounded,
              title: _backTo(settings, s),
              value: label(base, back),
              onTap: set
                  ? () => settings.update(
                      look: settings.shownLook.withColourOf(
                        base,
                        surface,
                        brightness,
                      ),
                    )
                  : null,
            )
          else
            SettingsRow(
              icon: Icons.restart_alt_rounded,
              title: s.fx('pipeOwnColour'),
              onTap: pipeline.baseOf(brightness) == null
                  ? null
                  : () => settings.update(
                      look: settings.shownLook.withColour(
                        surface,
                        brightness,
                        null,
                      ),
                    ),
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
                  sample: signal.label(s),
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
    final onPipeline = look.pipelineOf(surface) != null;
    final glass = look.glassOf(surface);
    final base = settings.baseLook;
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
            onTry: (list) => settings.tryLook(lookWith(list)),
            onKeep: (list) => settings.update(look: lookWith(list)),
          ),
        ],
      ),
      // On a pipeline there is nothing of its own to go back to, and the
      // rest are put on it from the pipeline's page.
      if (!onPipeline)
        _Group(
          children: [
            // One without a blur has its effects drawn over its own
            // painting, not over what is under: copied there, they
            // would change what it is.
            if (glass)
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
              value: _effectsLine(s, base.effectsOf(surface)),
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
      listenable: settings.tried,
      builder: (context, _) {
        final s = S.of(context);
        final look = settings.shownLook;
        final pipeline = look.pipelines.where((p) => p.id == id).firstOrNull;
        // Deleted, while the page goes.
        if (pipeline == null) return const AppScaffold(body: SizedBox());
        final users = look.usersOf(pipeline);
        void tryIt(Pipeline p) =>
            settings.tryLook(settings.shownLook.withPipeline(p));
        void keep(Pipeline p) =>
            settings.update(look: settings.shownLook.withPipeline(p));
        return AppScaffold(
          body: SafeArea(
            child: _AppearanceControls(
              title: pipeline.name,
              preview: _SurfacesPreview(
                surface: users.firstOrNull,
                unusedPipeline: users.isEmpty ? pipeline : null,
              ),
              children: [
                _Group(
                  children: [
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
                  ],
                ),
                ..._colour(context, pipeline, tryIt, keep),
                _Group(
                  label: s.fx('effects').toUpperCase(),
                  footnote: [
                    s.fx('pipeOrder'),
                    if (!Effects.shaders) s.fx('notHere'),
                  ].join(' '),
                  children: [
                    _EffectRun(
                      effects: pipeline.effects,
                      onTry: (list) => tryIt(pipeline.copyWith(effects: list)),
                      onKeep: (list) => keep(pipeline.copyWith(effects: list)),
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

  /// Its base colour for the theme in force, or none, and the opacity it
  /// is laid at, or each surface's own.
  List<Widget> _colour(
    BuildContext context,
    Pipeline pipeline,
    ValueChanged<Pipeline> tryIt,
    ValueChanged<Pipeline> keep,
  ) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    final base = pipeline.baseOf(brightness);
    // Shown, while each surface keeps its own, where the head's colour is
    // laid as built. Any value picked is the pipeline's, 65% too.
    final fill = Surface.head.fill;
    Pipeline withOpacity(double? v) => pipeline.copyWith(opacity: () => v);
    return [
      _Group(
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
            title: s.fx('colour'),
            value: base == null ? s.fx('pipeOwnColour') : ListStyle.idOf(base),
            onTap: () async {
              final id = await showCustomColourSheet(
                context,
                start: base ?? p.panel,
                sample: pipeline.name,
              );
              final rgb = id == null
                  ? null
                  : int.tryParse(id.substring(1), radix: 16);
              if (rgb == null) return;
              keep(pipeline.withBase(brightness, Color(0xFF000000 | rgb)));
            },
          ),
          _LookSlider(
            icon: Icons.opacity_rounded,
            title: s.fx('p_opacity'),
            value: pipeline.opacity ?? fill,
            stock: fill,
            most: 1,
            divisions: 100,
            reads: (v) => '${(v * 100).round()}%',
            onTry: (v) => tryIt(withOpacity(v)),
            onKeep: (v) => keep(withOpacity(v)),
          ),
          SettingsRow(
            icon: Icons.restart_alt_rounded,
            title: s.fx('pipeOwnOpacity'),
            onTap: pipeline.opacity == null
                ? null
                : () => keep(withOpacity(null)),
          ),
          SettingsRow(
            icon: Icons.restart_alt_rounded,
            title: s.fx('pipeOwnColour'),
            onTap: base == null
                ? null
                : () => keep(pipeline.withBase(brightness, null)),
          ),
        ],
      ),
    ];
  }
}

/// A run of effects, as Blur my Shell's pipelines are: drawn first to
/// last, each added from the list of them, dragged into its place, opened
/// for its settings or taken out — a surface's own, or a pipeline's.
class _EffectRun extends StatefulWidget {
  final List<Effect> effects;

  /// The run while a slider moves, and as kept.
  final ValueChanged<List<Effect>> onTry, onKeep;

  const _EffectRun({
    required this.effects,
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
          kind.drawn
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
  final bool open;
  final Key? firstControlKey;
  final VoidCallback onToggle;
  final ValueChanged<Effect> onTry, onKeep;
  final VoidCallback onRemove;

  const _EffectTile({
    super.key,
    required this.index,
    required this.effect,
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
                  color: kind.drawn ? p.muted : p.faint,
                ),
                title: '${index + 1}. ${kind.label(s)}',
                value: kind.drawn ? kind.hint(s) : s.fx('notDrawn'),
                warn: !kind.drawn,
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
          stock: (param.stock as num).toDouble(),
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
                  sample: title,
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
              stock: Color(param.stock as int).a,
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
/// ([onTry]), kept when let go ([onKeep]), with a way back to as built.
class _LookSlider extends StatelessWidget {
  final IconData icon;
  final String title;
  final double value, stock, least, most;
  final int? divisions;
  final String Function(double) reads;
  final ValueChanged<double> onTry;
  final ValueChanged<double> onKeep;

  const _LookSlider({
    required this.icon,
    required this.title,
    required this.value,
    required this.stock,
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
    final moved = value != stock;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(width: 24, child: Icon(icon, size: 21, color: p.muted)),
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
              Text(
                reads(value),
                style: TextStyle(
                  color: moved ? p.text : p.muted,
                  fontSize: 13,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              // Its room kept while there is nothing to undo, so the
              // reading does not jump.
              SizedBox(
                width: 44,
                height: 44,
                child: moved
                    ? IconButton(
                        icon: Icon(
                          Icons.undo_rounded,
                          size: 20,
                          color: p.muted,
                        ),
                        tooltip: S.of(context).lookReset,
                        onPressed: () => onKeep(stock),
                      )
                    : null,
              ),
            ],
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
