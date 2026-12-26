import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/effect_composition.dart';
import '../theme/effects.dart';
import 'surface_box.dart';
import 'probe_rows.dart';
import 'scroll_glass.dart';

/// The back, identity, actions and usage islands sit on a single backdrop.
/// Blur that strip once and bend it once, each pill about its own centre.
/// Scrolling family pills below the strip keep their independent clips.
class ChatHeaderGlass extends StatelessWidget {
  final Widget child;

  const ChatHeaderGlass({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final drawn = SurfaceBox.drawnOf(context, Surface.chatIslands);
    if (!drawn.glass || drawn.colour.a == 1) return child;
    if (EffectComposition.placed(drawn.effects)) Effects.load();
    return ListenableBuilder(
      listenable: Effects.ready,
      child: child,
      builder: (context, controls) {
        final (:run, :over) = EffectComposition.glassLayers(
          drawn.effects,
          drawn.colour,
          opaqueBackdrop: true,
          lensReady: Effects.lensReady,
        );
        if (run.length != 1) return controls!;
        final effect = run.single;
        final lens =
            effect.kind == EffectKind.refraction &&
            Effects.lensReady &&
            EffectComposition.hasShaderWork(effect);
        if (!lens && !EffectComposition.plainBlur(run)) return controls!;
        final sigma = effect.number(lens ? 'blurRadius' : 'radius');
        if (sigma <= 0) return controls!;
        return _Header(
          config: (
            source: ScrollGlass.of(context),
            lens: lens ? effect : null,
            sigma: sigma * Effects.headApart,
            ratio: MediaQuery.devicePixelRatioOf(context),
            ground: SurfaceBox.groundColourOf(context),
            width: MediaQuery.sizeOf(context).width,
            backdrop: BackdropGroup.of(context)?.backdropKey,
          ),
          child: _Coats(colours: over, child: controls!),
        );
      },
    );
  }

  static Widget? island(BuildContext context, Widget contents) {
    final coats = context.dependOnInheritedWidgetOfExactType<_Coats>();
    if (coats == null) return null;
    for (final colour in coats.colours.reversed) {
      contents = ColoredBox(color: colour, child: contents);
    }
    return _IslandBounds(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: contents,
      ),
    );
  }
}

class _Coats extends InheritedWidget {
  final List<Color> colours;
  const _Coats({required this.colours, required super.child});
  @override
  bool updateShouldNotify(_Coats old) => !listEquals(colours, old.colours);
}

class _IslandBounds extends SingleChildRenderObjectWidget {
  const _IslandBounds({required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => _Bounds();
}

class _Bounds extends RenderProxyBox {}

typedef _Glass = ({
  GlassSource? source,
  Effect? lens,
  double sigma,
  double ratio,
  Color ground,
  double width,
  BackdropKey? backdrop,
});

class _Header extends SingleChildRenderObjectWidget {
  final _Glass config;
  const _Header({required this.config, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeader(config);

  @override
  void updateRenderObject(BuildContext context, _RenderHeader renderObject) {
    if (renderObject.config == config) return;
    renderObject.config = config;
    renderObject.markNeedsPaint();
  }
}

class _RenderHeader extends RenderProxyBox {
  _Glass config;
  _RenderHeader(this.config);
  @override
  bool get alwaysNeedsCompositing => true;

  List<Rect>? _last;
  Effect? _lens;
  double? _ratio;
  late ImageFilter _filter;

  @override
  void paint(PaintingContext context, Offset offset) {
    final bounds = <Rect>[];
    final path = Path();
    final ratio = config.ratio;
    final transform = getTransformTo(null);
    void collect(RenderObject object) {
      if (object is _Bounds) {
        if (object.size.isEmpty) return;
        final local = MatrixUtils.transformRect(
          object.getTransformTo(this),
          Offset.zero & object.size,
        );
        path.addRRect(
          RRect.fromRectAndRadius(
            local,
            const Radius.circular(99),
          ).scaleRadii(),
        );
        final screen = MatrixUtils.transformRect(transform, local);
        bounds.add(
          Rect.fromLTRB(
            screen.left * ratio,
            screen.top * ratio,
            screen.right * ratio,
            screen.bottom * ratio,
          ),
        );
      } else {
        object.visitChildren(collect);
      }
    }

    visitChildren(collect);
    if (bounds.isNotEmpty) {
      final lens = config.lens;
      if (ProbeRows.enabled) {
        final top = localToGlobal(Offset.zero);
        context.addLayer(
          ProbeLayer((c) {
            c.save();
            c.clipPath(path.shift(offset));
            ProbeRows.strips.draw(
              c,
              offset,
              top,
              path.getBounds(),
              config.ground,
              config.width,
              config.sigma.round(),
              lens: lens,
              bounds: bounds,
              ratio: ratio,
            );
            c.restore();
          }),
        );
        super.paint(context, offset);
        return;
      }
      if (lens != null &&
          (_lens != lens || _ratio != ratio || !listEquals(bounds, _last))) {
        _last = bounds;
        _lens = config.lens;
        _ratio = ratio;
        _filter = Effects.sharedLens(lens, ratio, bounds);
      }
      final sigma = config.sigma;
      final source = config.source;
      if (source != null && sigma >= 6) {
        final origin = localToGlobal(Offset.zero) * ratio;
        final localBounds = [for (final r in bounds) r.shift(-origin)];
        context.pushClipPath(true, offset, path.getBounds(), path, (
          context,
          offset,
        ) {
          context.addLayer(
            GlassLayer(
              source,
              this,
              offset,
              sigma,
              [
                ImageFilter.blur(
                  sigmaX: sigma,
                  sigmaY: sigma,
                  tileMode: TileMode.mirror,
                ),
                if (lens != null) _filter,
              ],
              effect: lens,
              bounds: localBounds,
              ratio: ratio,
            ),
          );
        });
        super.paint(context, offset);
        return;
      }
      context.pushClipPath(true, offset, path.getBounds(), path, (
        context,
        offset,
      ) {
        context.addLayer(
          BackdropFilterLayer(
            filter: ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.mirror,
            ),
          )..backdropKey = config.backdrop,
        );
        if (lens != null) {
          context.addLayer(BackdropFilterLayer(filter: _filter));
        }
      });
    }
    super.paint(context, offset);
  }
}
