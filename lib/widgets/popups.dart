import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../theme/effects.dart';
import '../theme/look.dart';
import 'chat_bubble_frame.dart';
import 'keyboard_gap.dart';
import 'notice_bar.dart';
import 'popup_placement.dart';
import 'surface_box.dart';

/// Dialogs and menus use their Appearance surfaces and dim. The messenger
/// draws notices on the action bars' surface alongside task Undo.

/// Keep the current field connected to an open keyboard. Fields inside the
/// popup can still take focus. With the keyboard down, use the route default.
bool? popupRequestFocus(BuildContext context) =>
    View.of(context).viewInsets.bottom > 0 ||
        KeyboardGap.instance.covered.value > 0
    ? false
    : null;

/// A dialog, as `showDialog` shows one, with the dim behind it and an
/// `AlertDialog` or `Dialog` handed back by [builder] drawn on the popups'
/// surface ([asPopup]).
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color barrierColor = Colors.black54,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return navigator.push(
    _DialogRoute<T>(
      requestFocus: popupRequestFocus(context),
      context: context,
      builder: (context) => asPopup(context, builder(context)),
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      settings: routeSettings,
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    ),
  );
}

/// A sheet from the foot of the screen, as `showModalBottomSheet` shows
/// one, with the dim behind it. The sheet draws its own ground
/// (`PickerSheet`). Set [handlesKeyboard] if the sheet already lifts itself
/// above the keyboard, as the calendar day sheet does.
Future<T?> showDimmedSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color barrierColor = Colors.black54,
  bool isScrollControlled = false,
  bool enableDrag = true,
  bool dimEffects = true,
  bool handlesKeyboard = false,
  AnimationStyle motion = sheetMotion,
  BoxConstraints? constraints,
}) {
  final navigator = Navigator.of(context);
  final words = MaterialLocalizations.of(context);
  final requestFocus = popupRequestFocus(context);
  return navigator.push(
    _SheetRoute<T>(
      requestFocus: requestFocus,
      aboveKeyboard: requestFocus == false && !handlesKeyboard,
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: isScrollControlled,
      barrierLabel: words.scrimLabel,
      barrierOnTapHint: words.scrimOnTapHint(words.bottomSheetLabel),
      backgroundColor: Colors.transparent,
      constraints: constraints,
      modalBarrierColor: barrierColor,
      enableDrag: enableDrag,
      drawsDimEffects: dimEffects,
      sheetAnimationStyle: motion,
    ),
  );
}

/// How fast a sheet rises and falls: Material's quarter and fifth of a
/// second felt slow.
const sheetMotion = AnimationStyle(
  duration: Duration(milliseconds: 200),
  reverseDuration: Duration(milliseconds: 150),
);

/// Material starts fading in our single menu entry at 40% progress.
/// Reach that point early so the whole panel doesn't sit invisible.
const menuMotion = AnimationStyle(
  duration: Duration(milliseconds: 160),
  curve: Curves.easeOutQuart,
);

const _chatPopupOpening = Duration(milliseconds: 200);
const _chatPopupCorners = BorderRadius.all(Radius.circular(28));

Radius _islandRadius(Size size) => Radius.circular(size.shortestSide / 2);

RoundedRectangleBorder _chatMenuShape(PopupMenuThemeData theme) {
  final shape = theme.shape;
  return RoundedRectangleBorder(
    borderRadius: _chatPopupCorners,
    side: shape is OutlinedBorder ? shape.side : BorderSide.none,
  );
}

/// [dialog] on the popups' surface: an `AlertDialog`, as it lays itself
/// out, or a `Dialog`, with its fill made clear and the surface drawn in
/// its shape under what it holds. Anything else is handed back as it is.
Widget asPopup(BuildContext context, Widget dialog) => switch (dialog) {
  PopupDialog() => dialog,
  AlertDialog() => _onSurface(context, dialog.build(context) as Dialog),
  Dialog() => _onSurface(context, dialog),
  _ => dialog,
};

/// An `AlertDialog` on the popups' surface, for one not handed straight to
/// [showAppDialog] — built within another widget, or shown by a route of
/// its own.
class PopupDialog extends AlertDialog {
  const PopupDialog({
    super.key,
    super.title,
    super.content,
    super.actions,
    super.insetPadding,
    super.constraints,
    super.scrollable,
  });

