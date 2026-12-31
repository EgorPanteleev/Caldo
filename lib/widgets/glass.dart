import 'dart:math' as math;
import 'dart:ui' show FragmentProgram, ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../theme/app_theme.dart';
import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../utils/platform.dart';
import 'desk.dart';
import 'settings_blur.dart';
import 'surface_box.dart';
import 'probe_rows.dart';
import 'scroll_glass.dart';

/// A floating control's surface colour, fading in from clear to 80% at
/// the screen edge.
class EdgeFade extends StatelessWidget {
  final Surface surface;
  final Color? colour;
  final bool atTop;

  const EdgeFade({
    super.key,
    required this.surface,
    this.colour,
    this.atTop = false,
  });

  static Color tintOf(BuildContext context, Surface surface, {Color? colour}) {
    final drawn = SurfaceBox.drawnOf(context, surface, colour: colour);
    final ground = SurfaceBox.groundColourOf(context);
    // Sample the surface over the screen colour. Blur leaves a flat colour
    // uniform, and spatial effects have no single colour for the fade.
    final fill = Effects.fillOf([
      for (final effect in drawn.effects)
        if (effect.kind.shader == null) effect,
    ], drawn.glass ? ground : drawn.colour)!;
    return drawn.glass
        ? Color.alphaBlend(drawn.colour, fill)
        : Color.alphaBlend(fill, ground);
  }

  @override
  Widget build(BuildContext context) {
    final tint = tintOf(context, surface, colour: colour);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: atTop ? Alignment.bottomCenter : Alignment.topCenter,
            end: atTop ? Alignment.topCenter : Alignment.bottomCenter,
            colors: [tint.withValues(alpha: 0), tint.withValues(alpha: 0.8)],
          ),
        ),
      ),
    );
  }
}

/// A strip blurred more and more across its height, from [least] at one
/// edge to [most] at the other, and held at [most] for the last [hold] of
/// it, in [steps] bands of plain blur side by side.
///
/// A blur can't be faded in by a gradient (masked, a blur drew nothing at
/// all here); hence bands. They read one copy of the screen between them
/// ([BackdropGroup]) — the one they stand in, if any, so others beside
/// them can share it — so each blurs what is really under it. Each band is
/// a blur of its own, and they are what this costs: sixteen of them under
/// a head and sixteen under the tab bar dropped frames. Few bands show
/// their edges where the blur is light and type can still be read, so a
/// strip that starts from none starts with a [FadingBlur] below [least].
class GradedBlur extends StatelessWidget {
  /// The blur's sigma at its strongest.
  final double most;

  /// The blur's sigma at its lightest; none if zero.
  final double least;

  /// Whether it is lightest at the top and strongest at the foot, or the
  /// other way up.
  final bool downwards;

  /// How much of the strip, at its strong end, is at [most] throughout.
  final double hold;

  /// How many bands the blur grows in.
  final int steps;

  /// What a band of blur [sigma] lays over what is under it, stage by
  /// stage ([Effects.stages]); a plain blur if none. A glass with more
  /// effects than a blur has them in each band, its blur graded.
  final List<ImageFilter> Function(double sigma)? filterOf;

  /// Whether the bands share one copy of the screen ([BackdropGroup]):
  /// not for [filterOf]'s with a shader in it ([Effects.shaded]).
  final bool shared;

  const GradedBlur({
    super.key,
    required this.most,
    this.least = 0,
    this.downwards = true,
    this.hold = 0,
    this.steps = 4,
    this.filterOf,
    this.shared = true,
  });

  /// The blur of the [i]th band from the light end: from [least], each a
  /// like part stronger than the last, which is how a change of blur is
  /// seen; eased in from nothing, when that is where it starts.
  double _sigma(int i) => least > 0
      ? least * math.pow(most / least, (i + 1) / (steps + 1))
      : most * math.pow((i + 0.5) / steps, 2);

  @override
  Widget build(BuildContext context) {
    Widget band(double top, double height, double sigma) => Positioned(
      left: 0,
      right: 0,
      top: top,
      height: height,
      child: ClipRect(
        child: switch (filterOf) {
          final of? => Staged(
            stages: of(sigma),
            shared: shared,
            child: const SizedBox.expand(),
          ),
          null => BackdropFilter.grouped(
            filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: const SizedBox.expand(),
          ),
        },
      ),
    );
    final bands = LayoutBuilder(
      builder: (context, box) {
        final whole = box.maxHeight;
        final held = math.min(hold, whole);
        final step = (whole - held) / steps;
        return Stack(
          children: [
            if (held > 0) band(downwards ? whole - held : 0, held, most),
            for (var i = 0; i < steps; i++)
              band(
                downwards ? i * step : whole - (i + 1) * step,
                step,
                _sigma(i),
              ),
          ],
        );
      },
    );
    return IgnorePointer(child: shared ? sharingCopy(context, bands) : bands);
  }
}

