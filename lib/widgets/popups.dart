import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../theme/effects.dart';
import '../theme/look.dart';
import 'surface_box.dart';

/// What rises over a screen drawn as Settings › Appearance › Surfaces has
/// the popups (dialogs), the menus and notices (menus, snack bars) and the
/// dim behind them: each Material's own fill made clear and a [SurfaceBox]
/// drawn in its place, so a glass shows what is under it. Out of the box
/// each is what it was: a dialog in the panel's grey, a menu and a snack
/// bar in the raised grey, black laid over the screen behind.
///
/// Done here, in the routes and the messenger, rather than at each of the
/// thirty-odd dialogs and sixty snack bars: those are left as they were
/// written, an `AlertDialog` and a `SnackBar`, and only the call that shows
/// a dialog is [showAppDialog] in place of `showDialog`.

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
/// (`PickerSheet`).
Future<T?> showDimmedSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color barrierColor = Colors.black54,
  bool isScrollControlled = false,
  bool enableDrag = true,
  bool dimEffects = true,
  AnimationStyle motion = sheetMotion,
  BoxConstraints? constraints,
}) {
  final navigator = Navigator.of(context);
  final words = MaterialLocalizations.of(context);
  return navigator.push(
    _SheetRoute<T>(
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

/// How fast a menu opens and closes, in place of Material's 300ms: 160ms
/// both ways. Flutter 3.38's menu route takes one duration for both and
/// passes a reverse one over; closing, it holds the menu whole for the
/// first third, then fades it out.
const menuMotion = AnimationStyle(duration: Duration(milliseconds: 160));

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
    required super.context,
    required super.builder,
    super.themes,
    super.barrierColor,
    super.barrierDismissible,
    super.settings,
    super.traversalEdgeBehavior,
  });

  @override
  Color? get builtDim => super.barrierColor;

  @override
  Color? get barrierColor => dimColour;
}

class _SheetRoute<T> extends ModalBottomSheetRoute<T> with _Dims<T> {
  @override
  final bool drawsDimEffects;

  _SheetRoute({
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
}) => showMenu<T>(
  context: context,
  position: position,
  items: onMenuSurface(items),
  color: MenuOnSurface.color,
  menuPadding: MenuOnSurface.padding,
  clipBehavior: MenuOnSurface.clip,
  popUpAnimationStyle: menuMotion,
);

/// Message actions beside their bubble, with room above it when it is
/// near the foot of the chat.
Future<T?> showMessageMenu<T>({
  required BuildContext bubble,
  required List<PopupMenuEntry<T>> items,
  bool alignRight = true,
}) {
  final navigator = Navigator.of(bubble);
  final box = bubble.findRenderObject()! as RenderBox;
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  return navigator.push(
    _MessageMenuRoute<T>(
      anchor: anchor,
      items: items,
      alignRight: alignRight,
      themes: InheritedTheme.capture(from: bubble, to: navigator.context),
      barrierLabel: MaterialLocalizations.of(bubble).menuDismissLabel,
      reduceMotion: MediaQuery.disableAnimationsOf(bubble),
    ),
  );
}

class _MessageMenuRoute<T> extends DimmedPopupRoute<T> {
  final Rect anchor;
  final List<PopupMenuEntry<T>> items;
  final bool alignRight;
  final CapturedThemes themes;
  final bool reduceMotion;

  _MessageMenuRoute({
    required this.anchor,
    required this.items,
    required this.alignRight,
    required this.themes,
    required this.barrierLabel,
    required this.reduceMotion,
  });

  @override
  final String barrierLabel;