  @override
  Widget build(BuildContext context) =>
      _onSurface(context, super.build(context) as Dialog);
}

Widget _onSurface(BuildContext context, Dialog dialog) {
  final theme = DialogTheme.of(context);
  final shape = dialog.shape ?? theme.shape;
  final radius = shape is RoundedRectangleBorder
      ? shape.borderRadius.resolve(Directionality.maybeOf(context))
      : BorderRadius.zero;
  return Dialog(
    key: dialog.key,
    // Clear, the surface drawn in its place; the shape kept for its rim.
    backgroundColor: Colors.transparent,
    elevation: dialog.elevation,
    shadowColor: dialog.shadowColor,
    surfaceTintColor: Colors.transparent,
    insetAnimationDuration: dialog.insetAnimationDuration,
    insetAnimationCurve: dialog.insetAnimationCurve,
    insetPadding: dialog.insetPadding,
    clipBehavior: dialog.clipBehavior,
    shape: shape,
    alignment: dialog.alignment,
    constraints: dialog.constraints,
    semanticsRole: dialog.semanticsRole,
    child: SurfaceBox(
      surface: Surface.popups,
      radius: radius,
      // A dialog was built in the panel's grey where a sheet is the
      // ground: kept until the popups' own are set.
      colour: dialog.backgroundColor ?? theme.backgroundColor,
      effects: const [],
      child: _Inked(child: dialog.child ?? const SizedBox.shrink()),
    ),
  );
}

/// A clear Material over a surface, so a button's ink is drawn over the
/// surface: on the Material under it, it would be hidden by its fill.
class _Inked extends StatelessWidget {
  final Widget child;

  const _Inked({required this.child});

  @override
  Widget build(BuildContext context) =>
      Material(type: MaterialType.transparency, child: child);
}

/// The dim behind a popup (Surface.dim): the colour the route was built
/// with until the dim's own is set; with effects drawn by
/// a [SurfaceBox] over the whole screen, fading in as the route does — a
/// blur there frosts the screen behind.
mixin _Dims<T> on ModalRoute<T> {
  /// The colour the route was built to dim with.
  Color? get builtDim;

  /// The effects it was built to dim with.
  List<Effect> get builtDimEffects => const [];
  bool get drawsDimEffects => true;

  SurfaceDrawn? get _dim {
    final context = navigator?.context;
    final built = builtDim;
    if (context == null || built == null) return null;
    return SurfaceBox.drawnOf(
      context,
      Surface.dim,
      colour: built,
      effects: builtDimEffects,
    );
  }

  /// The colour dimmed with: the dim's own, once set.
  Color? get dimColour => _dim?.colour ?? builtDim;

  @override
  Widget buildModalBarrier() {
    if (!drawsDimEffects) return super.buildModalBarrier();
    final dim = _dim;
    if (dim == null || dim.effects.isEmpty) {
      // A plain colour, as Flutter draws it.
      return super.buildModalBarrier();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: FadeTransition(
            opacity: animation!.drive(CurveTween(curve: barrierCurve)),
            child: SurfaceBox(
              surface: Surface.dim,
              colour: builtDim,
              effects: builtDimEffects,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        ModalBarrier(
          dismissible: barrierDismissible,
          semanticsLabel: barrierLabel,
          barrierSemanticsDismissible: semanticsDismissible,
        ),
      ],
    );
  }
}

class _DialogRoute<T> extends DialogRoute<T> with _Dims<T> {
  _DialogRoute({
    super.requestFocus,
    required super.context,
    required super.builder,
    super.themes,
    super.barrierColor,
    super.barrierDismissible,
    super.settings,
    super.traversalEdgeBehavior,
  }) : super(animationStyle: const AnimationStyle(curve: Curves.easeOutCubic));

  @override
  Color? get builtDim => super.barrierColor;

  @override
  Color? get barrierColor => dimColour;
}

class _SheetRoute<T> extends ModalBottomSheetRoute<T> with _Dims<T> {
  @override
  final bool drawsDimEffects;

  final bool aboveKeyboard;

  _SheetRoute({
    super.requestFocus,
    required this.aboveKeyboard,
    required super.builder,
    super.capturedThemes,
    required super.isScrollControlled,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.backgroundColor,
    super.constraints,
    super.modalBarrierColor,
    super.enableDrag,
    super.sheetAnimationStyle,
    required this.drawsDimEffects,
  });

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    Widget sheet(BuildContext context) =>
        super.buildPage(context, animation, secondaryAnimation);
    if (!aboveKeyboard) return sheet(context);
    // Apply the sheet's height limit in the remaining space. Fields inside
    // must not reserve a second gap for the same keyboard.
    return ListenableBuilder(
      listenable: KeyboardGap.instance.covered,
      builder: (context, child) => Padding(
        padding: EdgeInsets.only(bottom: KeyboardGap.coverageOf(context)),
        child: child,
      ),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: Builder(builder: sheet),
      ),
    );
  }

  @override
  Color? get builtDim => super.barrierColor;

  @override
  Color get barrierColor => dimColour!;
}

