import 'dart:math' as math;
import 'dart:ui' show FragmentProgram, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/grain.dart';
import '../theme/look.dart';
import 'desk.dart';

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
  final List<EffectStage> Function(double sigma)? filterOf;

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
    return IgnorePointer(
      child: !shared || BackdropGroup.of(context) != null
          ? bands
          : BackdropGroup(child: bands),
    );
  }
}

/// A light blur growing from none at one edge of a strip to [most] at the
/// other, in one pass of a shader (`shaders/fading_blur.frag`) that blurs
/// each row by its own amount, so it has no steps at all. It blurs up and
/// down only: a second pass across, after it, read the screen as it was
/// rather than what this one made of it, and never showed. Too light to
/// see that here; a strong one smeared type into streaks. A renderer
/// without shader filters (the desktop's) gets [GradedBlur]'s bands. In a
/// [BackdropGroup] it reads the group's copy of the screen.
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
    final shader = program.fragmentShader()
      ..setFloat(2, widget.most * MediaQuery.devicePixelRatioOf(context))
      ..setFloat(3, widget.downwards ? _top : _foot)
      ..setFloat(4, widget.downwards ? _foot : _top);
    return IgnorePointer(
      child: ClipRect(
        child: BackdropFilter(
          backdropGroupKey: BackdropGroup.of(context)?.backdropKey,
          filter: ImageFilter.shader(shader),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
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

/// A screen whose top — the phone's status bar, the header, a row of groups
/// under it — stands on frosted glass over what scrolls up beneath it, as
/// the tab bar does at the foot. What passes under is blurred and dimmed
/// into the ground, the blur thinning out towards the head's foot so there
/// is no edge where the glass ends. A list cut off square at the header's
/// foot, and running sharp under the groups, was asked to be blurred.
///
/// The body is laid out the full height and given the head's height as
/// [HeadRoom] in the same frame. A desktop's wide window has no status bar
/// and lays the head above the body as before.
class GlassTop extends StatelessWidget {
  final Widget head;
  final Widget body;

  /// How long the blur takes to fade out, ending at the head's foot; else
  /// [leadOf]. The groups under Schedule's title were asked to stand on the
  /// full blur, as the title does, and a strip fading out below them was
  /// asked off, so there it is 0 and the glass ends square.
  final double? fade;

  const GlassTop({
    super.key,
    required this.head,
    required this.body,
    this.fade,
  });

  /// How much of the ground is laid over the blur as built, so the title
  /// reads over whatever passes under it; the head's tint is a share of
  /// it.
  static const fill = 0.65;

  /// How far up from the head's foot the blur takes to come to its full:
  /// a third of the head, within bounds. Over 24 points, under the groups,
  /// the blur's start showed as a line across the cards; 44 under a head
  /// with only a title left the title over rows hardly blurred at all.
  static double leadOf(double head) => (head / 3).clamp(16.0, 44.0);

  @override
  Widget build(BuildContext context) {
    if (Desk.wideOf(context)) {
      return Column(
        children: [
          head,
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
              builder: (context, box) =>
                  HeadRoom(height: (box as _UnderHead).head, child: body),
            ),
          ),
          LayoutId(
            id: _Part.glass,
            child: _Glass(fade: fade),
          ),
          // Taps on the head stay there rather than reaching a card blurred
          // under it.
          LayoutId(
            id: _Part.head,
            child: ColoredBox(
              color: Colors.transparent,
              child: Padding(
                padding: EdgeInsets.only(top: status),
                child: head,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _Part { body, glass, head }

/// The head at its own height, then the body the full height told how much
/// of it the head covers, then the glass under the head.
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
    layoutChild(_Part.body, _UnderHead(size, head));
    layoutChild(
      _Part.glass,
      BoxConstraints.tight(Size(size.width, math.min(size.height, head))),
    );
    for (final part in _Part.values) {
      positionChild(part, Offset.zero);
    }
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

  const _Glass({this.fade});

  /// Where the bands hand over to the smooth part.
  static const _light = 2.0;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final effects = Look.current.effectsOf(Surface.head);
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, box) {
          final height = box.maxHeight;
          final lead = math.min(height, fade ?? GlassTop.leadOf(height));
          final full = height - lead;
          final stops = [0.0, height > 0 ? full / height : 0.0, 1.0];
          // The colour and the grain are laid over the rest, the grain
          // wherever it stands in the run, and faded out with it: in the
          // bands they would end in a line.
          final colour = Look.current.colourIn(
            Surface.head,
            p,
            Theme.of(context).brightness,
          );
          final grain = Effects.grainOf(effects);
          final run = [
            for (final e in effects)
              if (!Effects.laid(e.kind)) e,
          ];
          Widget stack(Placing? at) => Stack(
            children: [
              ..._blurs(context, run, at, full, lead),
              if (colour.a > 0)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [colour, colour, colour.withValues(alpha: 0)],
                        stops: stops,
                      ),
                    ),
                  ),
                ),
              // Faded out with the tint, so the grain ends where the
              // glass does rather than in a line. The mask is over the
              // grain alone: over a blur it would draw nothing.
              if (grain > 0)
                Positioned.fill(
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (rect) => LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: const [
                        Colors.white,
                        Colors.white,
                        Color(0x00FFFFFF),
                      ],
                      stops: stops,
                    ).createShader(rect),
                    child: GlassGrain(
                      stage: GrainStage(grain, Effects.grainSizeOf(effects)),
                    ),
                  ),
                ),
            ],
          );
          // Effects drawn by a shader read a copy of the screen each.
          return EffectPlace(
            effects: run,
            builder: (context, at) => Effects.shaded(run)
                ? stack(at)
                : BackdropGroup(child: stack(at)),
          );
        },
      ),
    );
  }

  /// What the effects draw: the bands, then the smooth part. None at all
  /// for effects that draw nothing, so no copy of the screen is read.
  List<Widget> _blurs(
    BuildContext context,
    List<Effect> effects,
    Placing? at,
    double full,
    double lead,
  ) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final plain = Effects.plainBlur(effects);
    final most = Effects.mostBlur(effects);
    final shared = !Effects.shaded(effects);
    if (Effects.stages(effects, ratio: ratio, at: at).isEmpty) return const [];
    List<EffectStage> band(double sigma) => Effects.stages(
      effects,
      ratio: ratio,
      blurShare: most > 0 ? sigma / most : 1,
      at: at,
    );
    // Nothing to fade by: the effects over the whole glass, square.
    if (most <= 0) {
      return [
        Positioned.fill(
          child: ClipRect(
            child: Staged(
              stages: band(0),
              shared: shared,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ];
    }
    return [
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: full + lead / 2,
        child: lead > 0
            ? GradedBlur(
                most: most,
                least: math.min(_light, most),
                downwards: false,
                hold: full,
                filterOf: plain ? null : band,
                shared: shared,
              )
            : ClipRect(
                child: Staged(
                  stages: band(most),
                  shared: shared,
                  child: const SizedBox.expand(),
                ),
              ),
      ),
      if (lead > 0)
        Positioned(
          left: 0,
          right: 0,
          top: full + lead / 2,
          bottom: 0,
          child: FadingBlur(most: math.min(_light, most), downwards: false),
        ),
    ];
  }
}

