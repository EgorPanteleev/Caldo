import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_draft.dart';
import '../models/task_list.dart';
import '../providers/task_provider.dart';
import '../services/attachments.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import 'attachments_field.dart';
import 'bar_room.dart';
import 'groups.dart';
import 'keyboard_gap.dart';
import 'keys_carry.dart';
import 'popups.dart';
import 'selection.dart';
import 'surface_box.dart';
import 'tick_off.dart';

export 'bar_room.dart';
export 'keyboard_gap.dart' show KeyboardGap;
export 'keyboard_lift.dart';

/// Identifies the button beside the quick-add field.
const quickAddButtonKey = Key('quick-add-button');

/// Identifies the group the open field files into, under the title.
const quickAddGroupsKey = Key('quick-add-groups');

/// Identifies the plus that attaches a photo or a file to the task typed.
const quickAddAttachKey = Key('quick-add-attach');

/// Identifies the chip that hands the task typed to a Claude model.
const quickAddClaudeKey = Key('quick-add-claude');

/// The field under a day's tasks: type a title, confirm, and it lands on the
/// day in view without opening the full form. Used by the calendar and by the
/// day card that opens over it.
///
/// Opened, it is two rows: the title on top, and under it a plus that
/// attaches photos and files, the group the task goes into, the Claude model
/// it is handed to, if any, and the tick that files it.
class QuickAddBar extends StatefulWidget {
  final DateTime date;
  final TextEditingController controller;

  /// Files what has been typed, into the group picked under the field — or,
  /// with null, the one a task made on this screen goes into anyway — with
  /// whatever was attached to it, handed to the [Task.claude] model picked.
  final void Function(int? group, List<Attachment> attached, String? claude)
  onSubmit;

  /// Opens the full form. The button is a plus until the field is opened, and
  /// a plus has to lead somewhere — pressing it on an empty field used to do
  /// nothing at all.
  final VoidCallback onFullForm;

  /// Room around the row; the day card sets its own, tighter than the
  /// calendar's.
  final EdgeInsets padding;

  const QuickAddBar({
    super.key,
    required this.date,
    required this.controller,
    required this.onSubmit,
    required this.onFullForm,
    this.padding = const EdgeInsets.fromLTRB(16, 6, 16, 10),
  });

  @override
  State<QuickAddBar> createState() => _QuickAddBarState();
}

class _QuickAddBarState extends State<QuickAddBar> {
  late final FocusNode _focus = FocusNode()..addListener(_focused);

  bool _open = false;

  /// Set from the plus until the field has the focus, while the field is
  /// drawn open in the bar's place for Android to picture before the keys
  /// are asked for ([FieldCarry.raise]).
  bool _raising = false;

  /// The group picked under the field for the task being typed; null for
  /// the group on show, or the default when every group is. Back to the default each time the field opens, so a pick
  /// made for one task does not quietly file the next.
  int? _group;

  /// What has been attached to the task being typed; let go of on the same
  /// terms as [_group]. A copy dropped here is swept up on a later start
  /// (`Attachments.sweep`), as the form's are.
  final List<Attachment> _attached = [];

  /// The model the task being typed is handed to, or null; let go of on the
  /// same terms as [_group].
  String? _claude;

  void _focused() {
    if (!mounted) return;
    setState(() {
      if (_focus.hasFocus && !_open && !_raising) {
        _group = null;
        _claude = null;
        _attached.clear();
      }
      _open = _focus.hasFocus;
      if (_open) _raising = false;
    });
    CarriedField.of(context)?.open = _open || _raising;
    if (onDesktop) KeyboardGap.instance.write(this, _focus.hasFocus);
  }

  /// The keys never came for a raise: the field is not open after all.
  void _raiseOver() {
    if (!mounted || KeyboardGap.instance.raising.value || !_raising) return;
    setState(() => _raising = false);
    CarriedField.of(context)?.open = _open;
  }

  @override
  void initState() {
    super.initState();
    KeyboardGap.instance.raising.addListener(_raiseOver);
  }

