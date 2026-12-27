import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'chat_header_glass.dart';
import 'control_motion.dart';
import 'surface_box.dart';
import 'surface_places.dart';

/// An island: a rounded area, faintly lighter than what it lies on, as a
/// messenger's head and folders are drawn (Telegram's, asked 2026-12-09).
/// Named for the area, not what is on it (asked 2026-12-09: not only
/// folders): tabs as bare words scrolling inside it, the one on show on a
/// lighter pill — the groups over Schedule, the calendar and the board and
/// the projects over Agents, so they look one — or, made [Island.around],
/// a piece of a chat's head.
///
/// The track or chat control draws the colour, opacity and effects of its
/// [surface] from Settings › Appearance › Surfaces.
class Island extends StatelessWidget {
  /// How far the picked pill stands in from the track's edge.
  static const inset = 4.0;

  /// The row of [IslandTab]s, scrolling sideways; or, [Island.around],
  /// what it holds.
  final Widget child;

  final Surface surface;

  /// Whether the track floats over a list rather than standing in a head,
  /// and so is laid on the ground, made whole: what passes under it is not
  /// to show through. Unless the track is a glass: then it blurs what
  /// passes under as the bar does, as the look set on both asks for —
  /// laid on the ground it blurred the ground's flat colour alone, and the
  /// same look showed a frosted bar and a track hardly there.
  final bool onGround;

  /// Whether it is a track of tabs: a tab's height ([heightOf]), standing
  /// in from the screen's sides. Else as big as [child], from end to end.
  final bool _track;

  const Island({
    super.key,
    required this.child,
    this.surface = Surface.islands,
    this.onGround = false,
  }) : _track = true;

  /// An island as big as [child], round at its ends: a circle around a
  /// square, else a pill.
  const Island.around({
    super.key,
    required this.child,
    this.surface = Surface.chatIslands,
    this.onGround = false,
  }) : _track = false;

  /// A tab's height: its words' at the text size in force, so a larger
  /// font is not cut off.
  static double tabHeightOf(BuildContext context) =>
      math.max(32.0, MediaQuery.textScalerOf(context).scale(14) * 1.3 + 12);

  /// The track's height, which a screen laying it over its contents has to
  /// leave room for.
  static double heightOf(BuildContext context) =>
      tabHeightOf(context) + 2 * inset;

  /// The one colour the track comes to over [ground], for what has to stand
  /// in for it — a group carried over its neighbours hides them with it.
  /// Near enough where its effects are a noise or a glass.
  static Color colourOver(
    BuildContext context,
    Color ground, {
    Surface surface = Surface.islands,
  }) {
    final drawn = SurfaceBox.drawnOf(context, surface);
    final colour = drawn.glass
        ? drawn.colour
        : Effects.fillOf(drawn.effects, drawn.colour) ?? drawn.colour;
    return Color.alphaBlend(colour, ground);
  }

  @override
  Widget build(BuildContext context) {
    // Round past any height a piece of a head comes to, as the pills are.
    if (!_track && onGround && surface == Surface.chatIslands) {
      final shared = ChatHeaderGlass.island(context, child);
      if (shared != null) return shared;
    }
    if (!_track) return _shaped(context, BorderRadius.circular(99), child);
    final height = heightOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: height,
        child: _shaped(
          context,
          BorderRadius.circular(height / 2),
          _IslandTrack(child: child),
        ),
      ),
    );
  }

  Widget _shaped(BuildContext context, BorderRadius shape, Widget contents) {
    Widget track = SurfaceBox(
      surface: surface,
      radius: shape,
      // A floating island always samples content over the opaque screen.
      // Paint compatible tints and dimming after the blur on phones too.
      opaqueBackdrop: onGround,
      // Tabs run out under the round ends rather than past them.
      child: ClipRRect(borderRadius: shape, child: contents),
    );
    if (onGround && !SurfaceBox.drawnOf(context, surface).glass) {
      track = _OnGround(shape: shape, child: track);
    }
    return track;
  }
}

/// One pill for the track, behind all the labels. Its bounds are measured in
/// scroll content coordinates so a drag of the row carries the pill with it.
class _IslandTrack extends StatefulWidget {
  final Widget child;

  const _IslandTrack({required this.child});

  @override
  State<_IslandTrack> createState() => _IslandTrackState();
}