/// Builds glass drawn with [effects] knowing what those need to: where on
/// the screen it is, for the liquid glass to bend round its edge, and the
/// time, for a flowing wave — and nothing it does not need, so a plain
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

class _EffectPlaceState extends State<EffectPlace>
    with SingleTickerProviderStateMixin {
  Rect? _rect;
  Duration _time = Duration.zero;
  Ticker? _ticker;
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
    // In a scroll the glass moves with no layout or paint of its own: the
    // scroll is listened to for it.
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_moved);
      _scroll = scroll?..addListener(_moved);
    }
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _moved() {
    if (Effects.placed(widget.effects)) _place(Duration.zero);
  }

  /// Where the glass is, in pixels, read after each frame that drew it or
  /// moved it.
  void _place(Duration _) {
    if (!mounted || !Effects.placed(widget.effects)) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final at = box.localToGlobal(Offset.zero);
    final rect = Rect.fromLTWH(
      at.dx * ratio,
      at.dy * ratio,
      box.size.width * ratio,
      box.size.height * ratio,
    );
    if (rect != _rect) setState(() => _rect = rect);
  }

  /// A flowing wave runs a ticker of its own, which stops with the screen
  /// ([TickerMode]); all else is drawn only when it changes.
  void _flow() {
    final flowing = Effects.flowing(widget.effects);
    if (flowing && _ticker == null) {
      _ticker = createTicker((elapsed) => setState(() => _time = elapsed))
        ..start();
    } else if (!flowing && _ticker != null) {
      _ticker!.dispose();
      _ticker = null;
      _time = Duration.zero;
    }
  }

  @override
  void dispose() {
    Effects.ready.removeListener(_redraw);
    _scroll?.removeListener(_moved);
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _flow();
    final placed = Effects.placed(widget.effects);
    final flowing = _ticker != null;
    final rect = _rect;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final built = widget.builder(
      context,
      (placed && rect != null) || flowing
          ? (
              rect: rect ?? Rect.zero,
              radius: widget.radius * ratio,
              time: _time.inMicroseconds / 1e6,
            )
          : null,
    );
    if (!placed) return built;
    return _Painted(
      onPaint: () => WidgetsBinding.instance.addPostFrameCallback(_place),
      child: built,
    );
  }
}