  /// The shell's tab bar this field sits in the room of, if it has one.
  BarFoot? _foot;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final foot = BarRoom.footOf(context);
    if (foot != _foot) _foot?.detach(this);
    _foot = foot
      ?..attach(
        this,
        open: _openField,
        form: () => widget.onFullForm(),
        undo: UndoScope.placeOf(context),
        selection: Selection.maybeOf(context),
      );
  }

  /// Brings the field up on the keyboard. In the tab bar's room on a phone
  /// that can carry it, it is first drawn open where it rests and pictured
  /// for Android to carry on the keys ([FieldCarry.raise]); then the keys
  /// are asked for.
  void _openField() {
    final carry = CarriedField.of(context);
    if (carry == null || !KeysCarry.can) {
      _askForKeys();
      return;
    }
    if (!_open) {
      _group = null;
      _claude = null;
      _attached.clear();
    }
    setState(() => _raising = true);
    carry.raise(_askForKeys);
  }

  /// A field that still has the focus — the keyboard put away by Back, or
  /// by an empty tick — only needs the keyboard back: asking for the focus
  /// it already has does nothing at all.
  void _askForKeys() {
    if (!mounted) return;
    if (_focus.hasFocus) {
      if (_raising) setState(() => _raising = false);
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } else {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _foot?.detach(this);
    KeyboardGap.instance.write(this, false);
    KeyboardGap.instance.raising.removeListener(_raiseOver);
    _focus.dispose();
    super.dispose();
  }

  /// Hands the title over and closes the field. The task is filed at that
  /// point, so leaving the keyboard up over a day whose list has just changed
  /// hides the very thing the tap was meant to produce.
  ///
  /// With nothing typed there is nothing to file, and the tick does exactly
  /// what cancelling does: the keyboard goes, and the field keeps hold of
  /// it. On a phone, the opening after a tick on an empty field came up with
  /// the field a strip above the keys, every time, and the opening after a
  /// cancel never did. Telling the keyboard to go first (1.3.12) changed
  /// nothing, so the hiding was not the difference. Letting go of the field
  /// was: it closes the field's connection to the keyboard, the next tap opens
  /// a new one, and Android brings the keyboard up from scratch — the only
  /// opening that ever went wrong. Back leaves the connection open, and so
  /// now does an empty tick.
  ///
  /// A desktop has no keyboard to put away with the field still held: there
  /// the focus is all that "open" is, so Enter on an empty field lets go of
  /// it, and so does Escape.
  void _submit() {
    final filing = TaskDraft.titleOf(widget.controller.text) != null;
    // A group deleted while the field was open is no place to file into.
    final lists = context.read<TaskProvider>().lists;
    widget.onSubmit(
      lists.any((l) => l.id == _group) ? _group : null,
      List.of(_attached),
      _claude,
    );
    // Kept with nothing typed: nothing was filed to take them.
    if (filing) {
      setState(() {
        _attached.clear();
        _claude = null;
      });
    }
    // A field that has filed its task lets go of the focus, and goes from
    // the screen at once; Android is not to carry it down on the keys.
    if (filing) CarriedField.of(context)?.drop();
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    if (filing || onDesktop) _focus.unfocus();
  }

  /// A plus opens the form; a tick files what has been typed.
  void _press() => _focus.hasFocus ? _submit() : widget.onFullForm();

  /// Has the user pick what to attach, and keeps whatever comes back for the
  /// task being typed.
  Future<void> _attach(AttachFrom from) async {
    final picked = await Attachments.instance.pick(from);
    if (!mounted) return;
    if (picked.attached.isNotEmpty) {
      setState(() => _attached.addAll(picked.attached));
    }
    if (picked.tooBig.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(S.of(context).tooBigToAttach(picked.tooBig.join(', '))),
        ),
      );
    }
    // The pickers are other apps' screens, and the keyboard goes while one
    // is up; back on a field still being written in, it is wanted again.
    if (onDesktop) return;
    await _whenInFront();
    if (mounted && _focus.hasFocus) _openField();
  }

  /// Waits for Caldo to be in front again. What a picker picked arrives
  /// before the activity is resumed, and the window gets its focus a little
  /// after that; Android drops a call for the keyboard made before then —
  /// asked for at once, it never came.
  Future<void> _whenInFront() async {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final back = Completer<void>();
      final listener = AppLifecycleListener(onResume: back.complete);
      await back.future;
      listener.dispose();
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    // Opening the field is the moment the button's job changes: from here on
    // it finishes the task being typed, so it says so. Waiting for the first
    // character left it a plus over an active field.
    final writing = _focus.hasFocus || _raising;

    // The group is offered under the open field whatever is on show: with
    // one group chosen it starts on that one, and can still be changed
    // without leaving for the form. A single group is no choice at all.
    final picking = context.select<TaskProvider, bool>(
      (t) => writing && t.lists.length > 1,
    );

    // Escape closes the field, as Back does on a phone.
    final field = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _focus.unfocus,
      },
      child: TextField(
        controller: widget.controller,
        focusNode: _focus,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        style: TextStyle(color: p.text, fontSize: 14.5),
        // Nothing marks the focus but the cursor. An accent ring around half
        // the screen was the loudest thing on it, and a neutral one on a grey
        // field is a line nobody reads. The fill and the rim are the panel's
        // round it, which grows a second row under the title.
        decoration: InputDecoration(
          isDense: true,
          hintText: s.addTaskOn(Dates.shortDay(widget.date)),
          hintStyle: TextStyle(color: p.muted, fontSize: 14.5),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 14,
          ),
          // The theme's own outline and fill, off: the panel is both.
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    );

    // Part of the field as far as a tap is concerned, so nothing on the row
    // lets go of the keyboard.
    final tools = TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: Row(
          children: [
            _AttachButton(key: quickAddAttachKey, onPick: _attach),
            if (_attached.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: AttachmentMark(count: _attached.length, color: p.muted),
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  if (picking) ...[
                    Flexible(
                      child: _GroupButton(
                        key: quickAddGroupsKey,
                        picked: _group,
                        onPick: (id) => setState(() => _group = id),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  _ClaudeButton(
                    key: quickAddClaudeKey,
                    picked: _claude,
                    onPick: (model) => setState(() => _claude = model),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _ConfirmButton(
              key: quickAddButtonKey,
              icon: Icons.check_rounded,
              tooltip: s.addTask,
              onTap: _submit,
              size: 38,
              fill: p.defaultRim,
              rimmed: false,
            ),
          ],
        ),
      ),
    );

    final button = _ConfirmButton(
      key: quickAddButtonKey,
      icon: writing ? Icons.check_rounded : Icons.add,
      tooltip: writing ? s.addTask : s.newTask,
      onTap: _press,
    );

    // In the tab bar's room the field is only there while it is being
    // written in, and Undo and the selection stand in the bar's place
    // instead of the field's — the shell draws those. A foot with no room
    // is the wide layout's: it wants to know what the plus opens, for the
    // sidebar's button, and has no bar for the field to rest in.
    final inBar = _foot != null && BarRoom.of(context) > 0;

    // The second row is there only while the keyboard is up. Open is not
    // the same as focused: Back puts the keyboard away and the field keeps
    // hold of it (see [_submit]), and a row of tools left standing over it
    // read as part of the screen — the field folds back to one row, its
    // button beside it. Rebuilt on every frame of a slide; the field and the
    // rows are made outside, so only the frame round them is.
    final row = ListenableBuilder(
      listenable: KeyboardGap.instance.changes,
      builder: (context, _) {
        final opened = writing && KeyboardGap.up(context);
        final radius = BorderRadius.circular(opened ? 22 : 26);
        final panel = SurfaceBox(
          surface: Surface.field,
          colour: p.field,
          radius: radius,
          rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field,
              // Android pictures the floating field fully open before the
              // keyboard comes up. The inline field grows into its tools.
              if (inBar)
                opened ? tools : const SizedBox(width: double.infinity)
              else
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  alignment: Alignment.topCenter,
                  child: opened
                      ? tools
                      : const SizedBox(width: double.infinity),
                ),
            ],
          ),
        );
        return Row(
          children: [
            Expanded(
              // The floating field blends with Screens so cards underneath
              // stay out of the editor and the picture Android carries.
              child: inBar
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        color: SurfaceBox.groundColourOf(context),
                        borderRadius: radius,
                      ),
                      child: panel,
                    )
                  : panel,
            ),
            if (!opened) ...[const SizedBox(width: 10), button],
          ],
        );
      },
    );

    return inBar
        ? Padding(
            padding: const EdgeInsets.fromLTRB(
              BarRoom.side,
              BarRoom.above,
              BarRoom.side,
              BarRoom.below,
            ),
            // The bar's height at the least, the field in its middle; opened,
            // it grows up from the bar's foot.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: BarRoom.pill),
              child: Align(
                heightFactor: 1,
                child: _WhileWriting(open: _open || _raising, child: row),
              ),
            ),
          )
        : Padding(
            padding: widget.padding,
            // Undo under the selection: a tick offered back while cards are
            // being picked out waits beneath the bar for them.
            child: SelectionSlot(
              child: UndoSlot(onField: _openField, child: row),
            ),
          );
  }
}

