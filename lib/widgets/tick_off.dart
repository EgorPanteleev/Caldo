import 'package:caldo_worker/models/task.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/task_provider.dart';
import 'notice_bar.dart';

/// Ticks [task] off, or takes its tick back, from a card — and when it was
/// ticked off, offers a moment to take that back.
///
/// The offer stands in the quick-add row of the screen the tick was made on
/// ([UndoScope], [UndoSlot]): for four seconds, or longer while a finger is
/// on it, the field and its button give way to it. Undo puts the task back
/// exactly as it was before the tap (`TaskProvider.restore`): not done, and
/// on its own date if it was a repeating task that had rolled on — ticking
/// it again would only have rolled it a second time. Taking a tick back by
/// tapping the tick needs no offer: it is already an undo.
void tickOff(BuildContext context, Task task) {
  final provider = context.read<TaskProvider>();
  final completing = !task.done;
  provider.toggleDone(task);
  if (!completing) return;
  offerUndo(context, task, onUndo: () => provider.restore(task));
}

/// Offers [onUndo] for a change just made to [task], in the same place and
/// for the same four seconds a tick's offer stands — a card put off to
/// another day is offered back this way. [icon] stands where a tick's
/// check mark does, to say what is being undone.
void offerUndo(
  BuildContext context,
  Task task, {
  required VoidCallback onUndo,
  IconData? icon,
}) {
  final place = UndoScope.placeOf(context);
  if (place == null) return;
  _undoRequest++;
  _showUndo(place._offer, _Offer(task: task, onUndo: onUndo, icon: icon));
}

/// Keep the screen's Undo place while the write moves the card away.
/// A later action or a switch to another screen retires the pending offer.
Future<void> offerUndoAfter<T>(
  BuildContext context,
  Task task, {
  required Future<T?> Function() change,
  required void Function(T) onUndo,
  required IconData icon,
}) async {
  final place = UndoScope.placeOf(context);
  final request = place == null ? null : ++_undoRequest;
  final committed = await change();
  if (committed == null ||
      place == null ||
      place._disposed ||
      request != _undoRequest) {
    return;
  }
  _showUndo(
    place._offer,
    _Offer(task: task, onUndo: () => onUndo(committed), icon: icon),
  );
}

void _showUndo(ValueNotifier<_Offer?> spot, _Offer offer) {
  // One offer at a time, whichever screen it stands on: the new one takes
  // the old one's place.
  _offered?.value = null;
  spot.value = offer;
  _offered = spot;
}

/// Where the offer standing now was made.
ValueNotifier<_Offer?>? _offered;
int _undoRequest = 0;

/// Takes back whatever offer is standing — for the tab bar, which is the
/// way off a screen, and leaves nothing of that screen's in its place.
void withdrawUndo() {
  _undoRequest++;
  _offered?.value = null;
}

class _Offer {
  final Task task;
  final VoidCallback onUndo;
  final IconData? icon;

  const _Offer({required this.task, required this.onUndo, this.icon});
}

/// The reach of a tick's offer: a tick made on a card under it is offered
/// back in the [UndoSlot] under it, and nowhere else. Each screen with a
/// quick-add field is one, and so is the day card, which is a dialog of its
/// own over the calendar.
class UndoScope extends StatefulWidget {
  final Widget child;

  const UndoScope({super.key, required this.child});

  /// Where the scope over [context] makes its offers, if there is one.
  static UndoPlace? placeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_UndoSpot>()?.place;

  @override
  State<UndoScope> createState() => _UndoScopeState();
}

/// Where a scope's offers are made, for an [UndoSlot] that is not under
/// it: the shell's tab bar, which a screen's offers stand in the place of.
class UndoPlace {
  final ValueNotifier<_Offer?> _offer;
  bool _disposed = false;

  UndoPlace._(this._offer);
}

class _UndoScopeState extends State<UndoScope> {
  final _offer = ValueNotifier<_Offer?>(null);
  late final place = UndoPlace._(_offer);

  @override
  void dispose() {
    if (_offered == _offer) _offered = null;
    place._disposed = true;
    _offer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _UndoSpot(offer: _offer, place: place, child: widget.child);
}

class _UndoSpot extends InheritedWidget {
  final ValueNotifier<_Offer?> offer;
  final UndoPlace place;

  const _UndoSpot({
    required this.offer,
    required this.place,
    required super.child,
  });

  @override
  bool updateShouldNotify(_UndoSpot old) => old.offer != offer;
}

/// The quick-add row, which gives its place to the offer for as long as it
/// stands, and gets it back after.
///
/// In the row's place rather than above it: floated over the field, as it
/// was, the bar was a second grey pill of the same height stacked on the
/// first, which read as two fields, and it cut across whatever card was
/// under it. Here there is only ever one thing at the foot of the screen.
/// What that costs is the field, for four seconds — so a tap anywhere on the
/// bar but Undo puts it away and opens the field ([onField]).
class UndoSlot extends StatefulWidget {
  final Widget child;
  final VoidCallback onField;

