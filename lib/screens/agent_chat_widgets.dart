import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../db/database.dart';
import '../l10n/strings.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import '../presentation/chat_family_rows.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../theme/look.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_usage.dart';
import '../widgets/chat_header_glass.dart';
import '../widgets/scroll_glass.dart';
import '../widgets/control_motion.dart';
import '../widgets/desk.dart';
import '../widgets/islands.dart';
import '../widgets/limit_ring.dart';
import '../widgets/popups.dart';
import 'agent_labels.dart';
import 'task_edit_screen.dart' show openTaskForm;

/// The colour a chat's state is shown in, as quiet as the rest of the
/// app's signals, the one asking for the user the loudest.
/// What a logo stands on in [surface], built in [built], for its state
/// mark's disc to be cut from: the surface's colour as set, made whole, as
/// a glass's shows the ground through and the disc reads as that.
Color _groundOf(BuildContext context, Surface surface, Color built) =>
    SurfaceBox.drawnOf(
      context,
      surface,
      colour: built,
    ).colour.withValues(alpha: 1);

Color _stateColour(AppPalette p, ChatState state) => switch (state) {
  ChatState.asked => p.muted,
  ChatState.waiting => p.faint,
  ChatState.running => AppColors.holiday,
  ChatState.asking => AppColors.overdue,
  ChatState.idle => p.muted,
  ChatState.finished => p.text,
  ChatState.yourTurn => AppColors.overdue,
  ChatState.limited => AppColors.limit,
  ChatState.ended => p.faint,
  ChatState.failed => AppColors.danger,
};

ChatSendStatus? _sendStatus(Chat chat, ChatState? heard) =>
    heard == ChatState.running || heard == ChatState.asking
    ? null
    : Agents.instance.sendStatus(chat);

ChatState _displayState(Chat chat, ChatState? heard) {
  final state = heard ?? chat.state;
  if (state == ChatState.waiting &&
      Agents.instance.pendingStart(chat.id) != null) {
    return ChatState.asked;
  }
  return state;
}

/// A chat's state at a glance, [size] across: a dot; a ring while it is
/// ready and has done nothing yet, a dot with a tick cut out once a turn
/// has finished, and an amber ring closing towards the reset while the
/// account's usage limit holds it.
class ChatStateMark extends StatelessWidget {
  final Chat chat;
  final double size;
  final ChatState? heard;

