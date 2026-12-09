import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'surface_box.dart';
import 'surface_places.dart';

/// A row of folders as a messenger shows them (Telegram's, asked
/// 2026-12-09): one rounded track, faintly lighter than the head it lies
/// in, its tabs bare words scrolling inside it, the one on show on a
/// lighter pill. The groups over Schedule, the calendar and the board and
/// the projects over Agents are all this, so they look one.
///
/// The track is the fields' surface (`Surface.field`), drawn as Settings ›
/// Appearance › Fields shows it — its colour, its opacity, its effects —
/// and only built fainter: a colour mixed here from the palette left the
/// effects and the opacity out, so a look made of them showed one field
/// there and another track here.
class FolderTrack extends StatelessWidget {
  /// How far the picked pill stands in from the track's edge.
  static const inset = 4.0;

  /// The row of [FolderTab]s, scrolling sideways.
  final Widget child;

  /// Whether the track floats over a list rather than standing in a head,
  /// and so is laid on the ground, made whole: what passes under it is not
  /// to show through. Unless the fields are a glass: then it blurs what
  /// passes under as the bar does, as the look set on both asks for —
  /// laid on the ground it blurred the ground's flat colour alone, and the
  /// same look showed a frosted bar and a track hardly there.
  final bool onGround;

  const FolderTrack({super.key, required this.child, this.onGround = false});

  /// A tab's height: its words' at the text size in force, so a larger
  /// font is not cut off.
  static double tabHeightOf(BuildContext context) =>
      math.max(32.0, MediaQuery.textScalerOf(context).scale(14) * 1.3 + 12);

  /// The track's height, which a screen laying it over its contents has to
  /// leave room for.
  static double heightOf(BuildContext context) =>
      tabHeightOf(context) + 2 * inset;

  /// The track's tint as built, laid over whatever the head is: the chips'
  /// grey let half through, a step under the picked pill's whole. Once the
  /// fields' colour is set, it is drawn at the opacity set.
  static Color tintOf(AppPalette p) => p.field.withValues(alpha: 0.45);

  /// The one colour the track comes to over [ground], for what has to stand
  /// in for it — a group carried over its neighbours hides them with it.
  /// Near enough where the fields' effects are a noise or a glass.
  static Color colourOver(BuildContext context, Color ground) {
    final drawn = SurfaceBox.drawnOf(
      context,
      Surface.field,
      colour: tintOf(AppTheme.of(context)),
    );
    final colour = drawn.glass
        ? drawn.colour
        : Effects.fillOf(drawn.effects, drawn.colour) ?? drawn.colour;
    return Color.alphaBlend(colour, ground);
  }

  @override
  Widget build(BuildContext context) {
    final height = heightOf(context);
    final shape = BorderRadius.circular(height / 2);
    final tint = tintOf(AppTheme.of(context));
    Widget track = SurfaceBox(
      surface: Surface.field,
      colour: tint,
      radius: shape,
      // Tabs run out under the round ends rather than past them.
      child: ClipRRect(borderRadius: shape, child: child),
    );
    if (onGround &&
        !SurfaceBox.drawnOf(context, Surface.field, colour: tint).glass) {
      track = _OnGround(shape: shape, child: track);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(height: height, child: track),
    );
  }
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

/// [FolderTab]s across a [FolderTrack] from end to end while they fit
/// (asked 2026-12-09, as Telegram's are): each as wide as the next if the
/// widest fits so, else each its own width and the room left shared out;
/// past the track, each its own width, scrolling.
class FolderRow extends StatelessWidget {
  final List<Widget> children;

  const FolderRow({super.key, required this.children});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: FolderTrack.inset),
      child: _Spread(
        width: math.max(0, box.maxWidth - 2 * FolderTrack.inset),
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
    // Each laid out at its own width first (a tab's pill builds by its
    // constraints, so has no intrinsic width to ask), then again at its
    // share.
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

/// One folder in a [FolderTrack]: its words, after a dot in its colour if
/// it has one, with nothing under them — no outline, no fill — but on the
/// chips' surface (`Surface.chips`) while it is the one on show.
class FolderTab extends StatelessWidget {
  /// The words; none for the plus that makes a new one.
  final String? label;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  /// Said for the plus, which has no words of its own.
  final String? semanticLabel;

  const FolderTab({
    super.key,
    required String this.label,
    this.color,
    required this.selected,
    required this.onTap,
  }) : semanticLabel = null;

  /// The tab that makes a new folder: a plus and nothing else.
  const FolderTab.add({
    super.key,
    required this.onTap,
    required String this.semanticLabel,
  }) : label = null,
       color = null,
       selected = false;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final tab = Material(
      type: MaterialType.transparency,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: SizedBox(
          height: FolderTrack.tabHeightOf(context),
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
    return Semantics(
      selected: selected,
      button: true,
      // As wide as it is made, in a [FolderRow]; its own width in a list.
      child: LayoutBuilder(
        builder: (context, box) => Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.minWidth),
            child: selected
                ? PillSurface(surface: Surface.chips, child: tab)
                : tab,
          ),
        ),
      ),
    );
  }
}
