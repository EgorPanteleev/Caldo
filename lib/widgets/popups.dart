import 'package:flutter/material.dart';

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
      sheetAnimationStyle: sheetMotion,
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

  const _MenuSurface(this.items);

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
      radius: shape is RoundedRectangleBorder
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