/// A light blur growing from none at one edge of a strip to [most] at the
/// other. A small two-dimensional kernel varies its spacing by row in a
/// single pass. Stronger blur uses the renderer's Gaussian in [GradedBlur].
class FadingBlur extends StatefulWidget {
  /// The blur's sigma at its strongest.
  final double most;

  /// Whether it is clear at the top and strongest at the foot, or the other
  /// way up.
  final bool downwards;

  const FadingBlur({super.key, required this.most, this.downwards = true});

  static Future<FragmentProgram>? _loading;
  static FragmentProgram? _program;

  @override
  State<FadingBlur> createState() => _FadingBlurState();
}

class _FadingBlurState extends State<FadingBlur> {
  @override
  void initState() {
    super.initState();
    if (FadingBlur._program == null && ImageFilter.isShaderFilterSupported) {
      (FadingBlur._loading ??= FragmentProgram.fromAsset(
        'shaders/fading_blur.frag',
      )).then((program) {
        FadingBlur._program = program;
        if (mounted) setState(() {});
      }, onError: (_) {});
    }
  }

  /// Where the strip is on the screen, in pixels: the shader is handed the
  /// screen's coordinates, not the strip's. Read after each layout.
  double _top = 0, _foot = 0;

  /// The filter last built, and what from.
  ImageFilter? _filter;
  (double, double, double)? _made;