  const ChatStateMark({
    super.key,
    required this.chat,
    required this.size,
    this.heard,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Agents.instance.sendChanges,
    builder: _mark,
  );

  Widget _mark(BuildContext context, Widget? child) {
    final p = AppTheme.of(context);
    final agents = Agents.instance;
    final sending = _sendStatus(chat, heard);
    final state = sending == null
        ? _displayState(chat, heard)
        : ChatState.running;
    final away = agents.away(chat) != null;
    final colour = away ? p.faint : _stateColour(p, state);
    // The marks below are drawn larger than the dot, to be read at all;
    // they overflow its square so the row doesn't move.
    Widget larger(double by, Widget child) => SizedBox.square(
      dimension: size,
      child: OverflowBox(
        maxWidth: size * by,
        maxHeight: size * by,
        child: child,
      ),
    );
    if (agents.checkingWorker(chat) && sending == null) {
      return SizedBox.square(
        dimension: size,
        child: CircularProgressIndicator(strokeWidth: 1.5, color: p.muted),
      );
    }
    if (away) {
      return larger(
        1.8,
        Icon(Icons.cloud_off_rounded, size: size * 1.8, color: colour),
      );
    }
    if (state == ChatState.limited) {
      // `updated_at` is when it was stopped, or anything since; the ring
      // only guesses the window's length from it.
      return larger(
        1.45,
        LimitRing(
          from: chat.updatedAt,
          until: limitLifts(chat.usage),
          span: limitSpan(chat.usage),
          size: size * 1.45,
        ),
      );
    }
    if (state == ChatState.finished) {
      // A double tick, as a message read: a ticked circle looked like the
      // mark of a picked chat (asked 2026-12-08).
      return larger(
        1.6,
        Icon(Icons.done_all_rounded, size: size * 1.6, color: colour),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _ring(state) ? null : colour,
          border: _ring(state) ? Border.all(color: colour, width: 1.4) : null,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// A chat that has done nothing yet, ready or waiting for its task: a
/// ring, not a dot.
bool _ring(ChatState state) =>
    state == ChatState.idle || state == ChatState.waiting;

/// [chat]'s state in words; one waiting with no task waits for the user,
/// and one whose computer is away is offline, whatever it last said.
String _stateName(S s, Chat chat, ChatState state) =>
    Agents.instance.away(chat) != null
    ? s.chatAway
    : switch (state) {
        ChatState.asked => s.chatAsked,
        ChatState.waiting => chat.taskUuid == null ? s.chatHeld : s.chatWaiting,
        ChatState.running => s.chatRunning,
        ChatState.asking => s.chatAsking,
        ChatState.idle => s.chatIdle,
        ChatState.finished => s.chatFinished,
        ChatState.yourTurn => s.chatAsking,
        ChatState.limited => s.chatLimited,
        ChatState.ended => s.chatEnded,
        ChatState.failed => s.chatFailed,
      };

/// "Claude · opus · desk": what runs it, and where; the computer only
/// when there is more than one to tell apart.
String unnamedChatLabel(Chat chat) {
  final agents = Agents.instance;
  final worker = agents.worker(chat.workerId);
  final kind = worker?.agents.where((a) => a.id == chat.agent).firstOrNull;
  return [
    kind?.label ?? chat.agent,
    ?chat.model,
    ?chat.effort,
    if (agents.workers.length > 1) ?worker?.name,
  ].join(' · ');
}

/// Count only the selected chats. The server cascades deletion through
/// every generation, including older subchats outside the loaded pages.
Future<bool?> confirmChatDeletion(
  BuildContext context, {
  required int count,
  Chat? target,
}) {
  final s = S.of(context);
  return showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(
        count == 1 ? s.deleteChatQuestion : s.deleteChatsQuestion(count),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (target != null) ...[
            Text(
              target.name.isEmpty ? unnamedChatLabel(target) : target.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
          ],
          Text('${s.deleteChatSubchats} ${s.cannotBeUndone}'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(s.delete),
        ),
      ],
    ),
  );
}

/// Keep the failure notice alive after closing the conversation.
Future<void> deleteConfirmedChats(
  BuildContext context,
  List<String> ids,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final failed = S.of(context).chatDeleteFailed;
  try {
    await Agents.instance.removeAll(ids);
  } catch (_) {
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(Notice(failed, icon: Icons.error_outline));
    }
  }
}

/// Where things stand in a row of the list, so the lines tying a family
/// together meet the logos they join.
abstract final class ChatRowShape {
  /// The column a logo stands in, as wide at every depth.
  static const box = 44.0;

  /// Inside a row, either side; its ink goes to the screen's edges.
  static const side = 8.0;

  /// A chat's logo, and a subchat's, smaller.
  static const logo = 40.0;
  static const subLogo = 30.0;

  /// Above the logo, and the title beside it.
  static const top = 10.0;

  /// How far each generation is set in.
  static const step = 30.0;

  /// The fold under a logo that has subchats.
  static const fold = 18.0;

  static double logoOf(int depth) => depth == 0 ? logo : subLogo;
}

/// What runs a chat, as its maker draws it: Claude's spark, Codex's cloud,
/// a terminal for a shell or anything else. Bare, on no ground of its own
/// (asked 2026-12-01: "remove background from agents photos, make photos
/// like original").
class _AgentLogo extends StatelessWidget {
  final String agent;
  final double size;

  const _AgentLogo({required this.agent, required this.size});

  @override
  Widget build(BuildContext context) {
    final asset = switch (agent) {
      'claude' => 'assets/icon/claude.png',
      'codex' => 'assets/icon/codex_mark.png',
      _ => null,
    };
    if (asset == null) {
      // A shade smaller: the glyph fills its box, the logos don't.
      return Icon(
        Icons.terminal_rounded,
        size: size * 0.85,
        color: AppTheme.of(context).muted,
      );
    }
    return Image.asset(
      asset,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    );
  }
}

/// Telegram's green behind a picked chat's tick, whatever the accent
/// (asked 2026-12-08, from its screenshot).
const _pickedGreen = Color(0xFF78BF55);

/// The picked mark's tick, drawn bolder than the icon's, as Telegram's.
class _PickedTick extends CustomPainter {
  const _PickedTick();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.28, w * 0.52)
        ..lineTo(w * 0.44, w * 0.67)
        ..lineTo(w * 0.73, w * 0.37),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 0.1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_PickedTick old) => false;
}

/// A chat's logo with its state in the corner, as a messenger marks who is
/// online: the mark the list has always shown, bare. Picked out, a white
/// tick on green, ringed in the ground, takes its place, a little larger,
/// as Telegram marks a picked chat; the rest
/// keep their marks, and the row no colour (asked 2026-12-08).
class ChatLogo extends StatelessWidget {
  final Chat chat;
  final double size;
  final bool picked;
  final ChatState? heard;