  /// The scope whose offers stand here, for a slot that is not under it;
  /// otherwise the one over the slot.
  final UndoPlace? place;

  const UndoSlot({
    super.key,
    required this.onField,
    this.place,
    required this.child,
  });

  @override
  State<UndoSlot> createState() => _UndoSlotState();
}

class _UndoSlotState extends State<UndoSlot>
    with SingleTickerProviderStateMixin {
  ValueNotifier<_Offer?>? _spot;

  /// The offer on show — kept after it has been withdrawn, for as long as
  /// it takes to fade.
  _Offer? _shown;

  late final _swap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 200),
  )..addStatusListener(_onSwap);

  late final _eased = CurvedAnimation(
    parent: _swap,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  /// How far the bar has been pulled towards being brushed off, from 0 at
  /// rest to 1 at the point where letting go throws it.
  final _away = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    // Made now, for the reason `SelectionSlot`'s are: a slot with no scope
    // to follow would first ask for them in `dispose`.
    _eased;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(UndoSlot old) {
    super.didUpdateWidget(old);
    if (old.place != widget.place) _follow();
  }

  void _follow() {
    final spot =
        widget.place?._offer ??
        context.getInheritedWidgetOfExactType<_UndoSpot>()?.offer;
    if (spot == _spot) return;
    _spot?.removeListener(_changed);
    _spot = spot?..addListener(_changed);
    // Another screen's slot, in the shell: whatever it has standing is
    // shown at once, and nothing is shown for one that has none.
    _shown = spot?.value;
    _away.value = 0;
    _swap.value = _shown == null ? 0 : 1;
  }

  void _changed() {
    final offer = _spot?.value;
    setState(() => _shown = offer ?? _shown);
    if (offer == null) {
      _swap.reverse();
    } else {
      _away.value = 0;
      _swap.forward();
    }
  }

  void _onSwap(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _spot?.value == null) {
      setState(() => _shown = null);
    }
  }

  void _withdraw(_Offer offer) {
    if (_spot?.value == offer) _spot!.value = null;
  }

  @override
  void dispose() {
    _spot?.removeListener(_changed);
    _away.dispose();
    _eased.dispose();
    _swap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final standing = _spot?.value != null;
    return Stack(
      children: [
        // Always first and always wrapped the same way, so the field keeps
        // its state — what is typed, and its hold on the keyboard — while
        // the offer stands over it.
        //
        // It comes back as the bar is pulled away, all of it by the point
        // where letting go would throw the bar: pulled off a blank strip, the
        // bar read as taking the field with it ("i dont see add task under
        // it when im moving undo bar").
        IgnorePointer(
          ignoring: standing,
          child: AnimatedBuilder(
            animation: Listenable.merge([_eased, _away]),
            builder: (context, child) => Opacity(
              opacity: 1 - _eased.value * (1 - _away.value),
              child: child,
            ),
            child: widget.child,
          ),
        ),
        if (shown != null)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: _spot?.value != shown,
              child: FadeTransition(
                opacity: _eased,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0, 0.18),
                    end: Offset.zero,
                  ).animate(_eased),
                  child: Center(
                    child: SizedBox(
                      height: NoticeBar.height,
                      child: NoticeBar(
                        key: ObjectKey(shown),
                        content: Text(
                          shown.task.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onUndo: shown.onUndo,
                        icon: shown.icon,
                        away: _away,
                        onGone: (_) => _withdraw(shown),
                        onTap: () {
                          _withdraw(shown);
                          widget.onField();
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Builds a task's card from [task] as it is shown right now
/// (`TaskProvider.shown`), and again whenever a tick moves on.
///
/// The card listens to the tick rather than to the provider, so drawing a
/// tick or crossing a card out rebuilds that card and nothing around it.
class AsShown extends StatefulWidget {
  final Task task;
  final Widget Function(BuildContext context, Task task) builder;

  const AsShown({super.key, required this.task, required this.builder});

  @override
  State<AsShown> createState() => _AsShownState();
}

class _AsShownState extends State<AsShown> {
  TaskProvider? _provider;
  int? _id;

  void _changed() => setState(() {});

  @override
  void dispose() {
    if (_id case final id?) _provider?.removeTickListener(id, _changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.select<TaskProvider, TaskProvider>((p) => p);
    final id = widget.task.id;
    if (_provider != provider || _id != id) {
      if (_id case final previous?) {
        _provider?.removeTickListener(previous, _changed);
      }
      _provider = provider;
      _id = id;
      if (id != null) provider.addTickListener(id, _changed);
    }
    return widget.builder(context, provider.shown(widget.task));
  }
}
