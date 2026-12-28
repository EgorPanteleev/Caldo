import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import 'glass.dart';
import 'keyboard_gap.dart';
import 'keyboard_lift.dart';
import 'keys_carry.dart';
import 'selection.dart';
import 'tick_off.dart';

/// How much of the foot of a screen the shell's tab bar floats over, and
/// the way between the bar and the screen's field.
///
/// The two screens with a field run their ground on under the bar, so the
/// day panel's grey does not stop at a band of black, and their field rests
/// in the bar's room rather than above it: it is drawn only while it is
/// being written in, brought up by the plus beside the bar ([foot]). The
/// field and the bar stacked one over the other at the foot of the screen
/// were two grey pills fighting over one place — "badly fit". Nothing above
/// the shell provides one — the form and the sheets are pushed over the bar
/// — so there it is nothing.
class BarRoom extends InheritedWidget {
  final double height;

  /// The part of [height] reserved for the system gesture indicator.
  final double gestureInset;

  /// Where a screen with a field hands the bar what its plus opens, and
  /// what stands in the bar's place for a moment; null on the screens with
  /// no field, and with the menu.
  final BarFoot? foot;

  const BarRoom({
    super.key,
    required this.height,
    this.gestureInset = 0,
    this.foot,
    required super.child,
  });

  /// The bar's pill, and the room around it.
  static const pill = 62.0;
  static const plus = 56.0;
  static const plusGap = 10.0;
  static const above = 4.0;
  static const below = 8.0;
  static const side = 12.0;

  /// The tabs stand further in than the field that takes their place:
  /// measured off another app's bar the user pointed at, a pill about
  /// nine tenths of the phone's width reads as a thing set on the screen,
  /// where one 12 points from either edge read as a band across it.
  static const tabsSide = 23.0;

  /// The rim round the tab bar, its plus, and the add field and its button
  /// ([AppPalette.rim], set on Surfaces' Outlines page).
  static Color rim(AppPalette p) => p.rim;

  static const rimWidth = 1.4;

  static BorderSide? tabOutline(AppPalette p, Look look) =>
      look.showTabBarOutline
      ? BorderSide(color: rim(p), width: rimWidth)
      : null;

  /// The tab bar's and its plus's own grey at the alpha it is built
  /// with: whole, or 60% over a blur ([Surface.fillAs]).
  static Color tint(AppPalette p) =>
      p.panelHi.withValues(alpha: Look.current.stockFillOf(Surface.bar));

  /// The height the bar takes at the foot of a screen, gaps included.
  static const room = above + pill + below;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BarRoom>()?.height ?? 0;

  static double gestureInsetOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BarRoom>()?.gestureInset ?? 0;

  static BarFoot? footOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BarRoom>()?.foot;

  @override
  bool updateShouldNotify(BarRoom oldWidget) =>
      oldWidget.height != height ||
      oldWidget.gestureInset != gestureInset ||
      oldWidget.foot != foot;
}

/// What a screen's field lends the tab bar: how to open the field and the
/// full form, which the plus does on a tap and a long press, and where the
/// screen's Undo and selection are offered, which then stand in the bar's
/// place as they stood in the field's.
class BarFoot extends ChangeNotifier {
  Object? _owner;
  VoidCallback? open;
  VoidCallback? form;
  UndoPlace? undo;
  Selection? selection;

  void attach(
    Object owner, {
    required VoidCallback open,
    required VoidCallback form,
    required UndoPlace? undo,
    required Selection? selection,
  }) {
    final changed =
        owner != _owner || undo != this.undo || selection != this.selection;
    _owner = owner;
    this.open = open;
    this.form = form;
    this.undo = undo;
    this.selection = selection;
    if (changed) _tell();
  }

  void detach(Object owner) {
    if (owner != _owner) return;
    _owner = null;
    open = null;
    form = null;
    undo = null;
    selection = null;
    _tell();
  }

  bool _disposed = false;

  /// After the frame: the field attaches while the screens are being built,
  /// and the bar is built beside them, not under them.
  void _tell() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!_disposed) notifyListeners();
  });

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A screen's add field resting in the tab bar's room, laid over the foot
/// of a screen that runs on under the bar — Schedule's and the calendar's,
/// one widget so the two cannot come to differ. When the keyboard comes up,
/// the tab bar's fade rides with the field, starting beside its top edge.
class FieldInBarRoom extends StatelessWidget {
  final Widget child;

  const FieldInBarRoom({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return KeyboardLift(
      // While Android carries the field on the keys, its picture is all
      // that is drawn of it, strip and all ([KeysCarry]).
      child: ValueListenableBuilder<bool>(
        valueListenable: KeyboardGap.instance.carried,
        builder: (context, carried, child) =>
            Opacity(opacity: carried ? 0 : 1, child: child),
        child: CarriedField(
          child: Stack(
            children: [
              Positioned.fill(
                child: ListenableBuilder(
                  listenable: KeyboardGap.instance.changes,
                  builder: (context, child) => KeyboardGap.up(context)
                      ? child!
                      : const SizedBox.shrink(),
                  child: EdgeFade(
                    surface: Surface.bar,
                    colour: BarRoom.tint(p),
                  ),
                ),
              ),
              child,
            ],
          ),
        ),
      ),
    );
  }
}