  void _place(Duration _) {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final top = box.localToGlobal(Offset.zero).dy * ratio;
    final foot = top + box.size.height * ratio;
    if (top != _top || foot != _foot) {
      setState(() {
        _top = top;
        _foot = foot;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ImageFilter.isShaderFilterSupported) {
      return GradedBlur(
        most: widget.most,
        downwards: widget.downwards,
        steps: 8,
      );
    }
    final program = FadingBlur._program;
    if (program != null) WidgetsBinding.instance.addPostFrameCallback(_place);
    // Nothing until the shader is in and it is known where the strip is.
    if (program == null || _foot <= _top) return const SizedBox.expand();
    final most = widget.most * MediaQuery.devicePixelRatioOf(context);
    final from = widget.downwards ? _top : _foot;
    final to = widget.downwards ? _foot : _top;
    // Kept while it would be the same: a new one each build was a shader
    // made afresh and a layer drawn again on every frame of a scroll.
    if (_filter == null || _made != (most, from, to)) {
      _made = (most, from, to);
      _filter = ImageFilter.shader(
        program.fragmentShader()
          ..setFloat(2, most)
          ..setFloat(3, from)
          ..setFloat(4, to),
      );
    }
    return IgnorePointer(
      child: ClipRect(
        child: BackdropFilter(
          backdropGroupKey: BackdropGroup.of(context)?.backdropKey,
          filter: _filter!,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// The backdrop the shell's own glass reads ([sharingCopy]). At rest the
/// head, group track, tab bar and plus share it. Sliding pages give
/// their heads their own copies so the bar reads the finished scene.
/// Each copy is the screen drawn so far set aside and drawn back, and on
/// a phone's GPU each was a quarter of what a frame cost.
///
/// Not a [BackdropGroup] over the shell: the glass of what is on a screen
/// would read the same copy, and filters that overlap on one copy are
/// drawn as one — a blurred calendar behind a blurred tab bar lost one of
/// its blurs where they met.
class ShellCopy extends InheritedWidget {
  final BackdropKey copy;

  const ShellCopy({super.key, required this.copy, required super.child});

  static BackdropKey? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellCopy>()?.copy;

  @override
  bool updateShouldNotify(ShellCopy old) => copy != old.copy;
}

/// [child]'s blurs reading one copy of the screen between them: the
/// shell's, for its head, bar and plus, which may call this inside
/// it ([ShellCopy]); else the group's they already stand in, if any, or
/// one of their own.
Widget sharingCopy(BuildContext context, Widget child) {
  if (ShellCopy.of(context) case final copy?) {
    return BackdropGroup(backdropKey: copy, child: child);
  }
  return BackdropGroup.of(context) != null
      ? child
      : BackdropGroup(child: child);
}

/// How much of a screen's top its head covers, which a scroll under
/// [GlassTop] starts with as room, as it ends with the tab bar's. None
/// outside one.
class HeadRoom extends InheritedWidget {
  final double height;

  const HeadRoom({super.key, required this.height, required super.child});

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeadRoom>()?.height ?? 0;

  @override
  bool updateShouldNotify(HeadRoom old) => height != old.height;
}

/// A screen whose top picks up its surface as content scrolls beneath it.
/// A frosted head keeps its gradient fixed even at rest so short drags
/// don't change the tint or blur above the title.
///
/// The body is laid out the full height and given the head's height as
/// [HeadRoom] in the same frame. A desktop's wide window has no status bar
/// and lays the head above the body as before.
class GlassTop extends StatefulWidget {
  /// Omit the head when the controls in [below] float without head glass.
  final Widget? head;
  final Widget body;
  final double _minHeadHeight;
  final bool frosted;

  /// A backdrop spanning the status inset and floating controls.
  final Widget? underlay;

  /// What floats over the body below the head's surface, such as Schedule's
  /// task groups. The body leaves room for both at rest.
  final Widget? below;

  /// How long the blur takes to fade out, ending at the head's foot. Defaults
  /// to [leadOf]. Zero gives the surface a sharp lower edge.
  final double? fade;

  const GlassTop({
    super.key,
    this.head,
    required this.body,
    this.fade,
    this.below,
    this.underlay,
  }) : _minHeadHeight = 0,
       frosted = false;

  /// A 60-point minimum below the status bar. A frosted head fades
  /// from above the title to clear by the first unobstructed row.
  const GlassTop.tall({
    super.key,
    required this.head,
    required this.body,
    this.frosted = false,
  }) : fade = frosted ? 56 : 0,
       below = null,
       underlay = null,
       _minHeadHeight = 60;

  /// How much of the ground is laid over what passes under as built, so
  /// the title reads over it: all of it, or 65% over a blur
  /// ([Surface.fillAs]).
  static double get fill => Look.current.stockFillOf(Surface.head);

  /// How far up from the head's foot the blur takes to come to its full:
  /// a third of the head, within bounds. Over 24 points, under the groups,
  /// the blur's start showed as a line across the cards; 44 under a head
  /// with only a title left the title over rows hardly blurred at all.
  static double leadOf(double head) => (head / 3).clamp(16.0, 44.0);

  @override
  State<GlassTop> createState() => _GlassTopState();
}

class _GlassTopState extends State<GlassTop> {
  final _strength = ValueNotifier(0.0);
  BuildContext? _list;
  var _pending = false;

  void _readScroll() {
    _pending = false;
    if (!mounted) return;
    if (_list?.mounted == false) _list = null;
    final list = _list;
    final position = list == null ? null : Scrollable.maybeOf(list)?.position;
    // Let roughly a row pass under the head before it reaches its
    // chosen look. Overscroll at the top keeps it clear.
    final offset =
        position != null && position.hasPixels && position.hasContentDimensions
        ? position.pixels - position.minScrollExtent
        : 0.0;
    _strength.value = (offset / 64).clamp(0.0, 1.0);
  }

  void _readAfterLayout() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _readScroll());
  }

  bool _onScroll(ScrollMetrics metrics, int depth, BuildContext? source) {
    if (widget.frosted ||
        widget.head == null ||
        depth != 0 ||
        metrics.axisDirection != AxisDirection.down) {
      return false;
    }
    _list = source;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _readAfterLayout();
    } else {
      _readScroll();
    }
    return false;
  }

  @override
  void dispose() {
    _strength.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final GlassTop(:head, :body, :below, :fade, :underlay, :_minHeadHeight) =
        widget;
    // The list can disappear when a group empties or the vault locks.
    if (_list != null) _readAfterLayout();
    if (Desk.wideOf(context)) {
      return Column(
        children: [
          ?head,
          ?below,
          Expanded(child: body),
        ],
      );
    }
    final status = MediaQuery.paddingOf(context).top;
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      child: CustomMultiChildLayout(
        delegate: _GlassLayout(),
        children: [
          LayoutId(
            id: _Part.body,
            child: LayoutBuilder(
              builder: (context, box) => HeadRoom(
                height: (box as _UnderHead).head,
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (n) =>
                      _onScroll(n.metrics, n.depth, n.context),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) =>
                        _onScroll(n.metrics, n.depth, n.context),
                    child: body,
                  ),
                ),
              ),
            ),
          ),
          if (underlay != null) LayoutId(id: _Part.underlay, child: underlay),
          if (head != null)
            LayoutId(
              id: _Part.glass,
              child: widget.frosted
                  ? _Glass.pinned(fade: fade)
                  : ValueListenableBuilder<double>(
                      valueListenable: _strength,
                      builder: (context, strength, _) => strength == 0
                          ? const SizedBox.expand()
                          : _Glass(
                              fade: fade,
                              strength: strength,
                              frosted: false,
                            ),
                    ),
            ),
          // Taps on the head stay there rather than reaching a card blurred
          // under it.
          LayoutId(
            id: _Part.head,
            child: ColoredBox(
              color: Colors.transparent,
              child: Padding(
                padding: EdgeInsets.only(top: status),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: _minHeadHeight),
                  child: head,
                ),
              ),
            ),
          ),
          if (below != null) LayoutId(id: _Part.below, child: below),
        ],
      ),
    );
  }
}

