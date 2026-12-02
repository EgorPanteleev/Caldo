part of 'settings_screen.dart';

/// Settings › Appearance › Surfaces: every part of the app, each on a page
/// of its own ([_SurfacePage]) — its colour, then its effects, for those
/// drawn by a painter of ours — and the cards' ink, edge and corners, each
/// on a slider shown as it moves and kept when let go, under a little
/// screen drawn with them — the page itself has no glass over it to judge
/// a blur by.
List<Widget> _surfaces(BuildContext context, SettingsProvider settings, S s) {
  final look = settings.shownLook;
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
    stock: read(Look.defaults),
    least: least,
    most: most,
    divisions: divisions,
    reads: reads ?? share,
    onTry: (v) => settings.tryLook(write(settings.shownLook, v)),
    onKeep: (v) => settings.update(look: write(settings.shownLook, v)),
  );
  _Row row(Surface surface) => _Row(
    icon: _surfaceIcons[surface],
    title: surface.label(s),
    value: [
      ?look.pipelineOf(surface)?.name,
      if (surface.coloured)
        ListStyle.idOf(look.colourIn(surface, p, brightness)),
      if (surface.effects) _effectsLine(s, look.effectsOf(surface)),
    ].join(' · '),
    trailing: surface.coloured
        ? _SurfaceSwatch(look.colourIn(surface, p, brightness))
        : null,
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => _SurfacePage(surface: surface)),
    ),
  );
  return [
    const _SurfacesPreview(),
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
        row(Surface.cards),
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
        _Row(
          icon: Icons.restart_alt_rounded,
          title: s.lookReset,
          // The pipelines are kept: they are things made, not settings.
          onTap: look == look.reset
              ? null
              : () => settings.update(look: look.reset),
        ),
      ],
    ),
  ];
}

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
          _Row(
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
        _Row(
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

/// A screen in small, drawn as the look stands, with [surface] where it is
/// in the app: the cards passing under the head's glass for the ground, the
/// cards and the head; the bar, the plus or the message field at the foot
/// for those; a month over the day for the calendar; a group of rows for
/// the panels; the sidebar beside its screen; a menu and a snack bar for
/// the menus; the chips and the add field for the fields; the words and
/// the lines, the rest put back. The part a page is for is ringed where it
/// is one among others, so it stands apart from what is around it. With no [surface], the whole: the
/// head, the cards, the bar and the plus.
class _SurfacesPreview extends StatelessWidget {
  final Surface? surface;

  const _SurfacesPreview({this.surface});

  static const _open = Color(0xFF7B61E8);
  static const _done = Color(0xFF35A06A);
  static const _work = Color(0xFFE0A33A);
  static const _height = 168.0;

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
    Surface.calendar => _calendar(context, p),
    Surface.panel => _panel(context, p),
    Surface.sidebar => _sidebar(context, p),
    Surface.menus => _menus(context, p),
    Surface.field => _fields(context, p),
    Surface.text ||
    Surface.muted ||
    Surface.faint ||
    Surface.lines => _words(context, p),
    _ => _schedule(context, p),
  };

  /// The ring round the part a page is for, [gap] outside it.
  Widget _ring(
    BuildContext context,
    Widget child, {
    double radius = 12,
    bool oval = false,
    double gap = 3,
  }) => Container(
    padding: EdgeInsets.all(gap),
    decoration: BoxDecoration(
      shape: oval ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: oval ? null : BorderRadius.circular(radius + gap),
      // Neutral, as a selected day's outline is: the accent is the cards'
      // own colour here, and a ring in it reads as one more card.
      border: Border.all(
        color: AppTheme.of(context).text.withValues(alpha: 0.85),
        width: 1.5,
      ),
    ),
    child: child,
  );

  /// [surface]'s ring round [child] when [of] is it, else [child] alone.
  Widget _ringIf(
    BuildContext context,
    Surface of,
    Widget child, {
    double radius = 12,
    bool oval = false,
  }) =>
      surface == of ? _ring(context, child, radius: radius, oval: oval) : child;

  Widget _ground(AppPalette p, Widget child, {Surface on = Surface.ground}) =>
      SurfaceBox(
        colour: Tweaks.stockOf(p, on.palette!),
        surface: on,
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
  }) {
    final colour = Tweaks.stockOf(p, role.palette!);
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
        color: back ? colour.withValues(alpha: colour.a * 0.3) : colour,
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
  }) => Container(
    margin: margin,
    padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
    decoration: CardPane(
      ink: colour.withValues(
        alpha: done
            ? TaskCard.doneInkOf(TaskCard.doneInk)
            : TaskCard.inkOf(TaskCard.ink),
      ),
      frost: TaskCard.frostOf(done ? 0 : 1),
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
  );

  List<Widget> _cards(BuildContext context, AppPalette p) {
    final s = S.of(context);
    return [
      _card(context, p, s.lookSampleTask, _open),
      _card(context, p, s.lookSampleNext, AppTheme.accentOf(context).color),
      _card(context, p, s.lookSampleDone, _done, done: true),
    ];
  }

  /// The glass as it is in the app, its effects under its rim.
  Widget _glass({
    required Surface of,
    required BorderRadius radius,
    bool oval = false,
    required Color tint,
    BoxBorder? border,
    required Widget child,
  }) => SurfaceBox(
    surface: of,
    radius: radius,
    oval: oval,
    colour: tint,
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: oval ? null : radius,
        shape: oval ? BoxShape.circle : BoxShape.rectangle,
        border: border,
      ),
      child: child,
    ),
  );

  /// Cards on the ground under the glasses: the head's across the top, and
  /// the bar and the plus at the foot, or the message field alone.
  Widget _schedule(BuildContext context, AppPalette p) {
    final s = S.of(context);
    const head = 46.0;
    final rim = Border.all(color: BarRoom.rim(p), width: BarRoom.rimWidth);
    final bar = BarRoom.tint(p);
    final foot = switch (surface) {
      null || Surface.bar => true,
      _ => false,
    };
    final showHead =
        surface != Surface.bar &&
        surface != Surface.field;
    return Stack(
      children: [
        Positioned.fill(child: _ground(p, const SizedBox.expand())),
        // Under the glass's edge, so the effects have something to work
        // on.
        Positioned(
          left: 0,
          right: 0,
          top: showHead ? head - 26 : 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _cards(context, p),
          ),
        ),
        if (showHead)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: head,
            child: _glass(
              of: Surface.head,
              radius: BorderRadius.zero,
              tint: p.bg.withValues(alpha: GlassTop.fill),
              child: Padding(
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
        // Its ring inside it, as it runs to the screen's edges.
        if (surface == Surface.head)
          Positioned(
            left: 1,
            right: 1,
            top: 1,
            height: head - 2,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                border: Border.all(
                  color: p.text.withValues(alpha: 0.85),
                  width: 1.5,
                ),
              ),
            ),
          ),
        if (foot) ...[
          Positioned(
            left: 18,
            right: 86,
            bottom: 10,
            height: 58,
            child: Center(
              child: _ringIf(
                context,
                Surface.bar,
                radius: 26,
                SizedBox(
                  height: 52,
                  child: _glass(
                    of: Surface.bar,
                    radius: BorderRadius.circular(26),
                    tint: bar,
                    border: rim,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final icon in [
                          Icons.check_circle_outline_rounded,
                          Icons.calendar_month_outlined,
                          Icons.smart_toy_outlined,
                          Icons.settings_outlined,
                        ])
                          Icon(icon, color: p.text, size: 22),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: 10,
            width: 62,
            height: 62,
            child: Center(
              child: _ringIf(
                context,
                Surface.bar,
                oval: true,
                SizedBox.square(
                  dimension: 52,
                  child: _glass(
                    of: Surface.bar,
                    radius: BorderRadius.circular(26),
                    oval: true,
                    tint: bar,
                    border: rim,
                    child: Icon(Icons.add_rounded, color: p.text, size: 26),
                  ),
                ),
              ),
            ),
          ),
        ],
        if (surface == Surface.field)
          Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: _ring(
              context,
              radius: 25,
              SizedBox(
                height: 48,
                child: _glass(
                  of: Surface.field,
                  radius: BorderRadius.circular(24),
                  tint: p.field.withValues(alpha: 0.72),
                  border: rim,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _word(
                        p,
                        s.lookSampleTask,
                        Surface.muted,
                        size: 15,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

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
      p,
      Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ring(
              context,
              radius: 10,
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: _ground(
                  p,
                  on: Surface.calendar,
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
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _ground(
                  p,
                  on: Surface.panel,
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
            ),
          ],
        ),
      ),
    );
  }

  /// A group of settings' rows, raised on the panel over the ground.
  Widget _group(BuildContext context, AppPalette p, {bool ringed = false}) {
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
    final hairline = Divider(
      height: 1,
      thickness: 1,
      indent: 42,
      color: p.border,
    );
    final group = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: _ground(
        p,
        on: Surface.panel,
        Column(
          children: [
            row(Icons.calendar_month_outlined, s.calendar, s.today),
            hairline,
            row(Icons.check_circle_outline_rounded, s.tasks, s.allGroups),
            hairline,
            row(Icons.smart_toy_outlined, s.agents, s.lookSampleNext),
          ],
        ),
      ),
    );
    return ringed ? _ring(context, group) : group;
  }

  Widget _panel(BuildContext context, AppPalette p) => _ground(
    p,
    Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: _word(
              p,
              S.of(context).settings,
              Surface.text,
              size: 17,
              weight: FontWeight.w700,
            ),
          ),
          _group(context, p, ringed: true),
        ],
      ),
    ),
  );

  /// The desktop's menu down the side, beside cards on the ground.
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
    return _ground(
      p,
      Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(4),
            child: _ring(
              context,
              radius: 10,
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 118,
                  child: _ground(
                    p,
                    on: Surface.sidebar,
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        children: [
                          item(
                            Icons.check_circle_outline_rounded,
                            s.tasks,
                            on: true,
                          ),
                          item(Icons.calendar_month_outlined, s.calendar),
                          item(Icons.smart_toy_outlined, s.agents),
                          item(Icons.settings_outlined, s.settings),
                        ],
                      ),
                    ),
                  ),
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
        ],
      ),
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
          danger
              ? Text(
                  name,
                  style: TextStyle(color: AppColors.danger, fontSize: 13.5),
                )
              : _word(
                  p,
                  name,
                  Surface.text,
                  size: 13.5,
                  weight: FontWeight.w400,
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
        Positioned.fill(child: _ground(p, const SizedBox.expand())),
        Positioned(
          left: 0,
          right: 0,
          top: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _cards(context, p).take(2).toList(),
          ),
        ),
        Positioned(
          right: 22,
          top: 8,
          child: _ring(
            context,
            Container(
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                color: p.panelHi,
                borderRadius: BorderRadius.circular(12),
                boxShadow: shadow,
              ),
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
        Positioned(
          left: 10,
          right: 10,
          bottom: 8,
          child: _ring(
            context,
            radius: 10,
            Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: p.panelHi,
                borderRadius: BorderRadius.circular(10),
                boxShadow: shadow,
              ),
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
                  Text(
                    s.undo,
                    style: TextStyle(
                      color: accent,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The row of group chips over the cards, and the add field at the foot.
  Widget _fields(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget chip(String? name, {Color? dot, bool on = false}) => Container(
      height: 28,
      margin: const EdgeInsets.only(right: 6),
      padding: EdgeInsets.symmetric(horizontal: name == null ? 7 : 12),
      decoration: ShapeDecoration(
        color: on ? p.field : Colors.transparent,
        shape: StadiumBorder(
          side: on ? BorderSide.none : BorderSide(color: p.border),
        ),
      ),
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
    return _ground(
      p,
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Run on past the edge, as the app's row scrolls.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: Row(
                children: [
                  _ring(context, radius: 14, chip(s.allGroups, on: true)),
                  const SizedBox(width: 3),
                  chip(s.tasks, dot: _open),
                  chip(s.calendar, dot: _work),
                  chip(null),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _card(
              context,
              p,
              s.lookSampleTask,
              _open,
              margin: const EdgeInsets.symmetric(horizontal: 4),
            ),
            const Spacer(),
            _ring(
              context,
              radius: 22,
              Container(
                height: 44,
                padding: const EdgeInsets.only(left: 16, right: 6),
                decoration: BoxDecoration(
                  color: p.field,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _word(p, s.addTask, Surface.muted, size: 15),
                    ),
                    Icon(Icons.arrow_upward_rounded, size: 20, color: p.muted),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The words in their three shades and the lines between them: a group
  /// of rows, its footnote, and a card.
  Widget _words(BuildContext context, AppPalette p) {
    final s = S.of(context);
    return _ground(
      p,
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
}

const _surfaceIcons = {
  Surface.ground: Icons.texture_rounded,
  Surface.head: Icons.web_asset_rounded,
  Surface.bar: Icons.space_bar_rounded,
  Surface.sidebar: Icons.view_sidebar_outlined,
  Surface.popups: Icons.web_stories_outlined,
  Surface.menus: Icons.layers_outlined,
  Surface.dim: Icons.gradient_rounded,
  Surface.field: Icons.input_rounded,
  Surface.chips: Icons.label_outline_rounded,
  Surface.pills: Icons.smart_button_outlined,
  Surface.actionBars: Icons.undo_rounded,
  Surface.cards: Icons.view_agenda_outlined,
  Surface.panel: Icons.view_day_outlined,
  Surface.calendar: Icons.calendar_month_outlined,
  Surface.bubble: Icons.chat_bubble_outline_rounded,
  Surface.chatCards: Icons.build_circle_outlined,
  Surface.text: Icons.text_fields_rounded,
  Surface.muted: Icons.short_text_rounded,
  Surface.faint: Icons.notes_rounded,
  Surface.lines: Icons.horizontal_rule_rounded,
  Surface.signals: Icons.traffic_outlined,
};

const _effectIcons = {
  'noise': Icons.scatter_plot_outlined,
  'blur': Icons.blur_on_rounded,
  'palette': Icons.palette_outlined,
  'brightness': Icons.brightness_6_outlined,
  'grain': Icons.grain_rounded,
  'image': Icons.image_outlined,
  'glass': Icons.water_drop_outlined,
};

/// A glass's effects in a line, in the order they are drawn.
String _effectsLine(S s, List<Effect> effects) => effects.isEmpty
    ? s.fx('none')
    : effects.map((e) => e.kind.label(s)).join(' → ');

/// One surface: the pipeline it uses, if any, its colour for the theme in
/// force, picked and — for a glass, laid over what is under it — at an
/// opacity, then its effects, as Blur my Shell's pipelines are: a run
/// drawn first to last ([_EffectRun]). On a pipeline, the colour and the
/// effects set here are the pipeline's, for every surface using it. Shown
/// on the little screen above as they change, as the sliders are.
class _SurfacePage extends StatelessWidget {
  final Surface surface;

  const _SurfacePage({required this.surface});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return ListenableBuilder(
      // A look being tried is drawn here alone (`tryLook`).
      listenable: settings.tried,
      builder: (context, _) => AppScaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              ScreenHeader(title: surface.label(S.of(context)), showBack: true),
              _SurfacesPreview(surface: surface),
              if (surface.effects) ..._pipeline(context, settings),
              if (surface.coloured) ..._colour(context, settings),
              if (surface.effects) ..._glass(context, settings),
              if (surface.effects) ..._effects(context, settings),
            ],
          ),
        ),
      ),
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
          _Row(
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
            _Row(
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

  /// Its colour: picked, at an opacity for a glass, and back to as built —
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
    final set = look.colourOf(surface, brightness) != null;
    Look lookWith(Color c) => settings.shownLook.withColour(
      surface,
      brightness,
      // A pipeline's base is kept as picked: none would leave each
      // surface on it its own.
      pipeline == null && c.toARGB32() == stock.toARGB32() ? null : c,
    );
    return [
      _Group(
        label: s.fx('colour').toUpperCase(),
        footnote: s.fx(
          brightness == Brightness.dark ? 'colourDark' : 'colourLight',
        ),
        children: [
          _Row(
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
            value: ListStyle.idOf(colour),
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
          // A glass has what is under it to show through, and a solid
          // surface what it stands on: the dim is black at half.
          if (surface.effects)
            _LookSlider(
              icon: Icons.opacity_rounded,
              title: s.fx('p_opacity'),
              value: colour.a,
              stock: stock.a,
              most: 1,
              divisions: 100,
              reads: (v) => '${(v * 100).round()}%',
              onTry: (v) =>
                  settings.tryLook(lookWith(colour.withValues(alpha: v))),
              onKeep: (v) =>
                  settings.update(look: lookWith(colour.withValues(alpha: v))),
            ),
          if (pipeline == null)
            _Row(
              icon: Icons.restart_alt_rounded,
              title: s.lookReset,
              value: ListStyle.idOf(stock),
              onTap: set
                  ? () => settings.update(
                      look: settings.shownLook.withColour(
                        surface,
                        brightness,
                        null,
                      ),
                    )
                  : null,
            )
          else
            _Row(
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

  /// Whether it is a glass, over what passes under it, or solid.
  List<Widget> _glass(BuildContext context, SettingsProvider settings) {
    final s = S.of(context);
    final glass = settings.shownLook.glassOf(surface);
    return [
      _Group(
        footnote: s.fx(glass ? 'glassOn' : 'glassOff'),
        children: [
          _SwitchRow(
            icon: Icons.blur_on_rounded,
            title: s.fx('glass'),
            value: glass,
            onChanged: (on) => settings.update(
              look: settings.shownLook.withGlass(surface, on),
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
    final stock = surface.stockAs(glass: glass);
    final glasses = [
      for (final other in Surface.withEffects)
        if (look.glassOf(other)) other,
    ];
    Look lookWith(List<Effect> list) =>
        settings.shownLook.withEffects(surface, list);
    return [
      _Group(
        label: s.fx('effects').toUpperCase(),
        footnote: [
          s.fx(glass ? 'order' : 'orderOwn'),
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
      // On a pipeline there is no stock to go back to, and the rest are
      // put on it from the pipeline's page.
      if (!onPipeline)
        _Group(
          children: [
            // A solid surface's are drawn over its own painting, not over
            // what is under: a glass's blur there would blur nothing.
            if (glass)
              _Row(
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
            _Row(
              icon: Icons.restart_alt_rounded,
              title: s.lookReset,
              value: _effectsLine(s, stock),
              onTap: listEquals(effects, stock)
                  ? null
                  : () => settings.update(look: lookWith(stock)),
            ),
          ],
        ),
    ];
  }
}

/// A pipeline kept (Settings › Appearance › Surfaces › Pipelines): its
/// name, its base colour for the theme in force and the opacity a glass
/// lays it at, its effects, and the surfaces using it, each switched on or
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
            child: ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                ScreenHeader(title: pipeline.name, showBack: true),
                _SurfacesPreview(surface: users.firstOrNull),
                _Group(
                  children: [
                    _Row(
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
                    _Row(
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

  /// Its base colour for the theme in force, or none, and the opacity a
  /// glass lays it at, or each glass's own.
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
    // Where a glass's colour is laid as built, the head's.
    final fill = Surface.head.fill;
    Pipeline withOpacity(double v) =>
        pipeline.copyWith(opacity: () => v == fill ? null : v);
    return [
      _Group(
        label: s.fx('colour').toUpperCase(),
        footnote: [
          s.fx(brightness == Brightness.dark ? 'colourDark' : 'colourLight'),
          s.fx('pipeOpacity'),
        ].join(' '),
        children: [
          _Row(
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
          _Row(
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

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final effects = widget.effects;
    void keep(List<Effect> list) => widget.onKeep(list);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (effects.isEmpty)
          _Row(icon: Icons.layers_clear_outlined, title: s.fx('none')),
        if (effects.isNotEmpty)
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorder: (from, to) {
              final list = [...effects];
              final moved = list.removeAt(from);
              list.insert(to > from ? to - 1 : to, moved);
              setState(() => _open = null);
              keep(list);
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
                  onToggle: () => setState(() => _open = _open == i ? null : i),
                  onTry: (e) => widget.onTry([...effects]..[i] = e),
                  onKeep: (e) => keep([...effects]..[i] = e),
                  onRemove: () {
                    setState(() => _open = null);
                    keep([...effects]..removeAt(i));
                  },
                ),
            ],
          ),
        const _Hairline(),
        _Row(
          icon: Icons.add_rounded,
          title: s.fx('add'),
          onTap: () async {
            final kind = await _pickEffect(context);
            if (kind == null) return;
            setState(() => _open = effects.length);
            keep([...effects, Effect(kind)]);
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

/// One effect of the run: a handle to drag it by, its name and what it
/// does, and, opened, its settings.
class _EffectTile extends StatelessWidget {
  final int index;
  final Effect effect;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<Effect> onTry, onKeep;
  final VoidCallback onRemove;

  const _EffectTile({
    super.key,
    required this.index,
    required this.effect,
    required this.open,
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
          if (index > 0) const _Hairline(),
          _Row(
            leading: ReorderableDragStartListener(
              index: index,
              child: Icon(
                _effectIcons[kind.icon],
                size: 21,
                color: kind.drawn ? p.muted : p.faint,
              ),
            ),
            title: '${index + 1}. ${kind.label(s)}',
            value: kind.drawn ? kind.hint(s) : s.fx('notDrawn'),
            warn: !kind.drawn,
            onTap: params.isEmpty ? null : onToggle,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (params.isNotEmpty)
                  Icon(
                    open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                    color: p.faint,
                  ),
                IconButton(
                  tooltip: s.remove,
                  icon: Icon(Icons.close_rounded, size: 20, color: p.muted),
                  onPressed: onRemove,
                ),
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      size: 20,
                      color: p.faint,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (open)
            for (final param in params) _param(context, param),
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
        return _Row(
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
            _Row(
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
        return _Row(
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
            padding: const EdgeInsets.only(left: _Row.textStart - 16 - 16),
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
