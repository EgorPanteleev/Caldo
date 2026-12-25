import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/tweaks.dart';
import 'keyboard_motion.dart';

/// Native field-picture lifecycle during a keyboard slide.
const keyboardCarryChannel = MethodChannel('caldo/carry');

/// Flutter may still have the last inset of an interrupted animation when
/// Android reports the keyboard hidden. That changes the lift even if the
/// last native height was already zero.
class _Coverage extends ValueNotifier<double> {
  _Coverage() : super(0);

  bool hidden = false;

  void report(double reach, {bool hidden = false}) {
    final changed = this.hidden != hidden;
    this.hidden = hidden;
    if (changed && reach == value) {
      notifyListeners();
    } else {
      value = reach;
    }
  }
}

/// Where the keyboard is, as Android measures it, kept beside what
/// `MediaQuery` says. A confirmed dismissal clears both readings.
///
/// `viewInsets.bottom` is not one measurement. On a window drawn edge to
/// edge it leaves the system bar strip at the foot of the screen out of a
/// slide's animated values and puts it back at the end — and *which* slides
/// leave it out varies: opening the field, closing it and opening it again
/// quickly produced one of each. Measured off a phone recording, the field
/// sat 17px from the keys on the first opening and 62px on the second.
///
/// Correcting a number whose meaning changes needs something saying which
/// meaning is in force, and that was tried: the activity reported what was
/// missing while an animation was running. It is a race — the flag comes
/// down one channel and the number down another — and it showed as the bar
/// sitting a strip too high for the whole of every other opening, but only
/// when the field was opened and closed quickly, which is exactly when two
/// slides overlap.
///
/// So the activity reports where the keyboard is instead (`MainActivity`),
/// which cannot disagree with itself, and the two are reconciled by taking
/// whichever says the visible keys reach further. That way neither a platform
/// message that arrives a frame late nor an inset that is a strip short can
/// put the bar over the keyboard; the worst either can do is hold it where
/// the keys were a frame ago.
///
/// Except in a slide, where `viewInsets` is a frame behind and taking the
/// further of the two held the field over the keys on every closing. There
/// Android's report is followed alone ([sliding]) — and not as it lands,
/// but read off the slide's own clock at each frame's vsync ([KeyboardMotion]).
class KeyboardGap {
  KeyboardGap._();

  static final instance = KeyboardGap._();

  static const _channel = EventChannel('caldo/ime');

  /// How far the keys reach into the window, in logical pixels, as Android
  /// last reported it. Zero while the keyboard is away, and zero always on
  /// a platform that never reports — an Android older than 11, or a test —
  /// where `MediaQuery` is left to say it alone, as it did before any of
  /// this.
  final _coverage = _Coverage();
  ValueNotifier<double> get covered => _coverage;

  /// What Android reported it from, for the numbers on screen: the raw IME
  /// inset, the navigation bar, and how much of the display it takes this
  /// window to sit above.
  final ValueNotifier<String> raw = ValueNotifier<String>('');

  /// Whether [covered] is from the middle of a slide. Then it is followed
  /// alone: `viewInsets` is where the keys were, and taking the further of
  /// the two held the field over them on every closing.
  bool sliding = false;

  final _motion = KeyboardMotion();

  /// Whether a frame is booked to sample [_motion].
  bool _booked = false;

  /// How [covered] came by its number, for the recordings: 'clock' off a
  /// slide's own clock, 'carried' on from its last two reports, 'reported'
  /// as a message last said.
  String how = 'reported';

  /// Whether Android can carry the field in the bar's room on the keys
  /// itself (`KeysCarry`), as it says in its reports.
  bool carries = false;

  /// Whether Android is carrying the field on the keys for a slide: from
  /// the moment one is prepared until it is over. Flutter's own field is
  /// left undrawn meanwhile, and drawn again where it comes to rest.
  final ValueNotifier<bool> carried = ValueNotifier<bool>(false);

  /// Whether a field is being brought up and the keys asked for, while
  /// they have not come: the field is drawn open in the bar's place, the
  /// bar put away, as if they were up (`FieldCarry.raise`).
  final ValueNotifier<bool> raising = ValueNotifier<bool>(false);
  Timer? _raised;

  /// The keys are about to be asked for. If they have not come within a
  /// second — a keyboard plugged in, say — the bar comes back.
  void raise() {
    raising.value = true;
    _raised?.cancel();
    _raised = Timer(const Duration(seconds: 1), _stopRaising);
  }

  void _stopRaising() {
    _raised?.cancel();
    raising.value = false;
  }

  StreamSubscription<dynamic>? _sub;

  void listen() {
    if (_sub != null) return;
    _sub = _channel.receiveBroadcastStream().listen(
      take,
      // Nothing to do but carry on with Flutter's number, which is what the
      // app ran on before and is right wherever this cannot be reported.
      onError: (_) => take(0),
    );
  }