enum _Part { body, underlay, glass, head, below }

/// The head at its own height and what stands under it, then the body the
/// full height told how much of it the two cover, then the glass under the
/// head alone.
class _GlassLayout extends MultiChildLayoutDelegate {
  _GlassLayout();

  @override
  void performLayout(Size size) {
    final head = layoutChild(
      _Part.head,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: size.height,
      ),
    ).height;
    final below = hasChild(_Part.below)
        ? layoutChild(
            _Part.below,
            BoxConstraints(
              minWidth: size.width,
              maxWidth: size.width,
              maxHeight: math.max(0, size.height - head),
            ),
          ).height
        : 0.0;
    layoutChild(_Part.body, _UnderHead(size, head + below));
    if (hasChild(_Part.underlay)) {
      layoutChild(
        _Part.underlay,
        BoxConstraints.tight(Size(size.width, head + below)),
      );
      positionChild(_Part.underlay, Offset.zero);
    }
    if (hasChild(_Part.glass)) {
      layoutChild(
        _Part.glass,
        BoxConstraints.tight(Size(size.width, math.min(size.height, head))),
      );
      positionChild(_Part.glass, Offset.zero);
    }
    positionChild(_Part.body, Offset.zero);
    positionChild(_Part.head, Offset.zero);
    if (hasChild(_Part.below)) positionChild(_Part.below, Offset(0, head));
  }

  @override
  bool shouldRelayout(_GlassLayout old) => false;
}

/// The body's constraints, carrying the head's height to the body's
/// builder within the same layout — as the `Scaffold` hands its body the
/// app bar's.
class _UnderHead extends BoxConstraints {
  final double head;

  _UnderHead(super.size, this.head) : super.tight();

  @override
  bool operator ==(Object other) =>
      other is _UnderHead && super == other && other.head == head;

  @override
  int get hashCode => Object.hash(super.hashCode, head);
}

/// Keep the white photo controls legible independently of the app palette.
class PhotoHeader extends StatelessWidget {
  const PhotoHeader({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (onDesktop) {
      return DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x99000000), Color(0x00000000)],
          ),
        ),
        child: child,
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: _Glass.pinned(
            fade: 56,
            surface: (
              colour: const Color(0x99000000),
              glass: true,
              effects: _Glass._frost,
            ),
          ),
        ),
        Padding(padding: const EdgeInsets.only(bottom: 20), child: child),
      ],
    );
  }
}

/// The glass itself: a full blur down to [fade] above its foot (or
/// [GlassTop.leadOf]), then thinning to none at it — in a few bands while it is strong,
/// then smoothly ([FadingBlur]) while it is light enough for steps to show
/// — with the ground laid over in step. Bands and the smooth part read one
/// copy of the screen between them: a copy each was a fifth of what a frame
/// of Schedule's scroll cost to draw.
///
/// The blur is the head's effects ([Surface.head]): as built, one blur
/// with the head's colour — the ground's, at [GlassTop.fill] — over it. With more than that each band has them all, its blur graded; with no
/// blur among them they can't be faded out, and the glass ends square.
class _Glass extends StatelessWidget {
  final double? fade;
  final double strength;
  final bool frosted;

  final SurfaceDrawn? surface;

  const _Glass({
    this.fade,
    required this.strength,
    required this.frosted,
    this.surface,
  });