class _IslandTrackState extends State<_IslandTrack>
    with SingleTickerProviderStateMixin {
  final _stack = GlobalKey();
  late final AnimationController _slide;
  BuildContext? _tab;
  BuildContext? _measuredTab;
  ScrollPosition? _scroll;
  Rect? _from;
  Rect? _to;
  bool _measureQueued = false;

  @override
  void initState() {
    super.initState();
    _slide = AnimationController(vsync: this, value: 1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slide.duration = controlMotionOf(context);
    if (_slide.duration == Duration.zero) _slide.value = 1;
    _measureAfterLayout();
  }

  @override
  void didUpdateWidget(_IslandTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _measureAfterLayout();
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  void _reportTab(BuildContext tab, bool selected) {
    if (selected) {
      _tab = tab;
    } else if (identical(_tab, tab)) {
      _tab = null;
    } else {
      return;
    }
    _measureAfterLayout();
  }

  void _measureAfterLayout() {
    if (_measureQueued) return;
    _measureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureQueued = false;
      if (mounted) _measure();
    });
  }

  double _scrollOffset(ScrollPosition? scroll) {
    if (scroll == null || !scroll.hasPixels) return 0;
    return scroll.axisDirection == AxisDirection.left
        ? -scroll.pixels
        : scroll.pixels;
  }

  Rect? get _bounds =>
      Rect.lerp(_from, _to, Curves.easeOutCubic.transform(_slide.value));

  void _measure() {
    final tab = _tab;
    final scroll = tab != null && tab.mounted
        ? Scrollable.maybeOf(tab, axis: Axis.horizontal)?.position
        : null;
    final displacement = Offset(_scrollOffset(scroll), 0);
    Rect? target;
    if (scroll != null) {
      final box = tab!.findRenderObject() as RenderBox;
      final stack = _stack.currentContext!.findRenderObject() as RenderBox;
      final origin = box.localToGlobal(Offset.zero, ancestor: stack);
      // A focused list item can remain mounted outside the sliver.
      if (origin.isFinite) target = (origin & box.size).shift(displacement);
    }
    if (target == _to && tab == _measuredTab && scroll == _scroll) return;
    final before = _bounds?.shift(Offset(-_scrollOffset(_scroll), 0));
    final slide = tab != _measuredTab && before != null && target != null;
    setState(() {
      _measuredTab = tab;
      _scroll = scroll;
      _to = target;
      _from = slide ? before.shift(displacement) : target;
    });
    if (slide && _slide.duration != Duration.zero) {
      _slide.forward(from: 0);
    } else {
      _slide.value = 1;
    }
  }

  @override
  Widget build(BuildContext context) => NotificationListener<Notification>(
    onNotification: (notice) {
      if (notice is SizeChangedLayoutNotification ||
          notice is ScrollMetricsNotification ||
          (notice is ScrollUpdateNotification && _to == null)) {
        _measureAfterLayout();
      }
      return false;
    },
    child: Stack(
      key: _stack,
      fit: StackFit.expand,
      children: [
        if (_to != null)
          ListenableBuilder(
            listenable: Listenable.merge([_slide, _scroll]),
            // The selection overlaps the track. Read the finished track,
            // even when it shares its own backdrop with the shell.
            child: BackdropGroup(
              child: const IgnorePointer(
                child: PillSurface(
                  surface: Surface.islandSelection,
                  child: SizedBox.expand(),
                ),
              ),
            ),
            builder: (_, child) => Positioned.fromRect(
              rect: _bounds!.shift(Offset(-_scrollOffset(_scroll), 0)),
              child: child!,
            ),
          ),
        _IslandTrackScope(track: this, child: widget.child),
      ],
    ),
  );
}

class _IslandTrackScope extends InheritedWidget {
  final _IslandTrackState track;

  const _IslandTrackScope({required this.track, required super.child});

  @override
  bool updateShouldNotify(_IslandTrackScope oldWidget) => false;
}

/// The ground as the screen has it — its colour and its effects — under a
/// track floating over a list, on its colour made whole, so nothing passing
/// under shows through. A ground that is a glass is its colour alone here:
/// what it would blur is the list, which is to be hidden, not frosted.
class _OnGround extends StatelessWidget {
  final BorderRadius shape;
  final Widget child;

  const _OnGround({required this.shape, required this.child});

  @override
  Widget build(BuildContext context) {
    final whole = AppTheme.of(context).bg.withValues(alpha: 1);
    final ground = SurfaceBox.drawnOf(context, Surface.ground);
    return DecoratedBox(
      decoration: BoxDecoration(color: whole, borderRadius: shape),
      child: ground.glass
          ? DecoratedBox(
              decoration: BoxDecoration(
                color: ground.colour,
                borderRadius: shape,
              ),
              child: child,
            )
          : SurfaceBox(radius: shape, child: child),
    );
  }
}

/// [IslandTab]s across an [Island] from end to end while they fit
/// (asked 2026-12-09, as Telegram's are): each as wide as the next if the
/// widest fits so, else each its own width and the room left shared out;
/// past the track, each its own width, scrolling.
class IslandRow extends StatelessWidget {
  final List<Widget> children;