  /// One report from Android.
  @visibleForTesting
  void take(Object? value) {
    if (value is num) {
      _motion.rest();
      sliding = false;
      how = 'reported';
      _coverage.report(value.toDouble());
    } else if (value is Map) {
      // Android is taking the field onto the keys for the slide that is
      // about to start: Flutter's copy is left undrawn until it is over.
      if (value.containsKey('carry')) {
        carried.value = value['carry'] == true;
        return;
      }
      if (value['carries'] == true) carries = true;
      final moving = value['sliding'] == true;
      final hidden = !moving && value['visible'] == false;
      final reach = hidden ? 0.0 : (value['reach'] as num).toDouble();
      if (!moving) {
        if (reach > 0 || carried.value) _stopRaising();
        // At rest: the field is drawn where it now is, and once that is
        // on its way to the screen Android puts its picture away.
        if (carried.value) {
          carried.value = false;
          SchedulerBinding.instance.addPostFrameCallback(
            (_) => keyboardCarryChannel
                .invokeMethod<void>('drawn')
                .catchError((_) {}),
          );
          SchedulerBinding.instance.ensureVisualUpdate();
        }
      }
      raw.value =
          'ime ${(value['ime'] as num).toStringAsFixed(1)} '
          'nav ${(value['nav'] as num).toStringAsFixed(1)} '
          'below ${(value['below'] as num).toStringAsFixed(1)}';
      // Before the number, so whoever it wakes reads the two together.
      sliding = moving;
      final at = value['at'];
      if (!sliding || at is! num) {
        _motion.rest();
        how = 'reported';
        _coverage.report(reach, hidden: hidden);
        return;
      }
      how = _motion.follow(value, at: at.toInt(), reach: reach);
      // The frame this report belongs to has already begun, most likely,
      // and was placed as things then stood; from the next on, it is
      // placed as this report says.
      _book();
    }
  }

  void _book() {
    if (_booked) return;
    _booked = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _booked = false;
      final frame = _motion.at(
        SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds,
        leadOpen: Tweaks.keysLeadOpen,
        leadClose: Tweaks.keysLeadClose,
      );
      if (frame == null) return;
      final (reach, done) = frame;
      _coverage.report(reach);
      // Past its end it holds there until the slide's own end is
      // reported, which puts the window's insets in its place.
      if (!done) _book();
    });
  }

  /// The add fields being written in, on a desktop, and whether any is.
  ///
  /// A desktop has no keyboard to come up, and "the keys are up" is what
  /// the tab bar, the field in its room and the groups above it all go by:
  /// the bar is put away and the field drawn in its place while they are.
  /// What stands for it there is the field holding the focus — the plus
  /// gives it that, and Enter, Escape or a click anywhere else takes it
  /// away. Nothing sets this on a phone, where the keys speak for
  /// themselves.
  final ValueNotifier<bool> writing = ValueNotifier<bool>(false);
  final Set<Object> _writers = {};

  void write(Object field, bool on) {
    if (!(on ? _writers.add(field) : _writers.remove(field))) return;
    // A field taken out of the tree lets go while the tree is locked, and
    // those who listen rebuild.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => writing.value = _writers.isNotEmpty,
      );
    } else {
      writing.value = _writers.isNotEmpty;
    }
  }

  /// What changes when [up] does.
  late final Listenable changes = Listenable.merge([covered, writing, raising]);

  /// Whether the keyboard is up — or, with none to come up, whether an add
  /// field is being written in, or about to be with the keys asked for.
  static bool up(BuildContext context) =>
      instance.writing.value || instance.raising.value || of(context) > 0;

  /// Full window coverage for overlays that include the gesture strip.
  static double coverageOf(BuildContext context) {
    // Subscribes either way, so the end of a slide is seen.
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (instance._coverage.hidden && !instance.sliding) return 0;
    return KeyboardMotion.covered(
      inset: inset,
      reported: instance.covered.value,
      sliding: instance.sliding,
    );
  }

  /// How far to lift whatever is glued to the keyboard.
  static double of(BuildContext context) {
    final covered = coverageOf(context);
    if (covered <= 0) return 0;
    // Less the strip at the foot of the window the layout never had: the
    // screens sit in a `SafeArea` that keeps the gesture bar reserved
    // whether or not the keys are over it, so the bar starts that much above
    // the window's edge and has that much less to climb. Read from the view,
    // since the SafeArea has taken it out of the `MediaQuery` handed down —
    // that is what it is for.
    final reserved = MediaQueryData.fromView(
      View.of(context),
    ).viewPadding.bottom;
    // Nothing is taken off for the shell's tab bar: with the bar, the field
    // rests in the bar's own room, so it starts from the foot as well.
    return KeyboardMotion.lift(covered, reserved);
  }

  /// Whether to draw the numbers above the bar. Off, and not stored: it is
  /// turned on by a long press on the Settings title when something about
  /// the keyboard looks wrong on a device that cannot be plugged into a
  /// machine, and it has taken four attempts at one such bug to decide that
  /// is worth having. What it shows is every number the lift is made of, so
  /// a recording of the fault says which of them is lying.
  static final showNumbers = ValueNotifier<bool>(false);

  /// Forgets what the platform last said, so one test cannot set the stage
  /// for the next.
  @visibleForTesting
  void forget() {
    _motion.rest(forgetCurves: true);
    how = 'reported';
    sliding = false;
    _coverage.report(0);
    _writers.clear();
    writing.value = false;
    carries = false;
    carried.value = false;
    _stopRaising();
  }
}