/// Draws the field in the tab bar's room only while it is being written in
/// with the keyboard up, which is when the bar is out of the way: the shell
/// puts the bar away while the keys are up, and the field takes its place
/// and rides them. With the keyboard down the bar is back over it, and a
/// field left focused by Back is not drawn round its edges.
class _WhileWriting extends StatelessWidget {
  final bool open;
  final Widget child;

  const _WhileWriting({required this.open, required this.child});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: KeyboardGap.instance.changes,
      builder: (context, child) {
        final shown = open && KeyboardGap.up(context);
        // Kept in the tree either way, so it keeps what is typed and its
        // hold on the keyboard.
        return IgnorePointer(
          ignoring: !shown,
          child: Opacity(opacity: shown ? 1 : 0, child: child),
        );
      },
      child: child,
    );
  }
}

/// The group a task typed with every group on show will go into, as a chip
/// under the title: its colour and its name, the default until another is
/// picked from the list it opens. The header's row picks what a screen
/// shows; this picks where a task goes, with the keyboard still up — the
/// form's Group row was the only way before, and that meant leaving the
/// field for the whole form. One chip rather than all of them in a row
/// leaves the row room for the plus and the tick.
class _GroupButton extends StatelessWidget {
  final int? picked;
  final ValueChanged<int?> onPick;