/// A popup route of the app's own ([PopupRoute]) with the dim behind it:
/// [builtDim] is what it was built to dim with.
abstract class DimmedPopupRoute<T> extends PopupRoute<T> with _Dims<T> {
  DimmedPopupRoute({
    super.settings,
    super.requestFocus,
    super.traversalEdgeBehavior,
    super.directionalTraversalEdgeBehavior,
  });

  @override
  Color? get barrierColor => dimColour;
}

/// A Material menu, as `showMenu` shows one, on the menus' surface.
Future<T?> showAppMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<PopupMenuEntry<T>> items,
}) {
  // Material positions menus using safe padding alone. While typing, use
  // the scrollable menu that also tracks the keyboard edge.
  if (popupRequestFocus(context) == false) {
    return showCornerMenu<T>(
      context: context,
      anchor: Offset(position.left, position.top) & Size.zero,
      items: items,
    );
  }
  return showMenu<T>(
    context: context,
    position: position,
    items: onMenuSurface(items),
    color: MenuOnSurface.color,
    menuPadding: MenuOnSurface.padding,
    clipBehavior: MenuOnSurface.clip,
    popUpAnimationStyle: menuMotion,
  );
}

/// Message actions beside the bubble at the global [position] of the tap.
Future<T?> showMessageMenu<T>({
  required BuildContext bubble,
  Offset? position,
  required List<PopupMenuEntry<T>> items,
  PopupMenuEntry<T>? reactions,
  bool alignRight = true,
}) {
  if (items.isEmpty && reactions == null) return Future.value();
  final navigator = Navigator.of(bubble);
  final box = bubble.findRenderObject()! as RenderBox;
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  final frame = bubble.findAncestorWidgetOfExactType<ChatBubbleFrame>();
  final outline =
      frame?.outline(box.size).shift(anchor.topLeft) ??
      (Path()
        ..addRRect(RRect.fromRectAndRadius(anchor, const Radius.circular(18))));
  return navigator.push(
    _MessageMenuRoute<T>(
      requestFocus: popupRequestFocus(bubble),
      anchor: anchor,
      tap: position == null ? anchor.center : overlay.globalToLocal(position),
      outline: outline,
      items: items,
      reactions: reactions,
      alignRight: alignRight,
      themes: InheritedTheme.capture(from: bubble, to: navigator.context),
      barrierLabel: MaterialLocalizations.of(bubble).menuDismissLabel,
      reduceMotion: MediaQuery.disableAnimationsOf(bubble),
    ),
  );
}

class _MessageMenuRoute<T> extends DimmedPopupRoute<T> {
  final Rect anchor;
  final Offset tap;
  final Path outline;
  final List<PopupMenuEntry<T>> items;
  final PopupMenuEntry<T>? reactions;
  final bool alignRight;
  final CapturedThemes themes;
  final bool reduceMotion;

  _MessageMenuRoute({
    super.requestFocus,
    required this.anchor,
    required this.tap,
    required this.outline,
    required this.items,
    required this.reactions,
    required this.alignRight,
    required this.themes,
    required this.barrierLabel,
    required this.reduceMotion,
  });

  @override
  final String barrierLabel;

  @override
  Color get builtDim => Colors.black54;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : _chatPopupOpening;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : menuMotion.duration!;