  /// What it stands on, which the picked mark's ring is cut from; the
  /// ground's colour unless given.
  final Color? ground;

  const ChatLogo({
    super.key,
    required this.chat,
    required this.size,
    this.picked = false,
    this.ground,
    this.heard,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    // A profile's large logo keeps the mark in proportion.
    final mark = size >= 60
        ? size * 0.16
        : size >= ChatRowShape.logo
        ? 9.0
        : 8.0;
    final disc = picked ? 18.0 : mark + (size >= 60 ? 10 : 6);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _AgentLogo(agent: chat.agent, size: size),
          PositionedDirectional(
            end: -disc / 4,
            bottom: -disc / 4,
            child: Container(
              width: disc,
              height: disc,
              alignment: Alignment.center,
              // The state mark stands bare on the logo, on no disc of its
              // own (asked 2026-12-08); the picked mark keeps its ring.
              decoration: picked
                  ? BoxDecoration(color: ground ?? p.bg, shape: BoxShape.circle)
                  : null,
              child: picked
                  ? Container(
                      width: disc - 3,
                      height: disc - 3,
                      decoration: BoxDecoration(
                        color: _pickedGreen,
                        shape: BoxShape.circle,
                      ),
                      child: const CustomPaint(painter: _PickedTick()),
                    )
                  : ChatStateMark(chat: chat, size: mark, heard: heard),
            ),
          ),
        ],
      ),
    );
  }
}

/// A chat in the list, as a messenger lists its chats: a row on the
/// ground, not a card (asked 2026-12-01, after Telegram's): its logo, its
/// name and when, then its project in the project's colour, its state and
/// what runs it, then what it last noted. A subchat ([depth] over 0) is
/// set in under the chat it is part of, smaller, without the project it
/// shares with it.
class ChatListRow extends StatelessWidget {
  final Chat chat;
  final int depth;

  /// Whether any chat is picked out, so a tap picks rather than opens.
  final bool picking;
  final bool picked;
  final bool open;

  /// Insets the content in a wide pane while the row fills the list.
  final EdgeInsetsDirectional inset;
  final VoidCallback onPick;
  final VoidCallback onOpen;
  final ValueChanged<Offset>? onMenu;

  /// Its subchats' fold, under its logo; null for a chat with none.
  final Widget? fold;

  /// Whether its project is named; by default, unless it is a subchat.
  final bool? project;