  const _GroupButton({super.key, required this.picked, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final lists = context.select<TaskProvider, List<TaskList>>((t) => t.lists);
    // What null files into: the group on show, else the default.
    final fallback = context.select<TaskProvider, int>((t) => t.groupForNew);
    final chosen = lists.any((l) => l.id == picked) ? picked! : fallback;
    final list = lists.firstWhere(
      (l) => l.id == chosen,
      orElse: () => lists.first,
    );
    return _Popup(
      anchor: (toggle) => Material(
        type: MaterialType.transparency,
        shape: StadiumBorder(
          side: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            toggle();
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(11, 8, 8, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Dot(color: list.style.color),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    groupLabel(context, list),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 13.5),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.expand_less_rounded, size: 18, color: p.muted),
              ],
            ),
          ),
        ),
      ),
      menu: (close) => _Menu(
        children: [
          for (final l in lists)
            _MenuItem(
              leading: _Dot(color: l.style.color),
              label: groupLabel(context, l),
              chosen: l.id == chosen,
              onTap: () {
                close();
                onPick(l.id == fallback ? null : l.id);
              },
            ),
        ],
      ),
    );
  }
}

/// The chip beside the group's: the Claude model the task is handed to on
/// the user's computer (`caldo-mcp watch`), or none, as it starts. Only a
/// mark while none is picked, so the group's name keeps the room.
class _ClaudeButton extends StatelessWidget {
  final String? picked;
  final ValueChanged<String?> onPick;