  @override
  Color get builtDim => Colors.black26;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : menuMotion.duration!;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final insets = media.padding + media.viewInsets;
    return themes.wrap(
      Builder(
        builder: (context) {
          final theme = PopupMenuTheme.of(context);
          return AnimatedBuilder(
            animation: animation,
            builder: (context, child) => CustomSingleChildLayout(
              delegate: _MessageMenuLayout(
                anchor,
                insets,
                Curves.easeOutCubic.transform(animation.value),
                alignRight,
              ),
              child: child,
            ),
            child: Semantics(
              role: SemanticsRole.menu,
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: MaterialLocalizations.of(context).popupMenuLabel,
              child: Material(
                type: MaterialType.card,
                color: Colors.transparent,
                elevation: theme.elevation ?? 8,
                shape: theme.shape,
                shadowColor: theme.shadowColor,
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(child: _MenuSurface<T>(items)),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MessageMenuLayout extends SingleChildLayoutDelegate {
  final Rect anchor;
  final EdgeInsets insets;
  final double progress;
  final bool alignRight;

  _MessageMenuLayout(this.anchor, this.insets, this.progress, this.alignRight);

  EdgeInsets get _margins => insets + const EdgeInsets.all(8);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final room = constraints.deflate(_margins);
    return BoxConstraints.tightFor(
      width: math.min(216, room.maxWidth),
    ).copyWith(maxHeight: room.maxHeight, minHeight: 0);
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    final margins = _margins;
    final right = math.max(
      margins.left,
      size.width - margins.right - child.width,
    );
    final bottom = math.max(
      margins.top,
      size.height - margins.bottom - child.height,
    );
    final below = anchor.bottom + 6;
    final above = anchor.top - 6 - child.height;
    final opensBelow = below <= bottom || above < margins.top;
    final y =
        (opensBelow ? below : above) + (opensBelow ? -8 : 8) * (1 - progress);
    return Offset(
      (alignRight ? anchor.right - child.width : anchor.left).clamp(
        margins.left,
        right,
      ),
      y.clamp(margins.top, bottom),
    );
  }

  @override
  bool shouldRelayout(_MessageMenuLayout old) =>
      anchor != old.anchor ||
      insets != old.insets ||
      progress != old.progress ||
      alignRight != old.alignRight;
}

/// A scrollable popup growing down from the island in the navigator overlay.
Future<T?> showIslandPopup<T>({
  required BuildContext context,
  required Rect anchor,
  required Widget child,
}) {
  final navigator = Navigator.of(context);
  return navigator.push(
    _IslandPopupRoute<T>(
      anchor: anchor,
      content: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ).wrap(child),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    ),
  );
}

class _IslandPopupRoute<T> extends DimmedPopupRoute<T> {
  final Rect anchor;
  final Widget content;
  final bool reduceMotion;

  _IslandPopupRoute({
    required this.anchor,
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
      reduceMotion ? Duration.zero : sheetMotion.duration!;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : sheetMotion.reverseDuration!;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final safe = MediaQuery.viewPaddingOf(context);
    const radius = Radius.circular(20);
    return LayoutBuilder(
      builder: (context, box) {
        final bottom = safe.bottom + 8;
        final available = math.max(0.0, box.maxHeight - safe.top - bottom);
        // Keep enough room to scroll if the window was shortened.
        final top = anchor.top
            .clamp(safe.top, safe.top + math.max(0.0, available - 96))
            .toDouble();
        final availableWidth = math.max(
          0.0,
          box.maxWidth - safe.horizontal - 16,
        );
        final width = math.min(anchor.width, availableWidth);
        final minLeft = safe.left + 8;
        // Fit the popup before positioning it in case the anchor has moved
        // off-screen while the window was resized.
        final left = anchor.left
            .clamp(minLeft, minLeft + (availableWidth - width))
            .toDouble();
        return Stack(
          children: [
            Positioned(
              top: top,
              left: left,
              width: width,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: math.max(0.0, box.maxHeight - top - bottom),
                ),
                child: AnimatedBuilder(
                  animation: animation,
                  builder: (context, child) => ClipRRect(
                    clipper: IslandReveal(
                      anchor.shift(Offset(-left, -top)),
                      Curves.easeOutCubic.transform(animation.value),
                      radius: radius,
                    ),
                    child: child,
                  ),
                  child: SurfaceBox(
                    surface: Surface.popups,
                    child: _Inked(child: SingleChildScrollView(child: content)),
                  ),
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
  final double progress;
  final Rect? Function()? closingBounds;
  final Radius radius;

  const IslandReveal(
    this.anchor,
    this.progress, {
    this.closingBounds,
    this.radius = Radius.zero,
  });

  @override
  RRect getClip(Size size) {
    // When the page pops, the chat lays out again before the clip is
    // painted. It may have been covered when the window was resized.
    final island = closingBounds?.call() ?? anchor;
    return RRect.lerp(
      RRect.fromRectAndRadius(island, Radius.circular(island.shortestSide / 2)),
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      progress,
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
/// [items] as in [showAppMenu], on the menus' surface; a tap on one pops
/// the menu with its value.
Future<T?> showCornerMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required List<PopupMenuEntry<T>> items,
}) {
  final navigator = Navigator.of(context);
  return navigator.push(
    _CornerMenuRoute<T>(
      anchor: anchor,
      items: items,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: MaterialLocalizations.of(context).menuDismissLabel,
    ),
  );
}

class _CornerMenuRoute<T> extends PopupRoute<T> {
  final Rect anchor;
  final List<PopupMenuEntry<T>> items;
  final CapturedThemes themes;

  _CornerMenuRoute({
    required this.anchor,
    required this.items,
    required this.themes,
    required this.barrierLabel,
  });

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => menuMotion.duration!;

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
    final shape = theme.shape;
    final card = shape is RoundedRectangleBorder
        ? shape
        : const RoundedRectangleBorder();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final padding = MediaQuery.paddingOf(context);
    return themes.wrap(
      MediaQuery.removePadding(
        context: context,
        removeTop: true,
        removeBottom: true,
        removeLeft: true,
        removeRight: true,
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            final progress = reduceMotion ? 1.0 : animation.value;
            return CustomSingleChildLayout(
              delegate: _CornerLayout(anchor, padding, progress),
              child: Material(
                color: Colors.transparent,
                type: MaterialType.card,
                shape: progress == 1
                    ? shape
                    : _CornerMenuShape(anchor.size, card, progress),
                elevation: (theme.elevation ?? 8) * progress,
                shadowColor: theme.shadowColor,
                surfaceTintColor: Colors.transparent,
                animationDuration: Duration.zero,
                clipBehavior: Clip.antiAlias,
                child: child,
              ),
            );
          },
          // Keep the content laid out at its final size as the shape grows.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 112, maxWidth: 280),
            child: IntrinsicWidth(
              stepWidth: 56,
              child: Semantics(
                role: SemanticsRole.menu,
                scopesRoute: true,
                namesRoute: true,
                explicitChildNodes: true,
                label: MaterialLocalizations.of(context).popupMenuLabel,
                child: SingleChildScrollView(
                  child: _MenuSurface<T>(items, clipToShape: false),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The material's outline moves while its contents keep their layout.
class _CornerMenuShape extends ShapeBorder {
  final Size island;
  final RoundedRectangleBorder card;
  final double progress;

  const _CornerMenuShape(this.island, this.card, this.progress);

  Rect _bounds(Rect rect) => Rect.lerp(
    Rect.fromLTWH(
      rect.right - island.width,
      rect.top,
      island.width,
      island.height,
    ),
    rect,
    progress,
  )!;

  RoundedRectangleBorder get _shape => RoundedRectangleBorder(
    borderRadius: BorderRadiusGeometry.lerp(
      BorderRadius.circular(island.shortestSide / 2),
      card.borderRadius,
      progress,
    )!,
    side: card.side.scale(progress),
  );

  @override
  EdgeInsetsGeometry get dimensions => _shape.dimensions;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      _shape.getOuterPath(_bounds(rect), textDirection: textDirection);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _shape.getInnerPath(_bounds(rect), textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
      _shape.paint(canvas, _bounds(rect), textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => _CornerMenuShape(
    island,
    card.scale(t) as RoundedRectangleBorder,
    progress,
  );
}

/// A menu's top right corner on its anchor's, kept on the screen clear of
/// its sides and foot and below the status bar.
class _CornerLayout extends SingleChildLayoutDelegate {
  final Rect anchor;
  final EdgeInsets padding;

  final double progress;

  _CornerLayout(this.anchor, this.padding, this.progress);

  static const _edge = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        (padding + const EdgeInsets.all(_edge)).deflateSize(
          constraints.biggest,
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size child) {
    final left = padding.left + _edge;
    // Only clear of the status bar: a head's islands stand closer to it
    // than the sides' margin.
    final top = padding.top;
    final x = (anchor.right - child.width).clamp(
      left,
      math.max(left, size.width - padding.right - _edge - child.width),
    );
    final y = anchor.top.clamp(
      top,
      math.max(top, size.height - padding.bottom - _edge - child.height),
    );
    return Offset.lerp(
      Offset(anchor.right - child.width, anchor.top),
      Offset(x.toDouble(), y.toDouble()),
      progress,
    )!;
  }

  @override
  bool shouldRelayout(_CornerLayout old) =>
      anchor != old.anchor ||
      padding != old.padding ||
      progress != old.progress;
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

  final bool clipToShape;

  const _MenuSurface(this.items, {this.clipToShape = true});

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
      radius: widget.clipToShape && shape is RoundedRectangleBorder
          ? shape.borderRadius.resolve(Directionality.maybeOf(context))
          : BorderRadius.zero,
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

/// The app's messenger, which shows each snack bar on the menus' surface.
/// Put in over the navigator, so it is the one every screen finds.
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
  }) => super.showSnackBar(
    _onSurface(snackBar),
    snackBarAnimationStyle: snackBarAnimationStyle,
  );

  /// [bar] with its fill clear and the menus' surface under its words, in
  /// its shape, padded as it pads them. One with an action or a close
  /// button lays those out beside its words, which the surface would not
  /// reach: it is left as it is.
  SnackBar _onSurface(SnackBar bar) {
    if (bar.action != null || (bar.showCloseIcon ?? false)) return bar;
    final theme = Theme.of(context).snackBarTheme;
    final shape = bar.shape ?? theme.shape;
    final radius = shape is RoundedRectangleBorder
        ? shape.borderRadius.resolve(Directionality.maybeOf(context))
        : BorderRadius.zero;
    return SnackBar(
      key: bar.key,
      content: SurfaceBox(
        surface: Surface.menus,
        radius: radius,
        colour: bar.backgroundColor ?? theme.backgroundColor,
        child: _Inked(
          child: Padding(
            // A snack bar's own, as built: 16 at the sides and 14 above and
            // below a line, or what it was given, which it takes whole.
            padding: bar.padding ?? const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: bar.content,
          ),
        ),
      ),
      backgroundColor: Colors.transparent,
      elevation: bar.elevation,
      margin: bar.margin,
      padding: EdgeInsets.zero,
      width: bar.width,
      shape: shape,
      hitTestBehavior: bar.hitTestBehavior,
      behavior: bar.behavior,
      duration: bar.duration,
      animation: bar.animation,
      onVisible: bar.onVisible,
      dismissDirection: bar.dismissDirection,
      clipBehavior: bar.clipBehavior,
      persist: bar.persist,
    );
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