  const ChatListRow({
    super.key,
    required this.chat,
    required this.picking,
    required this.picked,
    required this.onPick,
    required this.onOpen,
    this.onMenu,
    this.open = false,
    this.inset = EdgeInsetsDirectional.zero,
    this.depth = 0,
    this.fold,
    this.project,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final now = DateTime.now();
    final at = chat.updatedAt;
    final when = DateUtils.isSameDay(at, now)
        ? Dates.time(at)
        : Dates.shortDay(at);
    final sub = depth > 0;
    final wide = Desk.wideOf(context);
    final selection = open || chat.pinned
        ? Look.current.colourIn(
            Surface.chatSelection,
            p,
            Theme.of(context).brightness,
          )
        : Colors.transparent;
    final stamp = Text(
      when,
      style: TextStyle(
        color: chat.pinned ? p.muted : p.faint,
        fontSize: wide ? null : 12,
      ),
    );
    final title = TextStyle(
      color: p.text,
      fontSize: (wide ? 13.0 : 15.5) - (sub ? 1 : 0),
      fontWeight: FontWeight.w600,
    );
    // Stopped at the limit: which, and when it resets, in the app's words
    // rather than the worker's.
    final note = chat.state == ChatState.limited
        ? limitBrief(context, chat.usage)
        : chat.note;
    final logo = ChatRowShape.logoOf(depth);
    final menu = onMenu;
    final row = Material(
      textStyle: wide
          ? Theme.of(context).textTheme.bodyMedium!.copyWith(
              fontSize: 13,
              letterSpacing: 0,
              height: 1.25,
            )
          : null,
      color: open ? selection : Colors.transparent,
      // A press lights a plain rectangle across the screen, as a
      // messenger's list does (asked 2026-12-08: "It must be rectangular").
      child: InkWell(
        onTap: picking ? onPick : onOpen,
        onLongPress: onPick,
        onSecondaryTap: menu == null ? onPick : null,
        onSecondaryTapUp: menu == null
            ? null
            : (details) => menu(details.globalPosition),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start:
                inset.start +
                ChatRowShape.side +
                ChatRowShape.step * depth.clamp(0, 3),
            end: inset.end + ChatRowShape.side,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: ChatRowShape.box,
                child: Column(
                  children: [
                    const SizedBox(height: ChatRowShape.top),
                    ChatLogo(chat: chat, size: logo, picked: picked),
                    ?fold,
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                // No hairline between chats (asked 2026-12-08).
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    0,
                    wide ? 7 : ChatRowShape.top - 1,
                    4,
                    wide ? 5 : 10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (chat.taskUuid != null) ...[
                                  Icon(
                                    Icons.check_box_outlined,
                                    size: 14,
                                    color: p.muted,
                                    semanticLabel: s.chatFromTask,
                                  ),
                                  const SizedBox(width: 5),
                                ],
                                Expanded(
                                  child: Text(
                                    chat.name.isEmpty
                                        ? unnamedChatLabel(chat)
                                        : chat.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: title,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (Agents.instance.openedPull(chat.id)) ...[
                                  Tooltip(
                                    message: s.chatPulls,
                                    excludeFromSemantics: true,
                                    child: Text(
                                      'PR',
                                      semanticsLabel: s.chatPulls,
                                      style: TextStyle(
                                        color: p.muted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (chat.muted) ...[
                                  Icon(
                                    Icons.notifications_off_outlined,
                                    size: 13,
                                    color: p.faint,
                                    semanticLabel: s.chatMuted,
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                if (chat.pinned)
                                  _PinnedTime(colour: selection, child: stamp)
                                else
                                  stamp,
                              ],
                            ),
                            SizedBox(height: wide ? 1 : 3),
                            Row(
                              children: [
                                Expanded(
                                  child: ListenableBuilder(
                                    listenable: Agents.instance.sendChanges,
                                    builder: (context, _) => Text.rich(
                                      chatInfoLine(
                                        context,
                                        chat,
                                        project: project ?? depth == 0,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.muted,
                                        fontSize: wide ? null : 12.5,
                                      ),
                                    ),
                                  ),
                                ),
                                _ChatUnreadBadge(chat: chat.id),
                              ],
                            ),
                            if (note case final note? when note.isNotEmpty)
                              Padding(
                                padding: EdgeInsets.only(top: wide ? 0 : 3),
                                child: Text(
                                  note,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: chat.state == ChatState.failed
                                        ? AppColors.danger
                                        : p.muted,
                                    fontSize: wide ? null : 13.5,
                                  ),
                                ),
                              ),
                            Padding(
                              padding: EdgeInsets.only(top: wide ? 0 : 5),
                              child: ChatUsageBrief(usage: chat.usage),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return open ? Semantics(selected: true, child: row) : row;
  }
}

class _PinnedTime extends StatelessWidget {
  final Color colour;
  final Widget child;

  const _PinnedTime({required this.colour, required this.child});

  @override
  Widget build(BuildContext context) => Container(
    decoration: ShapeDecoration(color: colour, shape: const StadiumBorder()),
    padding: const EdgeInsetsDirectional.only(start: 7, end: 6),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: S.of(context).chatPinned,
          child: CustomPaint(
            size: const Size.square(10),
            painter: _Pin(AppTheme.of(context).faint),
          ),
        ),
        const SizedBox(width: 4),
        child,
      ],
    ),
  );
}

/// A broad, rounded head and a short tapered point at timestamp size.
class _Pin extends CustomPainter {
  final Color colour;

  const _Pin(this.colour);

  static final _path = Path()
    ..moveTo(0.2, 9.1)
    ..lineTo(2.5, 6.1)
    ..lineTo(0.5, 4.1)
    ..quadraticBezierTo(-0.2, 3.2, 1, 3)
    ..lineTo(4.4, 2.5)
    ..lineTo(6.4, 0.5)
    ..quadraticBezierTo(7.3, -0.4, 8.2, 0.5)
    ..lineTo(9.5, 1.8)
    ..quadraticBezierTo(10.4, 2.7, 9.5, 3.6)
    ..lineTo(7.5, 5.6)
    ..lineTo(7, 9)
    ..quadraticBezierTo(6.8, 10.2, 5.9, 9.5)
    ..lineTo(3.9, 7.5)
    ..lineTo(0.9, 9.8)
    ..quadraticBezierTo(-0.5, 10.5, 0.2, 9.1)
    ..close();

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(_path, Paint()..color = colour);

  @override
  bool shouldRepaint(_Pin old) => colour != old.colour;
}

class _ChatUnreadBadge extends StatefulWidget {
  final String chat;

  const _ChatUnreadBadge({required this.chat});

  @override
  State<_ChatUnreadBadge> createState() => _ChatUnreadBadgeState();
}

class _ChatUnreadBadgeState extends State<_ChatUnreadBadge> {
  final _unread = Agents.instance.unread;
  late int _count;

  @override
  void initState() {
    super.initState();
    _count = _unread.of(widget.chat);
    _unread.addListener(_changed);
  }

  @override
  void didUpdateWidget(_ChatUnreadBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != widget.chat) _count = _unread.of(widget.chat);
  }

  void _changed() {
    final count = _unread.of(widget.chat);
    if (count != _count) setState(() => _count = count);
  }

  @override
  void dispose() {
    _unread.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _count == 0
      // Reading a chat must keep its row and the rows below in place.
      ? const SizedBox(height: _UnreadBadge.size)
      : _UnreadBadge(count: _count);
}

/// Unread replies and questions under the time.
class _UnreadBadge extends StatelessWidget {
  static const size = 22.0;
  final int count;

  const _UnreadBadge({required this.count});

  // Lighten the badge after blending translucent panel colours over
  // Screens. Keep the badge flat to avoid a backdrop copy per chat.
  Color _fillOf(BuildContext context) {
    if (Theme.of(context).brightness == Brightness.light) {
      return const Color(0xff455968);
    }
    final panel = SurfaceBox.drawnOf(
      context,
      Surface.panel,
      colour: AppTheme.of(context).panel,
    );
    final fill = panel.effects.isEmpty
        ? panel.colour
        : SurfaceBox.fillWithoutNoise(panel);
    final onGround = fill.a == 1
        ? fill
        : Color.alphaBlend(fill, SurfaceBox.groundColourOf(context));
    return Color.lerp(onGround, Colors.white, 0.05)!;
  }

  @override
  Widget build(BuildContext context) {
    final fill = _fillOf(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: Container(
        constraints: const BoxConstraints(minWidth: size),
        height: size,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
        child: Text(
          count > 999 ? '999+' : '$count',
          style: TextStyle(
            color: ListStyle.markOn(fill),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// "Caldo · Waiting for you · Claude · opus": [chat]'s project in the
/// project's colour (with [project]), its state in the state's, then what
/// runs it — in the list, and under its name in its head.
TextSpan chatInfoLine(
  BuildContext context,
  Chat chat, {
  bool project = true,
  String? status,
  ChatState? heard,
}) {
  final s = S.of(context);
  final p = AppTheme.of(context);
  final name = project ? chatProjectName(chat) : null;
  final away = Agents.instance.away(chat) != null;
  final checking = Agents.instance.checkingWorker(chat);
  final state = _displayState(chat, heard);
  final sending = _sendStatus(chat, heard);
  final pending = status ?? (sending == null ? null : s.chatRunning);
  final loud = !away && _loud.contains(state);
  return TextSpan(
    children: [
      if (name != null && pending == null)
        TextSpan(
          text: '$name · ',
          style: TextStyle(
            color: Color.lerp(chatProjectColour(chat), p.text, 0.35),
            fontWeight: FontWeight.w600,
          ),
        ),
      if (!checking || pending != null)
        TextSpan(
          text: '${pending ?? _stateName(s, chat, state)} · ',
          style: TextStyle(
            color: pending != null
                ? p.muted
                : (away ? p.faint : _stateColour(p, state)),
            fontWeight: loud ? FontWeight.w600 : null,
          ),
        ),
      TextSpan(text: unnamedChatLabel(chat)),
    ],
  );
}

/// The states that want the user, said in a heavier weight.
const _loud = {
  ChatState.asking,
  ChatState.yourTurn,
  ChatState.limited,
  ChatState.failed,
};

/// Under a logo whose chat has subchats: how many are folded away, or a
/// chevron to fold them. Folded, it takes the colour of the one most
/// wanting the user, so a question isn't hidden.
class ChatFamilyFold extends StatelessWidget {
  final bool folded;
  final int count;
  final Color? colour;
  final VoidCallback onTap;

  const ChatFamilyFold({
    super.key,
    required this.folded,
    required this.count,
    required this.onTap,
    this.colour,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final ink = colour ?? p.faint;
    return Semantics(
      button: true,
      label: folded ? s.chatShowSubchats(count) : s.chatHideSubchats,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: ChatRowShape.box,
          height: ChatRowShape.fold + 4,
          child: Center(
            child: AnimatedSwitcher(
              duration: controlMotionOf(context),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) =>
                  ScaleTransition(scale: animation, child: child),
              child: folded
                  ? Text(
                      '+$count',
                      style: TextStyle(
                        color: ink,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : Icon(Icons.expand_less_rounded, size: 16, color: ink),
            ),
          ),
        ),
      ),
    );
  }
}

/// Adapts the visible family to themed rows for the lazy list.
class AgentChatListRows {
  final shells = <Chat>[];
  final items =
      <
        ({Chat chat, ChatFamilyLines lines, int descendants, Color? foldColour})
      >[];
  final Map<String, int> indices;

  AgentChatListRows._(ChatFamilyRows<Chat> visible)
    : indices = visible.indices {
    Color? colour;
    for (final row in visible.rows) {
      if (row.item.agent == 'shell' && row.item.live) shells.add(row.item);
      if (row.depth == 0) colour = chatProjectColour(row.item);
      items.add((
        chat: row.item,
        descendants: row.descendants,
        foldColour: switch (row.foldedAttention) {
          ChatFamilyAttention.needsInput => AppColors.overdue,
          ChatFamilyAttention.failed => AppColors.danger,
          ChatFamilyAttention.limited => AppColors.limit,
          ChatFamilyAttention.none => null,
        },
        lines: ChatFamilyLines(
          depth: row.depth,
          through: row.through,
          opens: row.opens,
          folds: row.descendants > 0,
          colour: colour,
        ),
      ));
    }
  }

  factory AgentChatListRows(List<(Chat, int)> family, Set<String> folded) =>
      AgentChatListRows._(
        ChatFamilyRows([
          for (final (chat, depth) in family)
            (
              item: chat,
              id: chat.id,
              depth: depth,
              attention: switch (chat.state) {
                ChatState.asking ||
                ChatState.yourTurn => ChatFamilyAttention.needsInput,
                ChatState.failed => ChatFamilyAttention.failed,
                ChatState.limited => ChatFamilyAttention.limited,
                _ => ChatFamilyAttention.none,
              },
            ),
        ], folded),
      );
}

/// The lines tying a subchat to the chat above it: down from its parent's
/// logo, an elbow into its own, carried on down while a later sibling,
/// or an ancestor's later sibling, is still to
/// come; and down from its own logo to its first subchat, while they are
/// unfolded.
class ChatFamilyLines extends StatelessWidget {
  final int depth;

  /// Generations whose line runs on through this row to one below.
  final ChatFamilyBranch? through;

  /// Whether its own subchats are listed under it.
  final bool opens;

  /// Whether a fold stands under its logo, which the line starts below.
  final bool folds;
  final Color? colour;

  const ChatFamilyLines({
    super.key,
    required this.depth,
    required this.through,
    required this.opens,
    required this.folds,
    required this.colour,
  });

  /// Whether a row draws any line at all.
  bool get draws => depth > 0 || opens;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final brightness = Theme.of(context).brightness;
    final custom = context.select<SettingsProvider?, Color?>(
      (settings) => settings?.look.colourOf(Surface.subchatLines, brightness),
    );
    return Semantics(
      label: depth > 0 ? S.of(context).subchats : null,
      child: CustomPaint(
        painter: _FamilyPainter(
          depth: depth,
          through: through,
          opens: opens,
          folds: folds,
          colour: custom ?? (colour ?? p.muted).withValues(alpha: 0.7),
          rtl: Directionality.of(context) == TextDirection.rtl,
        ),
      ),
    );
  }
}

class _FamilyPainter extends CustomPainter {
  final int depth;
  final ChatFamilyBranch? through;
  final bool opens;
  final bool folds;
  final Color colour;
  final bool rtl;

  _FamilyPainter({
    required this.depth,
    required this.through,
    required this.opens,
    required this.folds,
    required this.colour,
    required this.rtl,
  });

  /// The middle of the logo of a chat [depth] deep: past three generations
  /// rows are set in no further.
  static double middleOf(int depth) =>
      ChatRowShape.step * depth.clamp(0, 3) + ChatRowShape.box / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colour
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    double x(double from) => rtl ? size.width - from : from;
    for (var branch = through; branch != null && branch.depth > 0;) {
      final g = branch.depth;
      branch = branch.next;
      if (g == depth) continue;
      canvas.drawLine(
        Offset(x(middleOf(g - 1)), 0),
        Offset(x(middleOf(g - 1)), size.height),
        paint,
      );
    }
    final logo = ChatRowShape.logoOf(depth);
    if (depth > 0) {
      final at = middleOf(depth - 1);
      final mid = ChatRowShape.top + logo / 2;
      final end = middleOf(depth) - logo / 2 - 3;
      const r = 6.0;
      final elbow = Path()
        ..moveTo(x(at), 0)
        ..lineTo(x(at), mid - r)
        ..quadraticBezierTo(x(at), mid, x(at + r), mid)
        ..lineTo(x(end), mid);
      canvas.drawPath(elbow, paint);
      if (through?.depth == depth) {
        canvas.drawLine(
          Offset(x(at), mid - r),
          Offset(x(at), size.height),
          paint,
        );
      }
    }
    if (opens) {
      final from =
          ChatRowShape.top + logo + 4 + (folds ? ChatRowShape.fold + 2 : 0);
      if (from < size.height) {
        canvas.drawLine(
          Offset(x(middleOf(depth)), from),
          Offset(x(middleOf(depth)), size.height),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_FamilyPainter old) =>
      old.depth != depth ||
      old.opens != opens ||
      old.folds != folds ||
      old.colour != colour ||
      old.rtl != rtl ||
      old.through != through;
}

/// Links to the parent and children of a full-page conversation.
class ChatFamilyStrip extends StatelessWidget {
  final Chat? parent;
  final List<Chat> children;
  final ValueChanged<String> onOpen;

  /// A subchat begun from it, the strip's last pill (asked 2026-12-01: in
  /// sight beside its subchats, not in the menu); null where its computer
  /// can't.
  final ValueChanged<BuildContext>? onSubchat;

  const ChatFamilyStrip({
    super.key,
    required this.parent,
    required this.children,
    required this.onOpen,
    this.onSubchat,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final parent = this.parent;
    if (parent == null && children.isEmpty && onSubchat == null) {
      return const SizedBox.shrink();
    }
    Widget glass(Widget pill) =>
        ScrollGlass.of(context) == null ? pill : ChatHeaderGlass(child: pill);
    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
        children: [
          if (parent != null)
            glass(
              _FamilyPill(
                chat: parent,
                onOpen: () => onOpen(parent.id),
                icon: Icons.arrow_upward_rounded,
                label: s.subchatOf,
              ),
            ),
          for (final sub in children)
            glass(
              _FamilyPill(
                chat: sub,
                onOpen: () => onOpen(sub.id),
                icon: Icons.subdirectory_arrow_right_rounded,
                label: s.subchats,
              ),
            ),
          if (onSubchat case final begin?) glass(_NewSubchatPill(onTap: begin)),
        ],
      ),
    );
  }
}

class _NewSubchatPill extends StatelessWidget {
  final ValueChanged<BuildContext> onTap;

  const _NewSubchatPill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Island.around(
      onGround: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => onTap(context),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(10, 0, 14, 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 16, color: p.muted),
                const SizedBox(width: 4),
                Text(
                  S.of(context).newSubchat,
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FamilyPill extends StatelessWidget {
  final Chat chat;
  final IconData icon;
  final VoidCallback onOpen;

  /// What it is to this chat, for a reader that can't see the arrow.
  final String label;

  const _FamilyPill({
    required this.chat,
    required this.icon,
    required this.onOpen,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final content = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The way to its parent marked; a subchat is its logo.
              if (icon == Icons.arrow_upward_rounded) ...[
                Icon(icon, size: 14, color: p.muted, semanticLabel: label),
                const SizedBox(width: 4),
              ],
              Semantics(
                label: icon == Icons.arrow_upward_rounded ? null : label,
                child: ChatLogo(
                  chat: chat,
                  size: 18,
                  ground: Island.colourOver(
                    context,
                    p.bg,
                    surface: Surface.chatIslands,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  chat.name.isEmpty ? unnamedChatLabel(chat) : chat.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.text, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Island.around(onGround: true, child: content),
    );
  }
}

/// A subchat begun from this chat, where it was in the talk: a line of
/// the chat's own, centred, that opens it.
class ChatBegunLine extends StatelessWidget {
  final Chat chat;

  final VoidCallback onOpen;

  const ChatBegunLine({super.key, required this.chat, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      child: Center(
        child: SelectionContainer.disabled(
          child: SurfaceBox(
            surface: Surface.pills,
            radius: BorderRadius.circular(99),
            colour: p.panelHi,
            child: Material(
              color: Colors.transparent,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 5, 12, 5),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ChatLogo(
                        chat: chat,
                        size: 16,
                        ground: _groundOf(context, Surface.pills, p.panelHi),
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${S.of(context).subchatBegun} · ',
                                style: TextStyle(color: p.muted),
                              ),
                              TextSpan(
                                text: chat.name.isEmpty
                                    ? unnamedChatLabel(chat)
                                    : chat.name,
                                style: TextStyle(
                                  color: p.text,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tabs as words with a bar under the one on show: a profile's subchats,
/// pull requests, files and links.
class ChatProfileTabs<T> extends StatelessWidget {
  final T on;
  final ValueChanged<T> onPick;

  /// Each tab's value, name and bar colour.
  final List<(T, String, Color)> tabs;

  const ChatProfileTabs({
    super.key,
    required this.on,
    required this.onPick,
    required this.tabs,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    Widget tab(T id, String name, Color bar) {
      final shown = id == on;
      return Semantics(
        selected: shown,
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onPick(id),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: IntrinsicWidth(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    style: TextStyle(
                      color: shown ? p.text : p.muted,
                      fontSize: 15,
                      fontWeight: shown ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Container(
                    height: 2.5,
                    decoration: BoxDecoration(
                      color: shown ? bar : Colors.transparent,
                      borderRadius: BorderRadius.circular(1.25),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [for (final (id, name, bar) in tabs) tab(id, name, bar)],
      ),
    );
  }
}

/// The task a chat was made for, pinned under its head as a messenger pins
/// a message: when it is due, and its title; a tap opens it. Nothing while
/// it is not on this device.
class ChatTaskBar extends StatefulWidget {
  final String uuid;

  const ChatTaskBar({super.key, required this.uuid});

  @override
  State<ChatTaskBar> createState() => _TaskBarState();
}

class _TaskBarState extends State<ChatTaskBar> {
  late Future<Task?> _task = AppDatabase.instance.taskByUuid(widget.uuid);

  @override
  void didUpdateWidget(ChatTaskBar old) {
    super.didUpdateWidget(old);
    if (old.uuid != widget.uuid) {
      _task = AppDatabase.instance.taskByUuid(widget.uuid);
    }
  }

  Future<void> _open(Task task) async {
    await openTaskForm(context, task: task);
    // Read again: it may have been changed there.
    if (mounted) {
      setState(() => _task = AppDatabase.instance.taskByUuid(widget.uuid));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return FutureBuilder<Task?>(
      future: _task,
      builder: (context, snap) {
        final task = snap.data;
        if (task == null) return const SizedBox.shrink();
        final due = task.due;
        // In its own colour, as its card is.
        final colour = colorOfTask(
          task,
          Provider.of<TaskProvider?>(
            context,
            listen: false,
          )?.listById(task.listId),
          fallback: AppTheme.accentOf(context).color,
        );
        final when = due == null
            ? null
            : task.hasTime
            ? '${Dates.day(due)} ${Dates.time(due)}'
            : Dates.day(due);
        return SurfaceBox(
          surface: Surface.panel,
          colour: p.panel,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _open(task),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 7, 16, 7),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 32,
                      decoration: BoxDecoration(
                        color: colour,
                        borderRadius: BorderRadius.circular(1.5),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            when == null ? s.chatTask : '${s.chatTask} · $when',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Color.lerp(colour, p.text, 0.35),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            task.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: task.done ? p.muted : p.text,
                              fontSize: 13.5,
                              decoration: task.done
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (task.done)
                      Icon(Icons.check_rounded, size: 18, color: p.faint),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
