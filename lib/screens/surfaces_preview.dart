import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/effect_composition.dart';
import '../theme/effect_settings.dart';
import '../theme/look.dart';
import '../theme/pipeline.dart';
import '../theme/tweaks.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_bubble_frame.dart';
import '../widgets/chat_composer.dart';
import '../widgets/chat_reply_indicator.dart';
import '../widgets/chat_selection.dart';
import '../widgets/chat_send_surface.dart';
import '../widgets/day_view_switch.dart';
import '../widgets/gallery_placeholder.dart';
import '../widgets/glass.dart';
import '../widgets/islands.dart';
import '../widgets/navigation_icon.dart';
import '../widgets/navigation_items.dart';
import '../widgets/notice_bar.dart';
import '../widgets/quick_add_bar.dart';
import '../widgets/task_card.dart'
    show CardGlass, CardPane, InProgressBadge, TaskCard;

/// A screen in small, drawn as the look stands, showing the parts a
/// surface is made of where they are in the app: the cards under the
/// head's glass, the bar and the plus at the foot, for the ground, the
/// head, the bar and the cards; the sidebar and the form beside a screen;
/// a sheet, a dialog and the dim behind them; a menu; the
/// fields; the chips; the pills and buttons; the bars that stand in for
/// the add field; Settings' rows and the day's panel; a month; a chat; the
/// words and lines; the signals. Each part drawn by its own surface, so
/// what is set is seen on them all as it changes. No ring picks one out
/// (asked off, 2026-12-02): the parts of the one being set are what the
/// example is of. With no [surface], the whole: the head, the cards, the
/// bar and the plus.
class SurfacesPreview extends StatelessWidget {
  final Surface? surface;
  final Pipeline? unusedPipeline;

  const SurfacesPreview({super.key, this.surface, this.unusedPipeline});