  const IslandRow({super.key, required this.children});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: Island.inset),
      child: _Spread(
        width: math.max(0, box.maxWidth - 2 * Island.inset),
        children: children,
      ),
    ),
  );
}

class _Spread extends MultiChildRenderObjectWidget {
  final double width;

  const _Spread({required this.width, required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSpread(width);

  @override
  void updateRenderObject(BuildContext context, _RenderSpread spread) =>
      spread.width = width;
}

class _SpreadData extends ContainerBoxParentData<RenderBox> {}

class _RenderSpread extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SpreadData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SpreadData> {
  _RenderSpread(this._width);

  double _width;
  set width(double width) {
    if (width == _width) return;
    _width = width;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SpreadData) child.parentData = _SpreadData();
  }

  @override
  void performLayout() {
    final height = constraints.maxHeight;
    final tabs = getChildrenAsList();
    // Lay each tab out at its own width first, then again at its share.
    final own = [
      for (final tab in tabs)
        (tab..layout(BoxConstraints(maxHeight: height), parentUsesSize: true))
            .size
            .width,
    ];
    final whole = own.fold(0.0, (a, b) => a + b);
    final widest = own.fold(0.0, math.max);
    final even = tabs.isEmpty ? 0.0 : _width / tabs.length;
    var x = 0.0;
    for (final (i, tab) in tabs.indexed) {
      final width = widest <= even
          ? even
          : whole < _width
          ? own[i] + (_width - whole) / tabs.length
          : own[i];
      tab.layout(BoxConstraints.tightFor(width: width, height: height));
      (tab.parentData! as _SpreadData).offset = Offset(x, 0);
      x += width;
    }
    size = constraints.constrain(Size(x, height));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

/// One tab on an [Island]: its words, after a dot in its colour if
/// it has one, with nothing under them — no outline, no fill — but on the
/// selection surface (`Surface.islandSelection`) while it is the one on show.
class IslandTab extends StatelessWidget {
  /// The words; none for the plus that makes a new one.
  final String? label;
  final IconData? icon;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  /// Draw the selection on the tab itself while a reorder is in progress.
  final bool dragging;

  /// Said for the plus, which has no words of its own.
  final String? semanticLabel;

  const IslandTab({
    super.key,
    required String this.label,
    this.icon,
    this.color,
    required this.selected,
    required this.onTap,
    this.dragging = false,
  }) : semanticLabel = null;

  /// The tab that makes a new one: a plus and nothing else.
  const IslandTab.add({
    super.key,
    required this.onTap,
    required String this.semanticLabel,
  }) : label = null,
       icon = null,
       color = null,
       selected = false,
       dragging = false;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final tab = Material(
      type: MaterialType.transparency,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          height: Island.tabHeightOf(context),
          child: Padding(
            padding: label == null
                ? const EdgeInsets.symmetric(horizontal: 10)
                : const EdgeInsets.symmetric(horizontal: 14),
            child: label == null
                ? Icon(
                    Icons.add,
                    size: 20,
                    color: p.muted,
                    semanticLabel: semanticLabel,
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (icon != null) ...[
                        Icon(
                          icon,
                          size: 18,
                          color: selected ? p.text : p.muted,
                        ),
                        const SizedBox(width: 7),
                      ],
                      if (color != null) ...[
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                      ],
                      Text(
                        label!,
                        maxLines: 1,
                        style: TextStyle(
                          color: selected ? p.text : p.muted,
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    // The full share in an IslandRow, or the tab's own width in a list.
    return LayoutBuilder(
      builder: (context, box) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.minWidth),
          child: _TabAnchor(selected: selected, dragging: dragging, child: tab),
        ),
      ),
    );
  }
}

class _TabAnchor extends StatefulWidget {
  final bool selected;
  final bool dragging;
  final Widget child;

  const _TabAnchor({
    required this.selected,
    required this.dragging,
    required this.child,
  });

  @override
  State<_TabAnchor> createState() => _TabAnchorState();
}

class _TabAnchorState extends State<_TabAnchor> {
  _IslandTrackState? _track;

  @override
  void deactivate() {
    // A group picked up for reordering leaves a placeholder in the track.
    _track?._reportTab(context, false);
    _track = null;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    _track = context.getInheritedWidgetOfExactType<_IslandTrackScope>()?.track;
    final localPill = widget.dragging || _track == null;
    _track?._reportTab(context, widget.selected && !localPill);
    return SizeChangedLayoutNotifier(
      child: Semantics(
        selected: widget.selected,
        button: true,
        child: localPill && widget.selected
            ? PillSurface(surface: Surface.islandSelection, child: widget.child)
            : widget.child,
      ),
    );
  }
}