  static Widget pinned({required double? fade, SurfaceDrawn? surface}) =>
      FutureBuilder<void>(
        future: SettingsBlur.load(),
        builder: (_, _) =>
            _Glass(fade: fade, strength: 1, frosted: true, surface: surface),
      );

  static final _frost = [
    Effect(EffectKind.blur, const {'radius': 10.0}),
  ];

  /// Where the bands hand over to the smooth part.
  static const _light = 2.0;

  SurfaceDrawn _headOf(BuildContext context) {
    // A custom head pipeline still takes precedence over the local frost.
    final p = AppTheme.of(context);
    final useFrost = frosted && !Look.current.effectsSet(Surface.head);
    return SurfaceBox.drawnOf(
      context,
      Surface.head,
      effects: useFrost ? _frost : null,
      colour: useFrost
          ? p.bg.withValues(alpha: Surface.head.fillAs(glass: true))
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final drawn = surface ?? _headOf(context);
    if (!drawn.glass) return _solid(context, drawn);
    final set = drawn.effects;
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, box) {
          final height = box.maxHeight;
          final lead = math.min(height, fade ?? GlassTop.leadOf(height));
          final full = height - lead;
          final stops = [0.0, height > 0 ? full / height : 0.0, 1.0];
          // The colour is laid over the rest and faded out with it: in the
          // bands it would end in a line.
          final colour = drawn.colour;
          final fill = colour.withValues(alpha: colour.a * strength);
          if (frosted && lead > 0) {
            final smooth = SettingsBlur.fromEffects(set, lead, fill);
            if (smooth != null) return sharingCopy(context, smooth);
          }

          Widget layers(Placing? at, List<Effect> effects, EffectTile? tile) {
            return Stack(
              children: [
                ..._blurs(context, effects, at, full, lead),
                if (tile != null)
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _FadingSolid(
                        colour: colour,
                        effects: const [],
                        tile: tile,
                        ratio: MediaQuery.devicePixelRatioOf(context),
                        lead: lead,
                        strength: strength,
                      ),
                    ),
                  )
                else if (fill.a > 0)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [fill, fill, fill.withValues(alpha: 0)],
                          stops: stops,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          }

          Widget stack(Placing? at) {
            // Noise at the end is carried by the colour, as a tile
            // ([Effects.foldNoise]), not a copy of the screen of its own —
            // on a head that ends square: fading out with the colour, the
            // tile's noise would fade where the copy's stays. Folded here,
            // built again as the shader and the tile come in.
            if (lead > 0) return layers(at, set, null);
            return ListenableBuilder(
              listenable: Effects.foldedSlot(set, colour) ?? Effects.ready,
              builder: (context, _) {
                final (rest: effects, :tile) = Effects.foldNoise(set, colour);
                return layers(at, effects, tile);
              },
            );
          }

          // The bands read one copy of the screen; a stage drawn by a
          // shader reads its own ([Staged]).
          return EffectPlace(
            effects: set,
            builder: (context, at) => sharingCopy(context, stack(at)),
          );
        },
      ),
    );
  }

  /// Made solid: its colour with its effects over it, faded out at its
  /// foot as the glass is ([_FadingSolid]); a colour alone, as built, as
  /// a gradient of it; effects that can't be drawn from a tile
  /// ([EffectComposition.tiled]), by a mask.
  Widget _solid(BuildContext context, SurfaceDrawn drawn) {
    if (drawn.effects.isEmpty) {
      return IgnorePointer(
        child: LayoutBuilder(
          builder: (context, box) {
            final height = box.maxHeight;
            final lead = math.min(height, fade ?? GlassTop.leadOf(height));
            final full = height > 0 ? (height - lead) / height : 0.0;
            final colour = drawn.colour.withValues(
              alpha: drawn.colour.a * strength,
            );
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [colour, colour, colour.withValues(alpha: 0)],
                  stops: [0, full, 1],
                ),
              ),
            );
          },
        ),
      );
    }
    if (!EffectComposition.tiled(drawn.effects)) return _masked();
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return IgnorePointer(
      child: EffectPlace(
        effects: drawn.effects,
        builder: (context, _) => LayoutBuilder(
          builder: (context, box) => CustomPaint(
            size: box.biggest,
            painter: _FadingSolid(
              colour: drawn.colour,
              effects: drawn.effects,
              ratio: ratio,
              strength: strength,
              lead: math.min(
                box.maxHeight,
                fade ?? GlassTop.leadOf(box.maxHeight),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Faded out by a mask, which over a blur would draw nothing, but over a
  /// painting of its own draws it: a layer of the head's size each frame.
  Widget _masked() => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, box) {
        final height = box.maxHeight;
        final lead = math.min(height, fade ?? GlassTop.leadOf(height));
        final full = height > 0 ? (height - lead) / height : 0.0;
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: strength),
              Colors.white.withValues(alpha: strength),
              const Color(0x00FFFFFF),
            ],
            stops: [0, full, 1],
          ).createShader(rect),
          child: const SurfaceBox(
            surface: Surface.head,
            child: SizedBox.expand(),
          ),
        );
      },
    ),
  );

  /// What the effects draw: the bands, then the smooth part. None at all
  /// for effects that draw nothing, so no copy of the screen is read.
  List<Widget> _blurs(
    BuildContext context,
    List<Effect> effects,
    Placing? at,
    double full,
    double lead,
  ) {
    if (strength < 1) {
      effects = [for (final effect in effects) effect.atStrength(strength)];
    }
    if (frosted && lead > 0) {
      // Without shader filters, keep a plain header within the six
      // native filters available for the whole fade.
      if (EffectComposition.plainBlur(effects)) {
        return [
          Positioned.fill(
            child: GradedBlur(
              most: effects.single.number('radius'),
              steps: 5,
              hold: full,
              downwards: false,
            ),
          ),
        ];
      }
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final most = EffectComposition.mostBlur(effects);
    // Square tab headers read the opaque shell, just like the bar. Paint
    // normal tints and dimming in one coat over a plain Gaussian.
    final squareTab = lead == 0 && ShellCopy.of(context) != null;
    var coats = const <Color>[];
    if (squareTab && most > 0) {
      final plan = EffectComposition.glassLayers(
        effects,
        Colors.transparent,
        opaqueBackdrop: true,
      );
      if (EffectComposition.plainBlur(plan.run)) {
        effects = plan.run;
        coats = plan.over;
      }
    }
    // Nothing to fade by: the effects over the whole glass, square.
    if (most <= 0) {
      final all = Effects.stages(effects, ratio: ratio, at: at);
      if (all.isEmpty) return const [];
      return [
        Positioned.fill(
          child: ClipRect(
            child: Staged(stages: all, child: const SizedBox.expand()),
          ),
        ),
      ];
    }
    // What comes after the blur — a colour, the noise — is the same however
    // much it is blurred, so it is drawn once over all the bands rather
    // than in each: in each, it was a pass off the screen a band, and the
    // noise a copy of the screen a band. Colours laid over in the normal
    // blend at the end are only painted over. With more blurs than one,
    // each band has the whole run.
    final graded = EffectComposition.gradedBlur(effects);
    final after = graded == null
        ? null
        : EffectComposition.laidOver(graded.after);
    final first = after?.run.firstOrNull;
    // On the opaque tab backdrop, multiply just scales each destination
    // channel. Paint that scale over the blur without taking a copy.
    final multiply =
        squareTab &&
            first != null &&
            first.kind == EffectKind.color &&
            blendModes[first['blend'] as int] == 'multiply'
        ? Color(first['colour'] as int)
        : null;
    final once = after == null
        ? const <ImageFilter>[]
        : Effects.stages(
            multiply == null ? after.run : after.run.sublist(1),
            ratio: ratio,
            at: at,
          );
    final plain = graded == null
        ? EffectComposition.plainBlur(effects)
        : EffectComposition.plainBlur([graded.blur]);
    List<ImageFilter> band(double sigma) => Effects.stages(
      graded == null ? effects : [graded.blur],
      ratio: ratio,
      blurShare: sigma / most,
      at: at,
    );
    Widget over(Widget child) => Positioned(
      left: 0,
      right: 0,
      top: 0,
      height: full + lead / 2,
      child: child,
    );
    return [
      over(
        lead > 0
            ? GradedBlur(
                most: most,
                least: math.min(_light, most),
                downwards: false,
                hold: full,
                filterOf: plain ? null : band,
              )
            : ClipRect(
                child: Staged(
                  // Told apart from the tab bar's and the plus's, which
                  // read the same copy ([Effects.apart]).
                  stages: band(most * Effects.headApart),
                  fromBody: squareTab,
                  child: const SizedBox.expand(),
                ),
              ),
      ),
      if (multiply != null)
        over(
          CustomPaint(
            painter: _BackdropMultiply(multiply),
            child: const SizedBox.expand(),
          ),
        ),
      // Read off the screen as the bands left it, not the bands' copy.
      if (once.isNotEmpty)
        over(
          ClipRect(
            child: Staged(
              stages: once,
              shared: false,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      for (final colour in coats) over(ColoredBox(color: colour)),
      for (final colour in after?.over ?? const <Color>[])
        over(ColoredBox(color: colour)),
      if (lead > 0)
        Positioned(
          left: 0,
          right: 0,
          top: full + lead / 2,
          bottom: 0,
          // Keep the strip mounted as the scroll ramp crosses _light.
          child: FadingBlur(most: math.min(_light, most), downwards: false),
        ),
    ];
  }
}

class _BackdropMultiply extends CustomPainter {
  final Color tint;

  const _BackdropMultiply(this.tint);

  @override
  void paint(Canvas canvas, Size size) {
    double scale(double channel) => 1 - tint.a * (1 - channel);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..isAntiAlias = false
        ..blendMode = BlendMode.modulate
        ..color = Color.from(
          alpha: 1,
          red: scale(tint.r),
          green: scale(tint.g),
          blue: scale(tint.b),
        ),
    );
  }

  @override
  bool shouldRepaint(_BackdropMultiply old) => tint != old.tint;
}

/// The head made solid ([_Glass._solid]): its fill and effects, whole down
/// to [lead] above its foot, then fading out to none at it in strips, each
/// let through a little less. A mask over it, as before, was a layer of
/// the head's size drawn off the screen on every frame; strips a pixel or
/// two high are a few plain draws, and too fine to show as steps. A glass
/// head lays its colour so, as a [tile] with its noise folded in.
class _FadingSolid extends CustomPainter {
  final Color colour;
  final List<Effect> effects;
  final EffectTile? tile;
  final double ratio;
  final double lead;
  final double strength;

  // Drawn again from its tile once that is in, and holding it
  // ([Effects.tileOf]); a glass's own [tile] is held by its builder.
  _FadingSolid({
    required this.colour,
    required this.effects,
    this.tile,
    required this.ratio,
    required this.lead,
    required this.strength,
  }) : super(
         repaint: tile == null ? Effects.tileOf(effects, colour, ratio) : null,
       );

  @override
  void paint(Canvas canvas, Size size) {
    void strip(double top, double bottom, double opacity) {
      if (bottom <= top || opacity <= 0) return;
      if (tile case final tile?) {
        tile.paint(
          canvas,
          RRect.fromLTRBR(0, top, size.width, bottom, Radius.zero),
          origin: Offset.zero,
          ratio: ratio,
          opacity: opacity,
        );
        return;
      }
      Effects.paintSolid(
        canvas,
        RRect.fromLTRBR(0, top, size.width, bottom, Radius.zero),
        colour,
        effects,
        ratio,
        opacity: opacity,
        origin: Offset.zero,
        // Smoothed, each strip's edges would show as lines between them.
        smooth: false,
      );
    }

    final full = size.height - lead;
    strip(0, full, strength);
    // Two pixels a strip.
    final steps = (lead * ratio / 2).ceil();
    for (var i = 0; i < steps; i++) {
      strip(
        full + lead * i / steps,
        full + lead * (i + 1) / steps,
        strength * (1 - (i + 0.5) / steps),
      );
    }
  }

  @override
  bool shouldRepaint(_FadingSolid old) =>
      colour != old.colour ||
      tile != old.tile ||
      ratio != old.ratio ||
      lead != old.lead ||
      strength != old.strength ||
      !listEquals(effects, old.effects);
}

/// Builds glass drawn with [effects] knowing what those need to: where on
/// the screen it is, for the liquid glass to bend round its edge — and
/// nothing it does not need, so a plain
/// blur is built once and left. Drawn again when a shader or a picture
/// comes in ([Effects.ready]).
class EffectPlace extends StatefulWidget {
  final List<Effect> effects;

  /// The glass's corners, in points.
  final double radius;
  final Widget Function(BuildContext context, Placing? at) builder;

  const EffectPlace({
    super.key,
    required this.effects,
    this.radius = 0,
    required this.builder,
  });

  @override
  State<EffectPlace> createState() => _EffectPlaceState();
}

class _EffectPlaceState extends State<EffectPlace> {
  Placing? _placing;
  ScrollPosition? _scroll;

  @override
  void initState() {
    super.initState();
    Effects.load();
    Effects.ready.addListener(_redraw);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listenForMoves();
  }

  @override
  void didUpdateWidget(EffectPlace old) {
    super.didUpdateWidget(old);
    if (EffectComposition.placed(old.effects) !=
        EffectComposition.placed(widget.effects)) {
      _listenForMoves();
    }
  }

  void _listenForMoves() {
    // In a scroll the glass moves with no layout or paint of its own: the
    // scroll is listened to only when the shader needs screen coordinates.
    final scroll = Effects.shaders && EffectComposition.placed(widget.effects)
        ? Scrollable.maybeOf(context)?.position
        : null;
    if (scroll != _scroll) {
      _scroll?.removeListener(_moved);
      _scroll = scroll?..addListener(_moved);
    }
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _moved() {
    if (EffectComposition.placed(widget.effects)) _place(Duration.zero);
  }

  /// Where the glass is, in pixels, read after each frame that drew it or
  /// moved it.
  void _place(Duration _) {
    if (!mounted || !EffectComposition.placed(widget.effects)) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.isEmpty || !box.attached) {
      return;
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    // The sample shrinks to fit short Appearance windows.
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    final rect = Rect.fromLTWH(
      bounds.left * ratio,
      bounds.top * ratio,
      bounds.width * ratio,
      bounds.height * ratio,
    );
    final placing = (
      rect: rect,
      radius: widget.radius * rect.width / box.size.width,
    );
    if (placing != _placing) setState(() => _placing = placing);
  }

  @override
  void dispose() {
    Effects.ready.removeListener(_redraw);
    _scroll?.removeListener(_moved);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final placed = Effects.shaders && EffectComposition.placed(widget.effects);
    final built = widget.builder(context, placed ? _placing : null);
    if (!placed) return built;
    return _Painted(
      onPaint: () => WidgetsBinding.instance.addPostFrameCallback(_place),
      child: built,
    );
  }
}

/// Reports a paint even when a transform moved the child without a rebuild.
class _Painted extends SingleChildRenderObjectWidget {
  final VoidCallback onPaint;

  const _Painted({required this.onPaint, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPainted(onPaint);

  @override
  void updateRenderObject(BuildContext context, _RenderPainted render) =>
      render.onPaint = onPaint;
}

class _RenderPainted extends RenderProxyBox {
  VoidCallback onPaint;

  _RenderPainted(this.onPaint);

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}

/// [stages] laid one after another over what is under [child]: each
/// filter a backdrop of its own, so each reads what the one before
/// drew. [shared], the first reads the [BackdropGroup]'s copy of the
/// screen, unless it has a shader of ours in it ([Effects.shadedStage]),
/// which drew nothing from a shared copy; those after it read what it
/// drew, which no copy taken before it has. [child] alone, for none.
class Staged extends StatelessWidget {
  final List<ImageFilter> stages;
  final bool shared;
  final bool fromBody;
  final Widget child;

  const Staged({
    super.key,
    required this.stages,
    this.fromBody = false,
    this.shared = true,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (fromBody && stages.length == 1) {
      final sigma = Effects.gaussianSigma[stages.first];
      final source = ScrollGlass.of(context);
      if (source != null && sigma != null && sigma >= 6) {
        return GlassSample(
          source: source,
          sigma: sigma,
          filter: stages.first,
          child: child,
        );
      }
    }
    if (ProbeRows.enabled &&
        stages.length == 1 &&
        Effects.gaussianSigma[stages.first] != null) {
      return probeGlass(
        context,
        Effects.gaussianSigma[stages.first]!.round(),
        child,
      );
    }
    final key =
        shared && stages.isNotEmpty && !Effects.shadedStage(stages.first)
        ? BackdropGroup.of(context)?.backdropKey
        : null;
    if (stages.skip(1).any(Effects.placedStage)) {
      // A nested filter reads the previous filter's temporary layer. A lens
      // uses screen coordinates, so draw each stage onto the same backdrop.
      return Stack(
        fit: StackFit.passthrough,
        children: [
          for (final (i, filter) in stages.indexed)
            Positioned.fill(
              child: BackdropFilter(
                filter: filter,
                backdropGroupKey: i == 0 ? key : null,
                child: const SizedBox.expand(),
              ),
            ),
          child,
        ],
      );
    }
    var built = child;
    for (final (i, filter) in stages.indexed.toList().reversed) {
      built = BackdropFilter(
        filter: filter,
        backdropGroupKey: i == 0 ? key : null,
        child: built,
      );
    }
    return built;
  }
}