  // Keep the actual message bright, including photos and selectable text.
  // The whole screen still dismisses the menu, even inside the cutout.
  @override
  Widget buildModalBarrier() => Stack(
    fit: StackFit.expand,
    children: [
      ExcludeSemantics(
        child: IgnorePointer(
          child: ClipPath(
            clipper: _AroundMessage(outline),
            child: super.buildModalBarrier(),
          ),
        ),
      ),
      ModalBarrier(dismissible: true, semanticsLabel: barrierLabel),
    ],
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final insets = media.padding + media.viewInsets;
    final motion = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return themes.wrap(
      Builder(
        builder: (context) {
          final theme = PopupMenuTheme.of(context);
          Widget panel(List<PopupMenuEntry<T>> entries) => Material(
            type: MaterialType.card,
            color: Colors.transparent,
            elevation: theme.elevation ?? 8,
            shape: _chatMenuShape(theme),
            shadowColor: theme.shadowColor,
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              primary: false,
              child: _MenuSurface<T>(entries, radius: _chatPopupCorners),
            ),
          );
          // Keep the whole menu scrollable together in a very short window.
          final separate =
              reactions != null &&
              items.isNotEmpty &&
              media.size.height - insets.vertical >= 150;
          return Semantics(
            role: SemanticsRole.menu,
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: MaterialLocalizations.of(context).popupMenuLabel,
            child: Flow(
              clipBehavior: Clip.none,
              delegate: _MessageMenuLayout(
                anchor,
                tap,
                insets,
                separate,
                alignRight,
                motion,
              ),
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  textDirection: TextDirection.ltr,
                  crossAxisAlignment: alignRight
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.end,
                  children: [
                    if (separate) ...[
                      SizedBox(
                        height: PopupPlacement.reactionHeight,
                        width: double.infinity,
                        child: panel([reactions!]),
                      ),
                      const SizedBox(height: PopupPlacement.reactionGap),
                    ],
                    Flexible(
                      child: SizedBox(
                        width: PopupPlacement.messageWidth,
                        child: panel([if (!separate) ?reactions, ...items]),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AroundMessage extends CustomClipper<Path> {
  final Path outline;
  const _AroundMessage(this.outline);

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addPath(outline, Offset.zero);

  @override
  bool shouldReclip(_AroundMessage old) => outline != old.outline;
}

/// Transform the two panels as one retained child while the menu grows.
class _MessageMenuLayout extends FlowDelegate {
  final Rect anchor;
  final Offset tap;
  final EdgeInsets insets;
  final bool reactions;
  final bool alignRight;
  final Animation<double> motion;

  _MessageMenuLayout(
    this.anchor,
    this.tap,
    this.insets,
    this.reactions,
    this.alignRight,
    this.motion,
  ) : super(repaint: motion);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      PopupPlacement.messageMenuConstraints(
        constraints,
        insets,
        reactions: reactions,
      );

  @override
  void paintChildren(FlowPaintingContext context) {
    final child = context.getChildSize(0)!;
    final at = PopupPlacement.messageMenu(
      size: context.size,
      child: child,
      anchor: anchor,
      tap: tap,
      insets: insets,
      reactions: reactions,
      alignRight: alignRight,
    );
    final scale = 0.65 + 0.35 * motion.value;
    final pivot = alignRight
        ? child.centerRight(Offset.zero)
        : child.centerLeft(Offset.zero);
    final origin = at + pivot * (1 - scale);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(origin.dx, origin.dy, 0)
        ..scaleByDouble(scale, scale, 1, 1),
    );
  }

  @override
  bool shouldRelayout(_MessageMenuLayout old) =>
      insets != old.insets || reactions != old.reactions;

  @override
  bool shouldRepaint(_MessageMenuLayout old) =>
      anchor != old.anchor ||
      tap != old.tap ||
      alignRight != old.alignRight ||
      motion != old.motion;
}

/// A scrollable popup growing down from the island in the navigator overlay.
/// Use [matchAnchorRadius] when the island remains visible behind the popup.
Future<T?> showIslandPopup<T>({
  required BuildContext context,
  required Rect anchor,
  required Widget child,
  bool matchAnchorRadius = false,
  bool scrollsItself = false,
  Color? colour,
  List<Effect>? effects,
}) {
  final navigator = Navigator.of(context);
  final content = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  ).wrap(child);
  return navigator.push(
    _IslandPopupRoute<T>(
      requestFocus: popupRequestFocus(context),
      anchor: anchor,
      radius: matchAnchorRadius
          ? _islandRadius(anchor.size)
          : _chatPopupCorners.topLeft,
      content: SurfaceBox(
        surface: Surface.popups,
        colour: colour,
        effects: effects,
        child: _Inked(
          child: scrollsItself
              ? content
              : SingleChildScrollView(child: content),
        ),
      ),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    ),
  );
}

class _IslandPopupRoute<T> extends DimmedPopupRoute<T> {
  final Rect anchor;
  final Radius radius;
  final Widget content;
  final bool reduceMotion;

  _IslandPopupRoute({
    super.requestFocus,
    required this.anchor,
    required this.radius,
    required this.content,
    required this.barrierLabel,
    required this.reduceMotion,
  });

  @override
  final String barrierLabel;

  @override
  Color get builtDim => Colors.black54;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : _chatPopupOpening;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : sheetMotion.reverseDuration!;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return ListenableBuilder(
      listenable: KeyboardGap.instance.covered,
      builder: (context, _) => _popup(context, animation),
    );
  }

  Widget _popup(BuildContext context, Animation<double> animation) {
    final media = MediaQuery.of(context);
    final safe = media.viewPadding.copyWith(
      bottom: max(media.viewPadding.bottom, KeyboardGap.coverageOf(context)),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final bounds = PopupPlacement.islandPopup(
          size: box.biggest,
          anchor: anchor,
          safe: safe,
        );
        return Stack(
          children: [
            Positioned(
              top: bounds.top,
              left: bounds.left,
              width: bounds.width,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: bounds.height),
                child: ClipRRect(
                  clipper: IslandReveal(
                    anchor.shift(-bounds.topLeft),
                    animation.drive(CurveTween(curve: Curves.easeOutCubic)),
                    radius: radius,
                  ),
                  child: RepaintBoundary(child: content),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Reveals the full-size content through an opening that starts as the island.
/// The child keeps its layout throughout the transition.
class IslandReveal extends CustomClipper<RRect> {
  final Rect anchor;
  final Animation<double> progress;
  final Rect? Function()? closingBounds;
  final Radius radius;

  const IslandReveal(
    this.anchor,
    this.progress, {
    this.closingBounds,
    this.radius = Radius.zero,
  }) : super(reclip: progress);

  @override
  RRect getClip(Size size) {
    // When the page pops, the chat lays out again before the clip is
    // painted. It may have been covered when the window was resized.
    final island = closingBounds?.call() ?? anchor;
    return RRect.lerp(
      RRect.fromRectAndRadius(island, _islandRadius(island.size)),
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      progress.value,
    )!;
  }

  @override
  bool shouldReclip(IslandReveal old) =>
      anchor != old.anchor ||
      progress != old.progress ||
      radius != old.radius ||
      closingBounds != old.closingBounds;
}

/// A menu that opens from the pill at [anchor] into a rounded rectangle.
/// Its top right corner stays on the island's unless it needs room to fit.
/// Use [matchAnchorRadius] when the pill remains visible behind the menu.
/// [items] as in [showAppMenu], on the menus' surface; a tap on one pops
/// the menu with its value.
Future<T?> showCornerMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required List<PopupMenuEntry<T>> items,
  bool matchAnchorRadius = false,
}) {
  final navigator = Navigator.of(context);
  return navigator.push(
    _CornerMenuRoute<T>(
      requestFocus: popupRequestFocus(context),
      anchor: anchor,
      matchAnchorRadius: matchAnchorRadius,
      items: items,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: MaterialLocalizations.of(context).menuDismissLabel,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    ),
  );
}

class _CornerMenuRoute<T> extends PopupRoute<T> {
  final Rect anchor;
  final bool matchAnchorRadius;
  final List<PopupMenuEntry<T>> items;
  final CapturedThemes themes;
  final bool reduceMotion;

  _CornerMenuRoute({
    super.requestFocus,
    required this.anchor,
    required this.matchAnchorRadius,
    required this.items,
    required this.themes,
    required this.barrierLabel,
    required this.reduceMotion,
  });

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : _chatPopupOpening;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : menuMotion.duration!;

  @override
  Animation<double> createAnimation() => CurvedAnimation(
    parent: super.createAnimation(),
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final theme = PopupMenuTheme.of(context);
    final card = _chatMenuShape(theme);
    final motion = reduceMotion ? kAlwaysCompleteAnimation : animation;
    final clip = _CornerClip(anchor.size, motion, matchAnchorRadius);
    final media = MediaQuery.of(context);
    final padding = media.padding + media.viewInsets;
    return themes.wrap(
      MediaQuery.removePadding(
        context: context,
        removeTop: true,
        removeBottom: true,
        removeLeft: true,
        removeRight: true,
        child: Flow.unwrapped(
          clipBehavior: Clip.none,
          delegate: _CornerLayout(anchor, padding, motion),
          children: [
            CustomPaint(
              painter: _CornerShadow(
                clip,
                theme.shadowColor ?? Colors.black,
                theme.elevation ?? 8,
              ),
              foregroundPainter: _CornerRim(clip, card.side),
              child: ClipRRect(
                clipper: clip,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 112,
                    maxWidth: 280,
                  ),
                  child: IntrinsicWidth(
                    stepWidth: 56,
                    child: Semantics(
                      role: SemanticsRole.menu,
                      scopesRoute: true,
                      namesRoute: true,
                      explicitChildNodes: true,
                      label: MaterialLocalizations.of(context).popupMenuLabel,
                      child: SingleChildScrollView(
                        child: _MenuSurface<T>(
                          items,
                          radius: BorderRadius.zero,
                        ),
                      ),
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
}

/// Follow the island with the clip, shadow and rim. Keep the scroll view
/// at its final size so only the outline needs painting on each tick.
class _CornerClip extends CustomClipper<RRect> {
  final Size island;
  final Animation<double> motion;
  final bool matchAnchorRadius;

  _CornerClip(this.island, this.motion, this.matchAnchorRadius)
    : super(reclip: motion);

  @override
  RRect getClip(Size size) {
    final radius = _islandRadius(island);
    final start = RRect.fromRectAndRadius(
      Offset(size.width - island.width, 0) & island,
      radius,
    );
    final end = RRect.fromRectAndRadius(
      Offset.zero & size,
      matchAnchorRadius ? radius : _chatPopupCorners.topLeft,
    );
    return RRect.lerp(start, end, motion.value)!;
  }

  @override
  bool shouldReclip(_CornerClip old) =>
      island != old.island ||
      motion != old.motion ||
      matchAnchorRadius != old.matchAnchorRadius;
}

class _CornerShadow extends CustomPainter {
  final _CornerClip clip;
  final Color colour;
  final double elevation;

  _CornerShadow(this.clip, this.colour, this.elevation) : super(repaint: clip);

  @override
  void paint(Canvas canvas, Size size) {
    final depth = elevation * clip.motion.value;
    if (depth > 0) {
      canvas.drawShadow(
        Path()..addRRect(clip.getClip(size)),
        colour,
        depth,
        true,
      );
    }
  }

  @override
  bool hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_CornerShadow old) =>
      clip.shouldReclip(old.clip) ||
      colour != old.colour ||
      elevation != old.elevation;
}

class _CornerRim extends CustomPainter {
  final _CornerClip clip;
  final BorderSide side;

  _CornerRim(this.clip, this.side) : super(repaint: clip);

  @override
  void paint(Canvas canvas, Size size) {
    final rim = side.scale(clip.motion.value);
    if (rim.style == BorderStyle.none) return;
    final shape = clip.getClip(size);
    canvas.drawRRect(shape.deflate(rim.width / 2), rim.toPaint());
  }

  @override
  bool shouldRepaint(_CornerRim old) =>
      clip.shouldReclip(old.clip) || side != old.side;
}

class _CornerLayout extends FlowDelegate {
  final Rect anchor;
  final EdgeInsets padding;
  final Animation<double> motion;

  _CornerLayout(this.anchor, this.padding, this.motion)
    : super(repaint: motion);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      PopupPlacement.cornerMenuConstraints(constraints, padding);

  @override
  void paintChildren(FlowPaintingContext context) {
    final at = PopupPlacement.cornerMenu(
      size: context.size,
      child: context.getChildSize(0)!,
      anchor: anchor,
      padding: padding,
      progress: motion.value,
    );
    context.paintChild(
      0,
      transform: Matrix4.translationValues(at.dx, at.dy, 0),
    );
  }

  @override
  bool shouldRelayout(_CornerLayout old) => padding != old.padding;

  @override
  bool shouldRepaint(_CornerLayout old) =>
      anchor != old.anchor || motion != old.motion;
}

/// [items] as one entry of a Material menu (`showMenu`, `PopupMenuButton`)
/// drawn on the menus' surface. Shown with [MenuOnSurface]'s settings, the
/// menu's own fill clear and its padding inside the surface.
List<PopupMenuEntry<T>> onMenuSurface<T>(List<PopupMenuEntry<T>> items) => [
  _MenuSurface<T>(items),
];

/// What a Material menu on [onMenuSurface] is shown with: its own fill
/// clear, no padding of its own, and cut to its shape as it opens, which
/// the surface, standing whole from the start, would otherwise show past.
abstract final class MenuOnSurface {
  static const color = Colors.transparent;
  static const padding = EdgeInsets.zero;
  static const clip = Clip.antiAlias;
}

class _MenuSurface<T> extends PopupMenuEntry<T> {
  final List<PopupMenuEntry<T>> items;

  final BorderRadius? radius;

  const _MenuSurface(this.items, {this.radius});

  @override
  double get height => items.fold(0.0, (all, item) => all + item.height);

  @override
  bool represents(T? value) => items.any((item) => item.represents(value));

  @override
  State<_MenuSurface<T>> createState() => _MenuSurfaceState<T>();
}

class _MenuSurfaceState<T> extends State<_MenuSurface<T>> {
  @override
  Widget build(BuildContext context) {
    final theme = PopupMenuTheme.of(context);
    final shape = theme.shape;
    return SurfaceBox(
      surface: Surface.menus,
      radius:
          widget.radius ??
          (shape is RoundedRectangleBorder
              ? shape.borderRadius.resolve(Directionality.maybeOf(context))
              : BorderRadius.zero),
      colour: theme.color,
      child: _Inked(
        child: Padding(
          // The menu's own, as built.
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: widget.items,
          ),
        ),
      ),
    );
  }
}

/// A notice whose leading mark is known at the call site. A null icon
/// uses the same check mark as completing a task.
class Notice extends SnackBar {
  final IconData? icon;

  Notice(String text, {super.key, required this.icon})
    : super(content: Text(text));
}

/// Placed over the navigator so every screen shares the same notice queue.
class AppMessenger extends ScaffoldMessenger {
  const AppMessenger({super.key, required super.child});

  @override
  ScaffoldMessengerState createState() => _AppMessengerState();
}

class _AppMessengerState extends ScaffoldMessengerState {
  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    // Let Scaffold queue, position and announce the notice. NoticeBar owns
    // both the timer and the drag so a resting finger can pause the tint
    // and expiry together. A late fling must never retire the next notice.
    var closed = false;
    void finish(SnackBarClosedReason reason) {
      if (!mounted || closed) return;
      closed = true;
      if (reason == SnackBarClosedReason.swipe) {
        removeCurrentSnackBar(reason: reason);
      } else {
        hideCurrentSnackBar(reason: reason);
      }
    }

    final controller = super.showSnackBar(
      SnackBar(
        key: snackBar.key,
        content: NoticeBar(
          content: snackBar.content,
          icon: snackBar is Notice ? snackBar.icon : Icons.info_outline_rounded,
          duration: snackBar.persist ? null : snackBar.duration,
          onGone: finish,
          trailing: snackBar.action != null || snackBar.showCloseIcon == true
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ?snackBar.action,
                    if (snackBar.showCloseIcon == true)
                      CloseButton(
                        color: snackBar.closeIconColor,
                        onPressed: () => finish(SnackBarClosedReason.dismiss),
                      ),
                  ],
                )
              : null,
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        margin:
            snackBar.margin ??
            (snackBar.width == null
                ? const EdgeInsets.fromLTRB(23, 5, 23, 13)
                : null),
        padding: EdgeInsets.zero,
        width: snackBar.width,
        behavior: SnackBarBehavior.floating,
        onVisible: snackBar.onVisible,
        dismissDirection: DismissDirection.none,
        clipBehavior: Clip.none,
        persist: true,
      ),
      snackBarAnimationStyle: snackBarAnimationStyle,
    );
    controller.closed.then((_) => closed = true);
    return controller;
  }
}

/// [built], the colour a place was built in, while [surface]'s own is not
/// set, else null for the surface's own: for a place built in a colour
/// other than its surface's palette colour — the add field's menu in the
/// field's grey among menus in the raised one. Handed a colour, a surface
/// that lays its own over the palette ([Surface.owns]) takes it for the
/// palette's, with its own in it already, and would keep the field's grey.
Color? builtUnlessSet(BuildContext context, Surface surface, Color built) =>
    Look.current.colourOf(surface, Theme.of(context).brightness) == null
    ? built
    : null;