  const _ClaudeButton({super.key, required this.picked, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final model = picked;
    return _Popup(
      anchor: (toggle) => Tooltip(
        message: s.claudeLabel,
        child: Material(
          type: MaterialType.transparency,
          shape: StadiumBorder(
            side: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              toggle();
            },
            child: Padding(
              padding: EdgeInsets.fromLTRB(9, 8, model == null ? 9 : 11, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    model == null
                        ? Icons.auto_awesome_outlined
                        : Icons.auto_awesome,
                    size: 17,
                    color: model == null ? p.muted : p.text,
                  ),
                  if (model != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      ClaudeModels.name(model),
                      maxLines: 1,
                      style: TextStyle(color: p.text, fontSize: 13.5),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      menu: (close) => _Menu(
        children: [
          for (final m in [null, ...ClaudeModels.all])
            _MenuItem(
              leading: Icon(
                m == null ? Icons.block : Icons.auto_awesome,
                size: 17,
                color: p.muted,
              ),
              label: m == null ? s.claudeNone : ClaudeModels.name(m),
              chosen: m == model,
              onTap: () {
                close();
                onPick(m);
              },
            ),
        ],
      ),
    );
  }
}

/// The plus under the title, which attaches a photo or a file to the task
/// as the form's Attachments do.
class _AttachButton extends StatelessWidget {
  final ValueChanged<AttachFrom> onPick;

  const _AttachButton({super.key, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    _MenuItem item(
      IconData icon,
      String label,
      AttachFrom from,
      VoidCallback close,
    ) => _MenuItem(
      leading: Icon(icon, size: 19, color: p.muted),
      label: label,
      onTap: () {
        close();
        onPick(from);
      },
    );
    return _Popup(
      anchor: (toggle) => _ConfirmButton(
        icon: Icons.add,
        tooltip: s.sectionAttachments,
        onTap: toggle,
        size: 38,
        fill: Colors.transparent,
      ),
      menu: (close) => _Menu(
        children: [
          item(Icons.photo_outlined, s.attachPhoto, AttachFrom.photos, close),
          // A desktop has no camera app to hand a file to.
          if (!onDesktop)
            item(
              Icons.photo_camera_outlined,
              s.attachCamera,
              AttachFrom.camera,
              close,
            ),
          item(Icons.attach_file, s.attachFile, AttachFrom.files, close),
        ],
      ),
    );
  }
}

/// A group's colour, as a dot.
class _Dot extends StatelessWidget {
  final Color color;

  const _Dot({required this.color});

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// A small list opened above [anchor], over whatever is above the field.
///
/// Laid in the overlay rather than pushed as a route: a route takes the
/// focus, the field lets go of the keyboard, and the field, the row and the
/// list all go with it. The list counts as part of the field for taps, so
/// picking from it keeps the keyboard up; a tap anywhere else closes it.
class _Popup extends StatefulWidget {
  final Widget Function(VoidCallback toggle) anchor;
  final Widget Function(VoidCallback close) menu;

  const _Popup({required this.anchor, required this.menu});

  @override
  State<_Popup> createState() => _PopupState();
}

class _PopupState extends State<_Popup> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();

  void _toggle() => setState(_portal.isShowing ? _portal.hide : _portal.show);

  void _close() {
    if (_portal.isShowing) setState(_portal.hide);
  }

  @override
  Widget build(BuildContext context) {
    return TapRegion(
      groupId: this,
      onTapOutside: (_) => _close(),
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (context) => Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _link,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: const Offset(0, -10),
              child: TapRegion(
                groupId: this,
                child: TextFieldTapRegion(child: widget.menu(_close)),
              ),
            ),
          ),
          child: widget.anchor(_toggle),
        ),
      ),
    );
  }
}

/// The surface of a [_Popup]: the field's grey and rim, raised off what it
/// stands over.
class _Menu extends StatelessWidget {
  final List<Widget> children;

  const _Menu({required this.children});

  static const width = 220.0;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    const corners = BorderRadius.all(Radius.circular(14));
    return Material(
      // Clear: one of the menus, drawn under what it holds so a glass shows
      // through; the shape kept for its rim and its shadow.
      color: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black,
      shape: RoundedRectangleBorder(
        borderRadius: corners,
        side: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: SurfaceBox(
        surface: Surface.menus,
        radius: corners,
        // Built in the field's grey, as the field it opens from, until the
        // menus' own colour is set.
        colour: builtUnlessSet(context, Surface.menus, p.field),
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 300),
            child: SizedBox(
              width: width,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuItem extends StatelessWidget {
  final Widget leading;
  final String label;
  final bool chosen;
  final VoidCallback onTap;

  const _MenuItem({
    required this.leading,
    required this.label,
    this.chosen = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 42,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              SizedBox(width: 20, child: Center(child: leading)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.text, fontSize: 14),
                ),
              ),
              if (chosen) Icon(Icons.check_rounded, size: 18, color: p.text),
            ],
          ),
        ),
      ),
    );
  }
}