  /// An editor can sit on top of several more editors and previews.
  /// Only the visible route needs every slider position. All pages still
  /// observe the settings provider when the change is saved.
  static Listenable changesOf(
    BuildContext context,
    SettingsProvider settings,
  ) => ModalRoute.isCurrentOf(context) == false
      ? const AlwaysStoppedAnimation(0)
      : settings.tried;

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
      listenable: changesOf(context, settings),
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
    Surface.islands || Surface.islandSelection => _islands(context, p),
    Surface.chatIslands => _chatIslands(context, p),
    Surface.chatSelection => _chatSelection(context, p),
    Surface.messageSelection => _messageSelection(context, p),
    Surface.buttons => _buttons(context),
    Surface.pills => _pills(context, p),
    Surface.dayViewSelection => _ground(
      Center(
        child: Wrap(
          spacing: 16,
          runSpacing: 12,
          children: [
            for (final hours in [false, true])
              DayViewSwitch(hours: hours, onChanged: (_) {}),
          ],
        ),
      ),
    ),
    Surface.actionBars => _actionBars(context, p),
    Surface.messageBar || Surface.sendButton => _messageBar(context, p),
    Surface.replyIcon || Surface.replyCircle => _ground(
      Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: _bubble(p, S.of(context).lookSampleTask)),
              ChatReplyIndicator.preview(context),
            ],
          ),
        ),
      ),
    ),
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
        EffectComposition.liquidGlass(look.effectsOf(target));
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
    final tabOutline = BarRoom.tabOutline(p, look);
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
            rim: tabOutline,
            // The first tab picked, on its pill, as the bar draws it.
            Padding(
              padding: EdgeInsets.all(1 + (tabOutline?.width ?? 0)),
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

  /// A card's menu open over the cards.
  Widget _menus(BuildContext context, AppPalette p) {
    final s = S.of(context);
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
      ],
    );
  }

  /// The group island floating over cards.
  Widget _islands(BuildContext context, AppPalette p) {
    final s = S.of(context);
    return Stack(
      children: [
        Positioned.fill(child: _underCards(context, p, top: 58)),
        Positioned(
          left: 0,
          right: 0,
          top: 8,
          child: Island(
            onGround: true,
            child: IslandRow(
              children: [
                IslandTab(label: s.allGroups, selected: true, onTap: () {}),
                IslandTab(
                  label: s.tasks,
                  color: _open,
                  selected: false,
                  onTap: () {},
                ),
                IslandTab(
                  label: s.calendar,
                  color: _work,
                  selected: false,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _chatIslands(BuildContext context, AppPalette p) {
    Widget control(IconData icon) => SizedBox.square(
      dimension: 40,
      child: Island.around(
        onGround: true,
        child: Icon(icon, size: 20, color: p.text),
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: _chat(context, p)),
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: SizedBox(
            height: 40,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                control(Icons.arrow_back_rounded),
                const SizedBox(width: 6),
                Expanded(
                  child: Island.around(
                    onGround: true,
                    child: Center(child: _word(p, 'Caldo', Surface.text)),
                  ),
                ),
                const SizedBox(width: 6),
                control(Icons.more_vert_rounded),
              ],
            ),
          ),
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

  Widget _buttons(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final s = S.of(context);
    final theme = Theme.of(context).brightness == Brightness.dark
        ? AppTheme.dark(settings.accent, look: settings.shownLook)
        : AppTheme.light(settings.accent, look: settings.shownLook);
    return _ground(
      Theme(
        data: theme,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: ExcludeFocus(
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton(onPressed: () {}, child: Text(s.cancel)),
                  FilledButton(onPressed: () {}, child: Text(s.save)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Today, a count, a chat's day and its way down, and the day view switch.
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
            DayViewSwitch(hours: false, onChanged: (_) {}),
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
                  Icon(Icons.check_rounded, size: 16, color: p.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _word(p, s.lookSampleDone, Surface.text, size: 13),
                  ),
                  UndoGlyph(color: accent),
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

  Widget _messageSelection(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget row(String text, {bool picked = false, bool outgoing = false}) {
      final child = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: MessageCheck(picked: picked),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Align(
                alignment: outgoing
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: _on(
                  outgoing ? Surface.bubble : Surface.chatCards,
                  radius: 16,
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: _word(p, text, Surface.text),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      return Expanded(
        child: picked ? _on(Surface.messageSelection, child) : child,
      );
    }

    return _ground(
      Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          row(s.lookSampleTask, outgoing: true),
          row(s.lookSampleNext, picked: true),
          row(s.lookSampleDone, picked: true, outgoing: true),
        ],
      ),
    );
  }

  Widget _chatSelection(BuildContext context, AppPalette p) {
    final s = S.of(context);
    Widget row(String title, String state) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          Icon(Icons.terminal_rounded, size: 22, color: p.muted),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _word(p, title, Surface.text),
                _word(p, state, Surface.muted, size: 12),
              ],
            ),
          ),
        ],
      ),
    );
    return _ground(
      Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _on(Surface.chatSelection, row(s.lookSampleTask, s.chatRunning)),
          row(s.lookSampleNext, s.chatIdle),
        ],
      ),
    );
  }

  Widget _bubble(AppPalette p, String text) => ChatBubbleFrame(
    right: true,
    child: _on(
      Surface.bubble,
      colour: p.panelHi,
      Padding(
        padding:
            const EdgeInsets.fromLTRB(14, 8, 14, 9) +
            ChatBubbleFrame.inset(true),
        child: _word(p, text, Surface.text),
      ),
    ),
  );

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
              child: _bubble(p, s.lookSampleTask),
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
    final usePlane = ChatSendGlyph.usesPlaneOf(context);
    final height = usePlane ? 48.0 : ChatComposer.phoneHeight;
    final inset = usePlane ? 4.0 : 3.0;
    Widget button({IconData? icon, bool written = false}) => SizedBox.square(
      dimension: height - 2 * inset,
      child: ChatSendSurface(
        ready: written,
        quiet: !written && icon == null,
        accentIcon: usePlane && icon == null,
        child: icon == null && usePlane
            ? const ChatSendGlyph(size: 20)
            : Icon(icon ?? Icons.arrow_upward_rounded, size: 20),
      ),
    );
    Widget field(String text, Surface role, Widget end) => SizedBox(
      height: height,
      child: _on(
        Surface.messageBar,
        radius: height / 2,
        rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
        Padding(
          padding: EdgeInsets.fromLTRB(16, inset, inset, inset),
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
                    button(icon: Icons.play_arrow_rounded),
                    const SizedBox(width: 8),
                    button(icon: Icons.stop_rounded),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              field(s.lookSampleNext, Surface.text, button(written: true)),
              const SizedBox(height: 6),
              field(ChatComposer.messageHint, Surface.muted, button()),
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