/// Says when [child] is painted, which is when it may have moved: the
/// chat's field is carried up with the keys by a transform, not built
/// again.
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

/// [child] on glass drawn with [surface]'s effects over what is under it,
/// cut to [radius] (or an oval). Effects that draw nothing read no copy of
/// the screen. In a [BackdropGroup] it reads the group's copy, as the tab
/// bar and its plus share one.
class EffectGlass extends StatelessWidget {
  final Surface surface;
  final BorderRadius radius;
  final bool oval;

  /// The glass's own colour as built, laid over its effects; the look's
  /// for [surface], when one is set, in its place.
  final Color tint;
  final Widget child;

  /// The effects to draw in place of [surface]'s, for Surfaces' preview.
  final List<Effect>? effects;

  const EffectGlass({
    super.key,
    required this.surface,
    this.radius = BorderRadius.zero,
    this.oval = false,
    required this.tint,
    this.effects,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final list = effects ?? Look.current.effectsOf(surface);
    return EffectPlace(
      effects: list,
      radius: radius.topLeft.x,
      builder: (context, at) {
        final glass = Staged(
          stages: Effects.stages(
            list,
            ratio: MediaQuery.devicePixelRatioOf(context),
            colour:
                Look.current.colourOf(surface, Theme.of(context).brightness) ??
                tint,
            at: at,
          ),
          radius: radius,
          // Effects drawn by a shader read a copy of the screen of their
          // own ([Effects.shaded]).
          shared: !Effects.shaded(list),
          child: child,
        );
        return oval
            ? ClipOval(child: glass)
            : ClipRRect(borderRadius: radius, child: glass);
      },
    );
  }
}

/// [stages] laid one after another over what is under [child]: each
/// filter a backdrop of its own, nested, so each reads what the one before
/// drew, and each grain painted over what those before it drew, in
/// [radius]'s shape. [shared] reads the [BackdropGroup]'s copy of the
/// screen, for a single plain stage; [child] alone, for none.
class Staged extends StatelessWidget {
  final List<EffectStage> stages;
  final bool shared;
  final BorderRadius radius;
  final Widget child;

  const Staged({
    super.key,
    required this.stages,
    this.shared = true,
    this.radius = BorderRadius.zero,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final filters = stages.whereType<FilterStage>().length;
    final key = shared && filters == 1
        ? BackdropGroup.of(context)?.backdropKey
        : null;
    var built = child;
    for (final stage in stages.reversed) {
      built = switch (stage) {
        FilterStage(:final filter) => BackdropFilter(
          filter: filter,
          backdropGroupKey: key,
          child: built,
        ),
        // Painted before what it holds, so a backdrop within reads it.
        final GrainStage grain => GlassGrain(
          stage: grain,
          radius: radius,
          child: built,
        ),
      };
    }
    return built;
  }
}

/// A grain ([GrainStage]) painted behind [child] in [radius]'s shape.
class GlassGrain extends StatelessWidget {
  final GrainStage stage;
  final BorderRadius radius;
  final Widget child;

  const GlassGrain({
    super.key,
    required this.stage,
    this.radius = BorderRadius.zero,
    this.child = const SizedBox.expand(),
  });

  @override
  Widget build(BuildContext context) {
    Grain.load();
    return CustomPaint(
      painter: _GlassGrainPainter(
        radius: radius,
        alpha: stage.alpha,
        size: stage.size,
        // White grain is lost on a light ground; there it is dark, as the
        // ground's own is.
        darken: Theme.of(context).brightness == Brightness.light,
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
      ),
      child: child,
    );
  }
}

class _GlassGrainPainter extends CustomPainter {
  final BorderRadius radius;
  final double alpha, size;
  final bool darken;
  final double pixelRatio;

  _GlassGrainPainter({
    required this.radius,
    required this.alpha,
    required this.size,
    required this.darken,
    required this.pixelRatio,
  }) : super(repaint: Grain.repaint);

  @override
  void paint(Canvas canvas, Size box) => Grain.draw(
    canvas,
    radius.toRRect(Offset.zero & box),
    pixelRatio,
    alpha,
    size: size,
    darken: darken,
  );

  @override
  bool shouldRepaint(_GlassGrainPainter old) =>
      radius != old.radius ||
      alpha != old.alpha ||
      size != old.size ||
      darken != old.darken ||
      pixelRatio != old.pixelRatio;
}