/// The round button beside the field, and the ones on its second row. Plain
/// rather than the accent gradient the screen headers wear: it sits next to
/// the field the eye is already on, and a bright disc there pulled attention
/// off what was being typed.
class _ConfirmButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final double size;

  /// The field's grey unless said otherwise.
  final Color? fill;
  final bool rimmed;

  const _ConfirmButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 48,
    this.fill,
    this.rimmed = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final rim = rimmed
        ? BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth)
        : BorderSide.none;
    final button = Material(
      color: fill ?? Colors.transparent,
      shape: CircleBorder(side: fill == null ? BorderSide.none : rim),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, color: p.text, size: size * 0.54),
        ),
      ),
    );
    return Tooltip(
      message: tooltip,
      // In the field's grey, the button beside the field is the field's
      // surface as the field is; those inside it keep their own.
      child: fill != null
          ? button
          : SurfaceBox(
              surface: Surface.field,
              colour: p.field,
              oval: true,
              rim: rimmed ? rim : null,
              child: button,
            ),
    );
  }
}

/// Files an all-day task on [day] from a one-line title, into [group] if
/// one was picked under the field, and otherwise into the group on show —
/// added to a screen showing one group, a task anywhere else would vanish as
/// it was filed — in that group's colour, with whatever was [attachments].
Future<void> quickAddTask(
  BuildContext context, {
  required DateTime day,
  required String title,
  int? group,
  List<Attachment> attachments = const [],
  String? claude,
}) async {
  final normalized = TaskDraft.titleOf(title);
  if (normalized == null) return;
  final provider = context.read<TaskProvider>();
  final draft = TaskDraft(
    listId: group ?? provider.groupForNew,
    title: normalized,
    day: CivilDate.of(day),
    attachments: attachments,
    claude: claude,
  );
  await provider.add(draft.create(now: DateTime.now().millisecondsSinceEpoch));
}

/// The fade that carries whatever is above the quick-add field down into the
/// ground the field sits on, instead of letting the field slice it off square
/// — the last card in a full day used to end in a straight cut across the
/// middle of a word.
///
/// [ground] is what the field is standing on, which is not always the same
/// colour: on the calendar it follows the month opening out.
class GroundFade extends StatelessWidget {
  final Color ground;

  /// How much of it to draw, from all of it down to none.
  ///
  /// The fade is for a list that runs under the field. The calendar has one
  /// only while the day's tasks are on screen: opened out, what sits above
  /// the field is the month itself, which is a fixed grid that ends above
  /// the field and has nothing to soften — so the fade there only dimmed
  /// the last week of the month. Measured on the opened month, the outline
  /// around the selected day went from 155 down to 112 over its last sixty
  /// pixels, and a day with enough tasks had their chips washed out the
  /// same way.
  final double strength;

  const GroundFade({super.key, required this.ground, this.strength = 1});

  /// How far above the field the fade reaches.
  static const height = 48.0;

  /// Its shape. A straight ramp from clear to solid has a visible edge at
  /// each end — the point where it starts and the point where it finishes
  /// both read as lines. These follow a smoothstep instead, so it eases in
  /// and out of the two grounds and no edge is anywhere to be found.
  static const _stops = [0.0, 0.2, 0.4, 0.5, 0.6, 0.8, 1.0];
  static const _alphas = [0.0, 0.104, 0.352, 0.5, 0.648, 0.896, 1.0];

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: _stops,
              colors: [
                for (final a in _alphas)
                  ground.withValues(alpha: a * strength.clamp(0.0, 1.0)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
