import 'dart:async' show unawaited;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';

import '../l10n/strings.dart';
import '../mcp/allows.dart' show refusedByAuto;
import '../mcp/usage.dart' show CarryOn, ChatUsage, CutOff;
import '../services/agents.dart';
import '../services/chat_files.dart';
import '../services/chat_photos.dart';
import '../services/chat_unread.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart' show Surface;
import '../utils/dates.dart';
import 'chat_usage.dart' show limitBrief, limitLifts, limitSpan;
import 'control_motion.dart';
import 'limit_ring.dart';
import 'markdown_text.dart';
import 'photo_viewer.dart';
import 'popups.dart';
import 'surface_box.dart';
import 'surface_places.dart';

/// A line of the chat's own among what was said, such as a subchat begun
/// from it: [line] shown above the first item said after [at].
typedef TalkMark = ({String id, DateTime at, Widget line});

/// A chat with an agent as a chat: the user's words on the right, the
/// agent's messages on the left in Markdown, each tool it used as one
/// line that opens to what it did, questions of permission with their
/// buttons — the same for Claude and Codex, whatever their terminals look
/// like.
///
/// It stays at the foot while the newest words are being written, unless
/// the reader has scrolled up: then nothing moves under them, as what
/// comes is added below.
class TalkView extends StatefulWidget {
  final TalkFeed feed;

  /// The latest locally sent message and its draft's position on screen.
  final ({String id, Offset origin})? sentFrom;

  /// Whether a turn is under way, for the line at the foot that says so.
  final bool working;

  /// A question answered: [answers] by each question's words, for those
  /// asked of the user.
  final void Function(String item, String choice, Map<String, String> answers)
  onAnswer;

  /// When the saved retry is due, and the switch that schedules or cancels it.
  /// The switch is offered only where the worker can leave messages for later.
  final DateTime? carryOnAt;
  final bool savingCarryOn;
  final ValueChanged<ChatItem>? onCarry;

  /// A tool Claude's auto mode refused, to be allowed from now on; null
  /// where nothing can be (another agent's chat).
  final ValueChanged<ChatItem>? onAllow;

  /// What the chat has spent, for which limit stopped it.
  final ChatUsage? usage;

  /// Room left at the top and foot of the list.
  final EdgeInsets padding;

  /// Extra viewport behind the composer and system gesture area, also
  /// reserved in the scroll extent so the latest message settles above it.
  final double bottomOverlap;

  /// Where the chat was last read on the device, so it opens at what came
  /// while it was left, marked, and keeps how far it is read now; null to
  /// open at the foot and mark nothing.
  final ChatUnread? unread;

  /// Lines of its own among what was said, by when; those after the last
  /// item at the foot.
  final List<TalkMark> marks;

  /// The composer action for a swipe on this message, when it can be quoted.
  final VoidCallback? Function(ChatItem item)? replyAction;

  /// Opens the actions for a message.
  final void Function(ChatItem item, BuildContext bubble, bool read)? onMessage;

  /// Route gestures sit inside text selection so they can claim a drag
  /// before selection, while horizontal scroll views can still claim it first.
  final Widget Function(Widget child)? wrapScroll;

  const TalkView({
    super.key,
    required this.feed,
    required this.working,
    required this.onAnswer,
    this.sentFrom,
    this.carryOnAt,
    this.savingCarryOn = false,
    this.onCarry,
    this.onAllow,
    this.usage,
    this.padding = EdgeInsets.zero,
    this.bottomOverlap = 0,
    this.unread,
    this.marks = const [],
    this.onMessage,
    this.replyAction,
    this.wrapScroll,
  });

  @override
  State<TalkView> createState() => _TalkViewState();
}

class _TalkViewState extends State<TalkView>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final _scroll = _TalkScrollController(
    () => _atFoot,
    () => _placing ? widget.padding.top + 8 : null,
    () => _historyExtent,
    _toolScrollCorrection,
  );

  /// How tall what stands above the live boundary is, the room at the top
  /// with it, as last laid out: what the scroll can go up by.
  double _historyExtent = 0;
  final _open = <String>{};

  /// Runs of tools opened by a tap, and the one under way shut by one: by
  /// their first item's id.
  final _openRuns = <String>{};
  final _shutRuns = <String>{};
  final _runMotion = <String, AnimationController>{};
  late final _sendMotion = AnimationController(vsync: this, value: 1);

  /// The last item read when the chat was left before, as kept on the
  /// device; null for a chat opened at its foot, unmarked.
  int? _seen;

  /// Whether where it opens is known: what it was last read through, and
  /// its pages read back to there.
  bool _placed = false;
  bool _opening = false;

  /// Opened at the first thing unread, held at the top until laid out.
  bool _placing = false;

  /// The latest item the reader has had in view; what comes after it is
  /// counted on the button down and left unread on leaving.
  int _readThrough = -1;
  bool _checkingRead = false;

  /// Scrolled far enough up for the button down to be worth showing.
  bool _far = false;
  var _liveStart = GlobalKey();

  /// History grows up from this sequence, newer rows down. The split starts
  /// at the unread marker or the foot, and can move to a tapped tool in history.
  int? _splitSeq;
  int _split = 0;
  int? _historyEnd;

  ({String id, GlobalKey key, double top, bool run})? _toolAnchor;
  bool _movingBoundary = false;

  /// Whether the foot is in view, so what comes is followed.
  bool _atFoot = true;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
    _scroll.addListener(_scrolled);
    WidgetsBinding.instance.addObserver(this);
    _place();
  }

  /// Where the chat opens: at its foot, as it always did, with nothing
  /// unread said of it; else at the first thing unread, read back to.
  void _place() {
    final unread = widget.unread;
    final feed = widget.feed;
    unread?.opened(feed.chat);
    if (unread == null || (feed.loaded && unread.unreadOf(feed.chat) == 0)) {
      _placed = true;
      _readThrough = feed.latestConfirmedSeq;
      return;
    }
    unawaited(_openUnread());
  }

  Future<void> _openUnread() async {
    if (_opening || _placed) return;
    _opening = true;
    final feed = widget.feed;
    try {
      final seen = await ChatUnread.seenOf(feed.chat);
      if (!mounted || feed != widget.feed) return;
      await feed.readBack(seq: seen.seq, since: seen.since);
      // Not read at all yet: tried again as the first page comes.
      if (!mounted || feed != widget.feed || !feed.loaded) return;
      setState(() {
        _seen = seen.seq ?? _seenBy(feed, seen.since);
        _readThrough = _seen!;
        _placed = true;
      });
    } finally {
      _opening = false;
    }
  }

  /// For a chat never read here, the last item said by [since].
  static int _seenBy(TalkFeed feed, DateTime? since) {
    final items = feed.items;
    final last = items.lastWhere(
      (item) => since == null || item.at == null || !item.at!.isAfter(since),
      orElse: () => const ChatItem(id: '', seq: -1, kind: '', body: {}),
    );
    if (last.seq >= 0 || feed.historyComplete || items.isEmpty) return last.seq;
    // Read back as far as it would go, not there yet: from what was read.
    return items.first.seq - 1;
  }

  /// What the reader has had in view kept as read: on leaving the chat, or
  /// the app. What is below it stays unread, counted in the list.
  void _keepSeen([TalkFeed? left]) {
    final unread = widget.unread;
    if (unread == null || !_placed) return;
    final feed = left ?? widget.feed;
    final through = max(_readThrough, _seen ?? -1);
    if (through < 0) return;
    unawaited(
      unread.read(feed.chat, through, left: _unreadAfter(feed, through)),
    );
  }

  /// The agent's words and questions said after [seq].
  static int _unreadAfter(TalkFeed feed, int seq) {
    final latest = feed.latestConfirmedSeq;
    return feed.items
        .where((item) => item.seq > seq && item.seq <= latest)
        .where(_Layout.counts)
        .length;
  }

  /// The latest item whose top has come into view, once this frame is
  /// laid out: what the reader has had the chance to read.
  void _trackRead() {
    if (!_placed || _checkingRead) return;
    _checkingRead = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkingRead = false;
      if (!mounted || !_scroll.hasClients) return;
      final feed = widget.feed;
      if (_atFoot) {
        _readThrough = max(_readThrough, feed.latestConfirmedSeq);
        return;
      }
      final sliver = _liveStart.currentContext?.findRenderObject();
      if (sliver is! RenderSliverMultiBoxAdaptor) return;
      final viewport = RenderAbstractViewport.of(sliver);
      final bottom = _scroll.position.viewportDimension - widget.bottomOverlap;
      final items = feed.items;
      final latest = feed.latestConfirmedSeq;
      var through = _readThrough;
      for (
        var child = sliver.firstChild;
        child != null;
        child = sliver.childAfter(child)
      ) {
        final index = _split + sliver.indexOf(child);
        if (index >= items.length) continue;
        final seq = items[index].seq;
        if (seq > latest || seq <= through) continue;
        final top = child.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (top < bottom) through = seq;
      }
      if (through != _readThrough) setState(() => _readThrough = through);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _keepSeen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sendMotion.duration = controlMotionOf(context);
    if (_sendMotion.duration == Duration.zero) {
      _clearRunMotion();
      _sendMotion.value = 1;
    }
  }

  @override
  void didUpdateWidget(TalkView old) {
    super.didUpdateWidget(old);
    if (old.feed != widget.feed) {
      _keepSeen(old.feed);
      old.unread?.closed(old.feed.chat);
      old.feed.removeListener(_changed);
      widget.feed.addListener(_changed);
      _historyEnd = null;
      _splitSeq = null;
      _seen = null;
      _placed = false;
      _placing = false;
      _toolAnchor = null;
      _movingBoundary = false;
      _clearRunMotion();
      _sendMotion.value = 1;
      _readThrough = -1;
      _atFoot = true;
      _place();
    } else if (old.sentFrom != widget.sentFrom) {
      if (widget.sentFrom != null &&
          _atFoot &&
          _sendMotion.duration != Duration.zero) {
        _sendMotion.forward(from: 0);
      } else {
        _sendMotion.value = 1;
      }
    }
  }

  @override
  void dispose() {
    _keepSeen();
    widget.unread?.closed(widget.feed.chat);
    WidgetsBinding.instance.removeObserver(this);
    widget.feed.removeListener(_changed);
    _clearRunMotion();
    _sendMotion.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    // Its first page come: where it opens can be told now.
    if (!_placed) unawaited(_openUnread());
    setState(() {});
    // What came or went can bring the foot to the reader, or take it away,
    // with nothing scrolled; and history that does not yet fill the screen
    // leaves nothing to scroll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrolled();
    });
  }

  void _scrolled() {
    if (!_scroll.hasClients) return;
    final at = _scroll.position;
    final foot = at.pixels >= at.maxScrollExtent - 24;
    final far = at.pixels < at.maxScrollExtent - at.viewportDimension / 2;
    // Reaching the foot hides the count on the button down, so it is drawn
    // again even when the button was not far enough up to change.
    if (foot != _atFoot || far != _far) {
      setState(() {
        _atFoot = foot;
        _far = far;
      });
    }
    _trackRead();
    _nearTop();
  }

  /// Down to the newest, a long way jumped most of, the rest glided.
  Future<void> _toFoot() async {
    if (!_scroll.hasClients) return;
    final at = _scroll.position;
    var end = at.maxScrollExtent;
    if (end - at.pixels > at.viewportDimension * 2) {
      _scroll.jumpTo(end - at.viewportDimension);
    }
    var glide = const Duration(milliseconds: 280);
    // Items laid out on the way down are seldom as tall as guessed, so the
    // foot may have moved on from where the glide set out for: followed
    // until reached, unless the reader took over on the way.
    for (var tries = 0; tries < 4; tries++) {
      await _scroll.animateTo(end, duration: glide, curve: Curves.easeOutCubic);
      if (!mounted || !_scroll.hasClients) return;
      final now = _scroll.position;
      if ((now.pixels - end).abs() > 0.5 ||
          now.maxScrollExtent - now.pixels <= 0.5) {
        break;
      }
      end = now.maxScrollExtent;
      glide = const Duration(milliseconds: 160);
    }
    // Brought back from past the foot in layout, unheard by the listener.
    _scrolled();
  }

  /// Within a screen and a half of the earliest item read, the page before
  /// it is asked for.
  void _nearTop() {
    if (!_placed || !_scroll.hasClients || widget.feed.historyComplete) return;
    final at = _scroll.position;
    if (!at.hasContentDimensions) return;
    if (at.pixels - at.minScrollExtent < at.viewportDimension * 1.5) {
      widget.feed.wantOlder();
    }
  }

  void _toggle(String id) => setState(() {
    if (!_open.remove(id)) _open.add(id);
  });

  void _toggleTool(
    BuildContext row,
    ChatItem item,
    int index, {
    bool? runOpen,
  }) {
    final box = row.findRenderObject()! as RenderBox;
    final viewport = RenderAbstractViewport.of(box);
    final anchor = (
      id: item.id,
      key: GlobalKey(),
      top: box.localToGlobal(Offset.zero, ancestor: viewport).dy,
      run: runOpen != null,
    );
    setState(() {
      _toolAnchor = anchor;
      // History is laid out in reverse. Start the forward list at the tapped
      // row so even a long run can open below it without laying out its end.
      if (index < _split && _splitSeq != null) {
        _splitSeq = item.seq;
        _liveStart = GlobalKey();
        _movingBoundary = true;
      }
      if (runOpen == true) {
        _openRuns.remove(item.id);
        _shutRuns.add(item.id);
      } else if (runOpen == false) {
        _openRuns.add(item.id);
        _shutRuns.remove(item.id);
      } else if (!_open.remove(item.id)) {
        _open.add(item.id);
      }
    });
    if (runOpen != null) unawaited(_animateRun(item.id, open: !runOpen));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _toolAnchor != anchor) return;
      _toolAnchor = null;
      _movingBoundary = false;
      _scrolled();
    });
  }

  Future<void> _animateRun(String id, {required bool open}) async {
    final duration = controlMotionOf(context);
    if (duration == Duration.zero) return;
    final motion = _runMotion.putIfAbsent(
      id,
      () => AnimationController(
        vsync: this,
        value: open ? 0 : 1,
        animationBehavior: AnimationBehavior.preserve,
      ),
    );
    try {
      await motion
          .animateTo(
            open ? 1 : 0,
            duration: duration,
            curve: Curves.easeOutCubic,
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Include the final layout before releasing the held scroll offset.
      if (!mounted || _runMotion[id] != motion || motion.isAnimating) return;
      setState(() => _runMotion.remove(id));
      motion.dispose();
      _scrolled();
    });
  }

  void _clearRunMotion() {
    for (final motion in _runMotion.values) {
      motion.dispose();
    }
    _runMotion.clear();
  }

  double? _toolScrollCorrection(ScrollPosition at) {
    final anchor = _toolAnchor;
    // The run now grows down from the tapped header. Keep the current
    // offset through its height changes, including while the reader scrolls.
    if (anchor == null) return _runMotion.isEmpty ? null : 0;
    if (_movingBoundary) {
      _movingBoundary = false;
      // Put the new boundary near its old height so the row is laid out.
      final shift = at.viewportDimension - anchor.top - at.pixels;
      if (shift.abs() > 0.01) return shift;
    }
    final box = anchor.key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return 0;
    final viewport = RenderAbstractViewport.of(box);
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return top.isFinite ? top - anchor.top : 0;
  }

  Key? _toolAnchorKey(ChatItem item, {required bool run}) {
    final anchor = _toolAnchor;
    return anchor != null && anchor.id == item.id && anchor.run == run
        ? anchor.key
        : null;
  }

  /// What is laid out around the items, worked out once a build.
  late _Layout _layout;

  @override
  Widget build(BuildContext context) {
    final feed = widget.feed;
    final items = feed.items;
    final ready = feed.loaded && _placed;
    // History and unread placement can wait on the network; messages
    // already in the feed, including local sends, can be shown at once.
    if (!ready && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final end = ready
        ? _historyEnd ??= feed.latestConfirmedSeq
        : feed.latestConfirmedSeq;
    if (items.isEmpty && !widget.working) {
      final p = AppTheme.of(context);
      return Center(
        child: Text(
          S.of(context).chatEmpty,
          style: TextStyle(color: p.faint, fontSize: 14),
        ),
      );
    }
    _layout = _Layout.of(
      items,
      working: widget.working,
      seen: _seen,
      end: end,
      openRuns: _openRuns,
      shutRuns: _shutRuns,
      marks: widget.marks,
      mustOpen: (item) => widget.onAllow != null && refusedByAuto(item.body),
    );
    // Opened at what came while it was left, its line at the top; else at
    // the foot, after the latest.
    if (ready && _splitSeq == null) {
      final first = _layout.newCount > 0 ? _layout.newAt : null;
      _splitSeq = first == null ? end + 1 : items[first].seq;
      if (first != null) {
        _placing = true;
        _atFoot = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _placing = false;
          if (mounted) _scrolled();
        });
      } else {
        _atFoot = true;
      }
    }
    // Keep the boundary through feed updates so paging above it and receiving
    // messages below it preserve the scroll offsets on both sides.
    final boundary = _splitSeq ?? end + 1;
    final firstLive = items.indexWhere((item) => item.seq >= boundary);
    final split = _split = firstLive < 0 ? items.length : firstLive;
    final indices = {
      for (var i = 0; i < items.length; i++) ValueKey(items[i].id): i,
    };
    // Only the latest stop at the limit can be ticked, and only until the
    // user writes again: what was said after it stands in for carrying on.
    var live = items.lastIndexWhere(
      (item) => CarryOn.stops(item.kind, item.body),
    );
    if (live >= 0 && items.skip(live + 1).any((item) => item.kind == 'user')) {
      live = -1;
    }
    _trackRead();
    // Times under the user's words and under the agent's last answer to
    // them, not under every answer between its tools; the last turn's only
    // once it has ended, or the time would hop down as it went on.
    final stamped = <int>{};
    var answered = !widget.working;
    for (var i = items.length - 1; i >= 0; i--) {
      final kind = items[i].kind;
      if (kind == 'user') {
        stamped.add(i);
        answered = true;
      } else if (kind == 'text' && answered) {
        stamped.add(i);
        answered = false;
      }
    }
    final scroll = CustomScrollView(
      key: ObjectKey(feed),
      controller: _scroll,
      center: _liveStart,
      anchor: 1,
      slivers: [
        // The last sliver laid out above the boundary is told how tall
        // those between are, so the scroll knows where the top is.
        SliverLayoutBuilder(
          builder: (context, constraints) {
            final top = widget.padding.top + 8;
            _historyExtent = constraints.precedingScrollExtent + top;
            return SliverPadding(padding: EdgeInsets.only(top: top));
          },
        ),
        SliverList.builder(
          key: ObjectKey(_liveStart),
          itemCount: split,
          findChildIndexCallback: (key) {
            final i = indices[key];
            return i != null && i < split ? split - 1 - i : null;
          },
          itemBuilder: (context, i) {
            final index = split - 1 - i;
            return _tile(items, index, live, stamped.contains(index));
          },
        ),
        SliverList.builder(
          key: _liveStart,
          itemCount: items.length - split,
          findChildIndexCallback: (key) {
            final i = indices[key];
            return i != null && i >= split ? i - split : null;
          },
          itemBuilder: (context, i) {
            final index = split + i;
            return _tile(items, index, live, stamped.contains(index));
          },
        ),
        SliverToBoxAdapter(
          child: ValueListenableBuilder(
            valueListenable: feed.pieces,
            builder: (context, pieces, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final mark in _layout.footMarks)
                  KeyedSubtree(key: ValueKey('m${mark.id}'), child: mark.line),
                for (final MapEntry(key: id, value: text) in pieces.entries)
                  _Spaced(
                    key: ValueKey('w$id'),
                    top: 14,
                    child: _IncomingMessage(feed: feed, text: '$text ▍'),
                  ),
                if (widget.working && pieces.isEmpty)
                  const _Spaced(top: 14, child: _Working()),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.only(
            bottom: widget.padding.bottom + widget.bottomOverlap + 12,
          ),
        ),
      ],
    );
    // What is below what the reader has seen, counted on the button that
    // takes them down to it, as a messenger's has.
    final unread = _atFoot ? 0 : _unreadAfter(feed, _readThrough);
    final down = _far || unread > 0
        ? Positioned(
            right: 14,
            bottom: widget.padding.bottom + widget.bottomOverlap + 12,
            child: _DownButton(count: unread, onTap: _toFoot),
          )
        : null;
    return LayoutBuilder(
      builder: (context, box) {
        final height = box.maxHeight + widget.bottomOverlap;
        return OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: height,
          maxHeight: height,
          child: Stack(
            children: [
              Positioned.fill(
                child: SelectionArea(
                  child: widget.wrapScroll?.call(scroll) ?? scroll,
                ),
              ),
              ?down,
            ],
          ),
        );
      },
    );
  }

  /// [list]'s item [i], spaced from the one above it: tools in a run sit
  /// close, as one block of work.
  Widget _tile(List<ChatItem> list, int i, int live, bool stamp) {
    final item = list[i];
    final layout = _layout;
    final run = layout.runOf[i];
    final motion = _runMotion[run?.id];
    // Folded into the run of tools it is part of: nothing of its own.
    if (layout.hidden(i) && motion == null) {
      return SizedBox.shrink(key: ValueKey(item.id));
    }
    final tile = _itemTile(list, i, live, stamp);
    final day = layout.dayAt[i];
    final news = layout.newAt == i ? layout.newCount : 0;
    final marks = layout.marksAt[i] ?? const <TalkMark>[];
    // A day's pill, what happened before the item, and the line over what
    // came while the chat was left, above the item they begin with.
    final row = day == null && news == 0 && marks.isEmpty
        ? tile
        : Column(
            key: ValueKey(item.id),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (day != null) _DayPill(day: day, first: i == 0),
              for (final mark in marks)
                KeyedSubtree(key: ValueKey('m${mark.id}'), child: mark.line),
              if (news > 0) _NewSince(count: news),
              KeyedSubtree(key: const ValueKey('item'), child: tile),
            ],
          );
    return run == null || i == run.start
        ? row
        : _RunReveal(
            key: ValueKey(item.id),
            motion: motion,
            open: layout.open(run),
            child: row,
          );
  }

  Widget _itemTile(List<ChatItem> list, int i, int live, bool stamp) {
    final item = list[i];
    final above = i > 0 ? list[i - 1] : null;
    final close = above != null && _small(above) && _small(item);
    final at = item.at;
    final layout = _layout;
    final run = layout.runOf[i];
    if (run != null) {
      final open = layout.open(run);
      final shown = _shown(item, i, live);
      final first = run.start == i;
      return _Spaced(
        key: ValueKey(item.id),
        top: first ? (above == null ? 0 : 14) : 4,
        child: first
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _RunHead(
                    key: _toolAnchorKey(item, run: true),
                    items: list.sublist(run.start, run.end + 1),
                    open: open,
                    onTap: (row) {
                      if (!run.mustOpen) {
                        _toggleTool(row, item, i, runOpen: open);
                      }
                    },
                  ),
                  _RunReveal(
                    motion: _runMotion[run.id],
                    open: open,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 12,
                        top: 6,
                      ),
                      child: shown,
                    ),
                  ),
                ],
              )
            : Padding(
                padding: const EdgeInsetsDirectional.only(start: 12),
                child: shown,
              ),
      );
    }
    final files = item.body['files'];
    if ((item.kind == 'text' ||
            (item.kind == 'user' && item.body['sender'] is! Map)) &&
        files is List &&
        files.isNotEmpty &&
        isChatPhoto(files.last)) {
      final attachments = _ChatAttachments(
        feed: widget.feed,
        files: files,
        right: item.kind == 'user',
        caption: item.text,
        at: at,
        stamp: stamp,
        onActions: _messageActions(item, i),
      );
      return _Spaced(
        key: ValueKey(item.id),
        top: above == null ? 0 : 8,
        child: _messageRow(
          item,
          i,
          item.kind == 'user'
              ? Align(
                  alignment: Alignment.centerRight,
                  child: _MessageLift(
                    lift: _liftFor(item.id),
                    child: attachments,
                  ),
                )
              : attachments,
        ),
      );
    }
    final message = item.kind == 'text'
        ? _IncomingMessage(
            feed: widget.feed,
            text: item.text,
            files: files,
            at: stamp ? at : null,
            onActions: _messageActions(item, i),
          )
        : _shown(item, i, live);
    return _Spaced(
      key: ValueKey(item.id),
      top: above == null ? 0 : (close ? 4 : 14),
      child: _messageRow(
        item,
        i,
        stamp &&
                at != null &&
                !_carriedOn(item) &&
                item.kind != 'text' &&
                !(item.kind == 'user' && item.body['sender'] is! Map)
            ? _Stamped(at: at, child: message)
            : message,
      ),
    );
  }

  _SendLift? _liftFor(String id) {
    final from = widget.sentFrom;
    if (from == null || from.id != id || _sendMotion.isCompleted) return null;
    return (origin: from.origin, motion: _sendMotion);
  }

  bool _isMessage(ChatItem item) =>
      (item.kind == 'text' || item.kind == 'user') &&
      !_carriedOn(item) &&
      item.body['edit'] == null;

  ValueChanged<BuildContext>? _messageActions(ChatItem item, int i) =>
      widget.onMessage != null &&
          _isMessage(item) &&
          (widget.replyAction != null ||
              item.text.trim().isNotEmpty ||
              widget.feed.canReact(item) ||
              (item.kind == 'user' &&
                  item.body['sender'] is! Map &&
                  item.at != null))
      ? (bubble) => widget.onMessage!(item, bubble, _layout.answered(i))
      : null;

  Widget _messageRow(ChatItem item, int i, Widget message) {
    final bubble = _isMessage(item)
        ? _SwipeReply(onReply: widget.replyAction?.call(item), child: message)
        : message;
    final emoji = item.reaction?.emoji;
    if (emoji == null) return bubble;
    final actions = _messageActions(item, i);
    final right = item.kind == 'user' && item.body['sender'] is! Map;
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        bubble,
        Align(
          alignment: right ? Alignment.centerRight : Alignment.centerLeft,
          child: SelectionContainer.disabled(
            child: Builder(
              builder: (context) => IconButton(
                tooltip: S.of(context).chatReaction,
                style: IconButton.styleFrom(
                  backgroundColor: p.panelHi,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: actions == null ? null : () => actions(context),
                icon: Text(emoji, style: const TextStyle(fontSize: 16)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _shown(ChatItem item, int i, int live) => switch (item.kind) {
    'user' when _carriedOn(item) => _Note(
      text: item.text.trim() == CutOff.words
          ? S.of(context).chatCarriedOnCut
          : S.of(context).chatCarriedOn,
      error: false,
      icon: Icons.play_arrow_rounded,
    ),
    // What the agent was told of an edit, shown as a note of it.
    'user' when item.body['edit'] != null => _Note(
      text: S.of(context).chatEditedNote(item.text.trim().split('\n').first),
      error: false,
      icon: Icons.edit_outlined,
    ),
    'user' => _Said(
      text: item.text,
      files: item.body['files'],
      feed: widget.feed,
      sender: item.body['sender'],
      at: item.at,
      read: _layout.answered(i),
      pending: TalkFeed.pending(item),
      edited: item.body['edited'] == true,
      lift: _liftFor(item.id),
      onTap: _messageActions(item, i),
    ),
    'thinking' => _Thinking(
      text: item.text,
      open: _open.contains(item.id),
      onTap: () => _toggle(item.id),
    ),
    'tool' => _Tool(
      key: _toolAnchorKey(item, run: false),
      body: item.body,
      open: _open.contains(item.id),
      onTap: (row) => _toggleTool(row, item, i),
      onAllow: widget.onAllow == null || !refusedByAuto(item.body)
          ? null
          : () => widget.onAllow!(item),
    ),
    'ask' when item.body['questions'] is List => _Questions(
      body: item.body,
      onAnswer: (choice, answers) => widget.onAnswer(item.id, choice, answers),
    ),
    'ask' => _Ask(
      body: item.body,
      onAnswer: (choice) => widget.onAnswer(item.id, choice, const {}),
    ),
    // Only the latest stop is drawn whole; those before are a line.
    _ when CarryOn.stops(item.kind, item.body) && i == live => _Limit(
      stopped: item.at ?? DateTime.now(),
      resets: item.body['resets'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (item.body['resets'] as num).round(),
            )
          : null,
      usage: widget.usage,
      carryOnAt: widget.carryOnAt,
      savingCarryOn: widget.savingCarryOn,
      onTap: widget.onCarry != null ? () => widget.onCarry!(item) : null,
    ),
    _ when CarryOn.stops(item.kind, item.body) => _Note(
      text: S.of(context).chatAtLimit,
      error: false,
      icon: Icons.pause_circle_outline_rounded,
    ),
    _ => _Note(text: item.text, error: item.body['error'] == true),
  };

  static bool _small(ChatItem item) =>
      item.kind == 'tool' || item.kind == 'thinking';

  /// The words a chat is told to carry on with once the limit is lifted,
  /// or after its program was cut off: the app's doing, not the user's,
  /// so not drawn as theirs.
  static bool _carriedOn(ChatItem item) =>
      item.kind == 'user' &&
      item.body['sender'] is! Map &&
      (item.text.trim() == CarryOn.words || item.text.trim() == CutOff.words);
}

class _TalkScrollController extends ScrollController {
  final bool Function() followsFoot;

  /// While a chat opens at its first thing unread: the room above it, under
  /// the head; null otherwise.
  final double? Function() placesAt;

  /// How tall what stands above the list's middle is, as last laid out.
  final double Function() historyExtent;

  final double? Function(ScrollPosition) toolScrollCorrection;

  _TalkScrollController(
    this.followsFoot,
    this.placesAt,
    this.historyExtent,
    this.toolScrollCorrection,
  ) : super(keepScrollOffset: false);

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TalkScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    followsFoot: followsFoot,
    placesAt: placesAt,
    historyExtent: historyExtent,
    toolScrollCorrection: toolScrollCorrection,
  );
}

class _TalkScrollPosition extends ScrollPositionWithSingleContext {
  final bool Function() followsFoot;
  final double? Function() placesAt;
  final double Function() historyExtent;
  final double? Function(ScrollPosition) toolScrollCorrection;
  double? _toolOffset;

  _TalkScrollPosition({
    required super.physics,
    required super.context,
    required super.oldPosition,
    required this.followsFoot,
    required this.placesAt,
    required this.historyExtent,
    required this.toolScrollCorrection,
  }) : super(keepScrollOffset: false);

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // The list's middle stands at the viewport's foot, and the viewport
    // lets it be scrolled down to there however little stands above it:
    // in a chat just begun, all of it live, the first words could be
    // pulled down to the foot under an empty screen. The top goes no
    // lower than the screen's top, nor the foot higher than the screen's;
    // a chat opened at what is unread is placed within that.
    final top = viewportDimension - historyExtent();
    if (top > minScrollExtent) {
      minScrollExtent = min(top, maxScrollExtent);
    }
    // The list's middle, where what is unread begins, at the top under the
    // head: a viewport down from where it sits at the bottom. Kept there
    // through the first frame's layouts, as the lists below it are laid
    // out and their length guessed better; all of it fitting, the foot.
    if (placesAt() case final room?) {
      final target = (viewportDimension - room).clamp(
        minScrollExtent,
        maxScrollExtent,
      );
      if ((pixels - target).abs() > 0.01) {
        correctPixels(target);
        return false;
      }
      return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    }
    if (toolScrollCorrection(this) case final shift?) {
      final target = pixels + shift;
      // Holding a tool in place may leave room above a short chat when it
      // opens, or below the last message when it closes after scrolling.
      _toolOffset = target < minScrollExtent || target > maxScrollExtent
          ? target
          : null;
      minScrollExtent = min(minScrollExtent, target);
      maxScrollExtent = max(maxScrollExtent, target);
      if ((pixels - target).abs() > 0.01) {
        correctPixels(target);
        return false;
      }
      return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    }
    if (_toolOffset case final offset?) {
      // Retire that extra room once the reader scrolls back into the chat.
      if (pixels >= minScrollExtent && pixels <= maxScrollExtent) {
        _toolOffset = null;
      } else {
        minScrollExtent = min(minScrollExtent, offset);
        maxScrollExtent = max(maxScrollExtent, offset);
      }
    }
    if (pixels < minScrollExtent - 0.01) {
      correctPixels(minScrollExtent);
      return false;
    }
    // Set the visible end during layout, before any frame can paint the
    // previous offset. A reader farther up keeps their existing offset.
    // Past the foot, as when the items jumped down to are shorter than
    // guessed, it is brought back to it: the list clamps, so nothing else
    // would, and the empty room under the latest would stay.
    if ((followsFoot() &&
                (!hasContentDimensions ||
                    this.maxScrollExtent != maxScrollExtent) ||
            pixels > maxScrollExtent) &&
        (pixels - maxScrollExtent).abs() > 0.01) {
      correctPixels(maxScrollExtent);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// "14:05" today, "Yesterday 14:05" or "Nov 20 14:05" before — on the
/// app's clock.
String _when(BuildContext context, DateTime at) {
  final time = Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context));
  return DateUtils.isSameDay(at, DateTime.now())
      ? time
      : '${Dates.dayWord(at) ?? Dates.shortDay(at)} $time';
}

/// "14:05": the day is on its pill above.
String _time(BuildContext context, DateTime at) =>
    Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context));

/// [child] with when it was said under it, faint, on its side: kept out
/// of a selection, so words copied from the chat come without times.
class _Stamped extends StatelessWidget {
  final DateTime at;
  final Widget child;

  const _Stamped({required this.at, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        child,
        Padding(
          padding: EdgeInsets.only(top: 4, left: 2, right: 6),
          child: SelectionContainer.disabled(
            child: Text(
              _time(context, at),
              style: TextStyle(color: p.faint, fontSize: 11.5),
            ),
          ),
        ),
      ],
    );
  }
}

class _Spaced extends StatelessWidget {
  final double top;
  final Widget child;

  const _Spaced({super.key, required this.top, required this.child});

  @override
  Widget build(BuildContext context) =>
      Padding(padding: EdgeInsets.fromLTRB(16, top, 16, 0), child: child);
}

class _SwipeReply extends StatefulWidget {
  final VoidCallback? onReply;
  final Widget child;

  const _SwipeReply({required this.onReply, required this.child});

  @override
  State<_SwipeReply> createState() => _SwipeReplyState();
}

class _SwipeReplyState extends State<_SwipeReply>
    with SingleTickerProviderStateMixin {
  static const _commitDistance = 56.0;
  static const _maxPull = 52.0;
  late final AnimationController _pull;
  Offset? _start;

  @override
  void initState() {
    super.initState();
    _pull = AnimationController(vsync: this, upperBound: _maxPull);
  }

  @override
  void didUpdateWidget(_SwipeReply oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onReply == null) _settle();
  }

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    final start = _start;
    if (start == null || MediaQuery.disableAnimationsOf(context)) return;
    final travel = start - details.globalPosition;
    final slop = computeHitSlop(
      details.kind ?? PointerDeviceKind.touch,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    _pull.value = (travel.dx - slop).clamp(0, _maxPull);
  }

  void _settle() {
    if (_start == null) return;
    _start = null;
    final duration = controlMotionOf(context);
    if (duration == Duration.zero) {
      _pull.value = 0;
    } else {
      _pull.animateTo(0, duration: duration, curve: Curves.easeOutCubic);
    }
  }

  void _end(DragEndDetails details) {
    final start = _start;
    if (start == null) return;
    final travel = start - details.globalPosition;
    _settle();
    final reply = widget.onReply;
    if (reply != null &&
        travel.dx >= _commitDistance &&
        travel.dx > travel.dy.abs()) {
      unawaited(HapticFeedback.selectionClick());
      reply();
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    // Flutter ends an accepted drag even when its pointer is cancelled.
    onPointerCancel: (_) => _settle(),
    child: RawGestureDetector(
      excludeFromSemantics: true,
      gestures: {
        if (widget.onReply != null)
          _ReplyDrag: GestureRecognizerFactoryWithHandlers<_ReplyDrag>(
            _ReplyDrag.new,
            (drag) => drag
              ..onStart = (details) {
                _pull.stop();
                _start = details.globalPosition;
              }
              ..onUpdate = _update
              ..onEnd = _end
              ..onCancel = _settle,
          ),
      },
      child: AnimatedBuilder(
        animation: _pull,
        child: widget.child,
        builder: (context, child) {
          final pull = _pull.value;
          return ClipRect(
            clipBehavior: pull == 0 ? Clip.none : Clip.hardEdge,
            child: Stack(
              alignment: Alignment.centerRight,
              fit: StackFit.passthrough,
              children: [
                Transform.translate(offset: Offset(-pull, 0), child: child),
                if (pull > 0)
                  Positioned(
                    right: (pull - 24) / 2,
                    child: ExcludeSemantics(
                      child: Transform.scale(
                        scale: pull / _maxPull,
                        child: Icon(
                          Icons.reply_rounded,
                          size: 24,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

class _ReplyDrag extends HorizontalDragGestureRecognizer {
  _ReplyDrag()
    : super(
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        },
      ) {
    dragStartBehavior = DragStartBehavior.down;
    onlyAcceptDragOnThreshold = true;
  }

  // The enclosing chat can still claim a swipe to the right for Back.
  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      globalDistanceMoved < 0 &&
      super.hasSufficientGlobalDistanceToAccept(
        pointerDeviceKind,
        deviceTouchSlop,
      );
}

class _MessageActions extends StatelessWidget {
  final ValueChanged<BuildContext> onActions;
  final Widget child;

  const _MessageActions({required this.onActions, required this.child});

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => onActions(context),
    onSecondaryTapUp: (_) => onActions(context),
    child: child,
  );
}

typedef _SendLift = ({Offset origin, Animation<double> motion});

/// Paint the real bubble along its path while the list lays it out in its
/// final slot. This keeps scroll extent, selection and delivery state on
/// the same row throughout the send.
class _MessageLift extends SingleChildRenderObjectWidget {
  final _SendLift? lift;

  const _MessageLift({required this.lift, required super.child});

  @override
  _RenderMessageLift createRenderObject(BuildContext context) =>
      _RenderMessageLift(lift);

  @override
  void updateRenderObject(BuildContext context, _RenderMessageLift render) =>
      render.lift = lift;
}

class _RenderMessageLift extends RenderProxyBox {
  _RenderMessageLift(this._lift);

  _SendLift? _lift;

  set lift(_SendLift? value) {
    if (value == _lift) return;
    if (attached) _lift?.motion.removeListener(_moved);
    _lift = value;
    if (attached) _lift?.motion.addListener(_moved);
    _moved();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _lift?.motion.addListener(_moved);
  }

  @override
  void detach() {
    _lift?.motion.removeListener(_moved);
    super.detach();
  }

  void _moved() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Offset get _shift {
    final lift = _lift;
    if (lift == null || lift.motion.isCompleted) return Offset.zero;
    final remaining = 1 - Curves.easeOutCubic.transform(lift.motion.value);
    return globalToLocal(lift.origin) * remaining;
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      super.paint(context, offset + _shift);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final shift = _shift;
    transform.translateByDouble(shift.dx, shift.dy, 0, 1);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift,
        position: position,
        hitTest: (result, position) =>
            super.hitTest(result, position: position),
      );
}

/// A chat input from the user, a subscription, or another assistant.
class _Said extends StatelessWidget {
  final String text;
  final Object? files;
  final TalkFeed feed;
  final Object? sender;
  final _SendLift? lift;

  /// When it was said, in the corner of the user's own bubble.
  final DateTime? at;

  /// Whether the agent has answered it since: two ticks, not one.
  final bool read;

  /// Whether it is still on its way: a clock, not a tick.
  final bool pending;

  /// Whether the user has edited it since it was sent.
  final bool edited;

  /// A tap on the user's own bubble: what can be done to it.
  final ValueChanged<BuildContext>? onTap;

  const _Said({
    required this.text,
    required this.feed,
    this.files,
    this.sender,
    this.lift,
    this.at,
    this.read = false,
    this.pending = false,
    this.edited = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final from = sender;
    if (from is! Map) {
      final bubble = SurfaceBox(
        surface: Surface.bubble,
        radius: BorderRadius.circular(18),
        colour: p.panelHi,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
          child: _content(
            right: true,
            stamp: at == null && !edited
                ? null
                : _Sent(at: at, read: read, pending: pending, edited: edited),
          ),
        ),
      );
      return _bubble(
        right: true,
        child: _MessageLift(
          lift: lift,
          child: onTap == null
              ? bubble
              : _MessageActions(onActions: onTap!, child: bubble),
        ),
      );
    }

    final s = S.of(context);
    final title = '${from['title'] ?? ''}'.trim();
    final event = from['event'] != null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = event
        ? (dark ? const Color(0xFF67C9BF) : const Color(0xFF176B64))
        : (dark ? const Color(0xFFBBA7FF) : const Color(0xFF6248AC));
    final radius = event
        ? const BorderRadius.all(Radius.circular(16))
        : const BorderRadius.only(
            topLeft: Radius.circular(5),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(16),
          );
    // One of the chat's cards, with the tint of where it came from laid
    // over whatever the cards are set to.
    final card = SurfaceBox(
      surface: Surface.chatCards,
      radius: radius,
      colour: p.panel,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.10),
          borderRadius: radius,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: event
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    event ? Icons.call_merge : Icons.smart_toy_outlined,
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      event
                          ? s.chatFromEvent(title)
                          : from['chat'] == null || title.isEmpty
                          ? s.chatFromOutside
                          : s.chatFrom(title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: accent,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              _content(right: false),
            ],
          ),
        ),
      ),
    );
    final message = onTap == null
        ? card
        : _MessageActions(onActions: onTap!, child: card);
    return event ? message : _bubble(right: false, child: message);
  }

  Widget _bubble({required bool right, required Widget child}) {
    final alignment = right ? Alignment.centerRight : Alignment.centerLeft;
    return FractionallySizedBox(
      widthFactor: 0.85,
      alignment: alignment,
      child: Align(alignment: alignment, child: child),
    );
  }

  Widget _content({required bool right, Widget? stamp}) {
    final words = _MessageWords(text: text, stamp: stamp);
    final sent = files;
    if (sent is! List || sent.isEmpty) {
      return text.isEmpty && stamp != null ? stamp : words;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: right
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        _ChatAttachments(feed: feed, files: sent, right: right),
        if (text.trim().isNotEmpty) ...[const SizedBox(height: 2), words],
        if (text.trim().isEmpty && stamp != null) ...[
          const SizedBox(height: 2),
          stamp,
        ],
      ],
    );
  }
}

class _MessageWords extends StatelessWidget {
  final String text;
  final Widget? stamp;

  const _MessageWords({required this.text, this.stamp});

  @override
  Widget build(BuildContext context) {
    final stamp = this.stamp;
    if (MarkdownText.hasBlockFormatting(text)) {
      final message = MarkdownText(text);
      if (stamp == null) return message;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [message, const SizedBox(height: 2), stamp],
      );
    }
    return MarkdownParagraph(
      text,
      TextStyle(color: AppTheme.of(context).text, fontSize: 15, height: 1.35),
      builder: stamp == null
          ? null
          : (message) => _MessageWithStamp(message: message, stamp: stamp),
    );
  }
}

/// Lay out the message at its full width so the stamp cannot push words
/// onto another line. Keep the stamp a separate, unselectable widget.
class _MessageWithStamp extends StatelessWidget {
  final Text message;
  final Widget stamp;

  const _MessageWithStamp({required this.message, required this.stamp});

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    final style = defaults.style.merge(message.style);
    final span = TextSpan(
      text: message.data,
      children: message.textSpan == null ? null : [message.textSpan!],
      style: MediaQuery.boldTextOf(context)
          ? style.copyWith(fontWeight: FontWeight.bold)
          : style,
    );
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final heightBehavior =
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    return _StampLayout(
      measure: (width) {
        final painter = TextPainter(
          text: span,
          textAlign: defaults.textAlign ?? TextAlign.start,
          textDirection: direction,
          textScaler: scaler,
          textWidthBasis: defaults.textWidthBasis,
          textHeightBehavior: heightBehavior,
          locale: locale,
        )..layout(maxWidth: width);
        final line = painter.computeLineMetrics().last;
        painter.dispose();
        return line;
      },
      children: [message, stamp],
    );
  }
}

class _StampLayout extends MultiChildRenderObjectWidget {
  final ui.LineMetrics Function(double) measure;

  const _StampLayout({required this.measure, required super.children});

  @override
  _RenderStampLayout createRenderObject(BuildContext context) =>
      _RenderStampLayout(measure);

  @override
  void updateRenderObject(BuildContext context, _RenderStampLayout render) {
    render.measure = measure;
  }
}

class _StampParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderStampLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _StampParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _StampParentData> {
  ui.LineMetrics Function(double) _measure;

  _RenderStampLayout(this._measure);

  set measure(ui.LineMetrics Function(double) value) {
    _measure = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _StampParentData) {
      child.parentData = _StampParentData();
    }
  }

  @override
  void performLayout() {
    final message = firstChild!;
    final stamp = lastChild!;
    final loose = constraints.loosen();
    message.layout(loose, parentUsesSize: true);
    stamp.layout(loose, parentUsesSize: true);
    final line = _measure(loose.maxWidth);
    final inlineWidth = line.left + line.width + 8 + stamp.size.width;
    final fits =
        inlineWidth <= loose.maxWidth && stamp.size.height <= line.height;
    size = constraints.constrain(
      Size(
        max(message.size.width, fits ? inlineWidth : stamp.size.width),
        message.size.height + (fits ? 0 : 2 + stamp.size.height),
      ),
    );
    (stamp.parentData! as _StampParentData).offset = Offset(
      size.width - stamp.size.width,
      size.height - stamp.size.height,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

bool isChatPhoto(Object? file) =>
    file is Map &&
    file['key'] is String &&
    '${file['mime']}'.startsWith('image/');

class _ChatAttachments extends StatelessWidget {
  final TalkFeed feed;
  final List files;
  final bool right;
  final String caption;
  final DateTime? at;
  final bool stamp;
  final ValueChanged<BuildContext>? onActions;

  const _ChatAttachments({
    required this.feed,
    required this.files,
    this.right = false,
    this.caption = '',
    this.at,
    this.stamp = false,
    this.onActions,
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: right
        ? CrossAxisAlignment.end
        : CrossAxisAlignment.start,
    children: [
      for (final (i, file) in files.whereType<Map>().indexed)
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 5),
          child: isChatPhoto(file)
              ? _ChatPhoto(
                  key: ValueKey((i, file['key'])),
                  feed: feed,
                  object: file['key'],
                  name: '${file['name']}',
                  shape: ChatFiles.shapeIn(file),
                  right: right,
                  caption: identical(file, files.last) ? caption : '',
                  at: at,
                  stamp: stamp && identical(file, files.last),
                  onActions: onActions,
                )
              : _FileLabel(
                  name: '${file['name']}',
                  icon: '${file['mime']}'.startsWith('image/')
                      ? Icons.image_outlined
                      : Icons.insert_drive_file_outlined,
                ),
        ),
    ],
  );
}

class _FileLabel extends StatelessWidget {
  final String name;
  final IconData icon;

  const _FileLabel({required this.name, required this.icon});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: p.muted),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.text, fontSize: 13.5),
          ),
        ),
      ],
    );
  }
}

class _ChatPhoto extends StatefulWidget {
  final TalkFeed feed;
  final String object;
  final String name;
  final ChatFileShape? shape;
  final bool right;
  final String caption;
  final DateTime? at;
  final bool stamp;
  final ValueChanged<BuildContext>? onActions;

  const _ChatPhoto({
    super.key,
    required this.feed,
    required this.object,
    required this.name,
    required this.shape,
    required this.right,
    required this.caption,
    required this.at,
    required this.stamp,
    this.onActions,
  });

  @override
  State<_ChatPhoto> createState() => _ChatPhotoState();
}

class _ChatPhotoState extends State<_ChatPhoto> {
  late Future<ChatPhoto> _photo = widget.feed.photo(widget.object);

  void _retry() => setState(() {
    _photo = widget.feed.photo(widget.object, refresh: true);
  });

  @override
  void didUpdateWidget(_ChatPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed || oldWidget.object != widget.object) {
      _photo = widget.feed.photo(widget.object);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final caption = widget.caption;
    final feed = widget.feed;
    final object = widget.object;
    final hasCaption = caption.trim().isNotEmpty;
    final at = widget.at;
    final time = widget.stamp && at != null ? _time(context, at) : null;
    final screen = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return LayoutBuilder(
      builder: (context, box) {
        final bounds = box.loosen().enforce(
          BoxConstraints(
            maxWidth: (screen.width * 0.72).clamp(0.0, 320.0),
            maxHeight: (screen.height * 0.6).clamp(0.0, 440.0),
          ),
        );
        return FutureBuilder(
          key: ValueKey(_photo),
          future: _photo,
          initialData: widget.feed.knownPhoto(widget.object),
          builder: (context, snapshot) {
            final photo = snapshot.hasError ? null : snapshot.data;
            final shape = widget.shape;
            final ratio = shape == null
                ? photo?.size.aspectRatio
                : shape.width / shape.height;
            // Hold the final frame while the download and decode finish.
            // Match the portrait and landscape limits of an Instagram post.
            final size = ratio == null
                ? null
                : bounds.constrainSizeAndAttemptToPreserveAspectRatio(
                    Size(
                      bounds.maxWidth,
                      bounds.maxWidth / ratio.clamp(.75, 1.91),
                    ),
                  );
            final width = size?.width ?? bounds.constrainWidth(180);
            final overlayStamp = size != null && !hasCaption;
            final stamp = time == null
                ? null
                : SelectionContainer.disabled(
                    child: Text(
                      time,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: overlayStamp ? Colors.white : p.muted,
                        fontSize: 11.5,
                      ),
                    ),
                  );
            final fallback = Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: _FileLabel(
                  name: widget.name,
                  icon: Icons.broken_image_outlined,
                ),
              ),
            );
            final loading = size == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: _FileLabel(
                        name: widget.name,
                        icon: Icons.image_outlined,
                      ),
                    ),
                  )
                : Center(child: Icon(Icons.image_outlined, color: p.faint));
            final thumbnail = photo == null || size == null
                ? null
                : _thumbnail(photo, size, dpr);
            final preview = thumbnail != null
                ? InkWell(
                    onTap: () => showPhotoViewer(
                      context,
                      image: () async => (await feed.photo(object)).image,
                      preview: thumbnail,
                      name: widget.name,
                      caption: caption,
                      time: at == null ? null : _when(context, at),
                    ),
                    child: Image(
                      image: thumbnail,
                      semanticLabel: widget.name,
                      fit: BoxFit.cover,
                      frameBuilder: (context, child, frame, synchronous) =>
                          frame == null ? loading : child,
                      errorBuilder: (_, _, _) =>
                          InkWell(onTap: _retry, child: fallback),
                    ),
                  )
                : snapshot.hasError
                ? Tooltip(
                    message: MaterialLocalizations.of(
                      context,
                    ).refreshIndicatorSemanticLabel,
                    child: InkWell(onTap: _retry, child: fallback),
                  )
                : loading;

            // The user's own in their bubble's surface, an agent's among
            // its cards.
            final onActions = widget.onActions;
            final card = SurfaceBox(
              surface: widget.right ? Surface.bubble : Surface.chatCards,
              radius: BorderRadius.circular(16),
              colour: p.panelHi,
              rim: BorderSide(color: p.border),
              child: Material(
                color: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SelectionContainer.disabled(
                        child: SizedBox(
                          height: size?.height ?? 48,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              onActions == null
                                  ? preview
                                  : GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onLongPress: () => onActions(context),
                                      child: preview,
                                    ),
                              if (overlayStamp && stamp != null)
                                Positioned(
                                  right: 6,
                                  bottom: 6,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: (width - 12).clamp(
                                        0,
                                        double.infinity,
                                      ),
                                    ),
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        child: stamp,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (hasCaption || (!overlayStamp && stamp != null))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (hasCaption) _MessageWords(text: caption),
                              if (stamp != null)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: stamp,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
            return onActions == null
                ? card
                : _MessageActions(onActions: onActions, child: card);
          },
        );
      },
    );
  }

  ImageProvider _thumbnail(ChatPhoto photo, Size frame, double dpr) {
    // Decode at the scale of the visible crop while retaining the whole
    // thumbnail for the full-screen viewer's loading state.
    final visible = applyBoxFit(BoxFit.cover, photo.size, frame).source;
    final scale = visible.isEmpty ? 0.0 : frame.width * dpr / visible.width;
    return ResizeImage(
      photo.image,
      width: (photo.size.width * scale).ceil().clamp(1, 4096),
      height: (photo.size.height * scale).ceil().clamp(1, 4096),
      policy: ResizeImagePolicy.fit,
    );
  }
}

/// Completed and streaming agent messages share the same left-hand bubble.
class _IncomingMessage extends StatelessWidget {
  final TalkFeed feed;
  final String text;
  final Object? files;
  final DateTime? at;
  final ValueChanged<BuildContext>? onActions;

  const _IncomingMessage({
    required this.feed,
    required this.text,
    this.files,
    this.at,
    this.onActions,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final at = this.at;
    final stamp = at == null
        ? null
        : SelectionContainer.disabled(
            child: Text(
              _time(context, at),
              style: TextStyle(color: p.faint, fontSize: 11.5),
            ),
          );
    final files = this.files;
    final bubble = SurfaceBox(
      surface: Surface.chatCards,
      colour: p.panel,
      radius: const BorderRadius.only(
        topLeft: Radius.circular(6),
        topRight: Radius.circular(18),
        bottomLeft: Radius.circular(18),
        bottomRight: Radius.circular(18),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 9, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (files is List && files.isNotEmpty) ...[
              _ChatAttachments(feed: feed, files: files),
              if (text.isNotEmpty) const SizedBox(height: 4),
            ],
            if (text.isNotEmpty)
              _MessageWords(text: text, stamp: stamp)
            else
              ?stamp,
          ],
        ),
      ),
    );
    final actions = onActions;
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: 0.94,
      child: Align(
        alignment: Alignment.centerLeft,
        child: actions == null
            ? bubble
            : _MessageActions(onActions: actions, child: bubble),
      ),
    );
  }
}

class _Thinking extends StatelessWidget {
  final String text;
  final bool open;
  final VoidCallback onTap;

  const _Thinking({
    required this.text,
    required this.open,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Line(
          icon: Icons.psychology_outlined,
          name: S.of(context).chatThinking,
          line: open ? '' : text.split('\n').first,
          onTap: onTap,
          open: open,
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 4, 0, 2),
            child: Text(
              text,
              style: TextStyle(
                color: p.muted,
                fontSize: 13.5,
                height: 1.4,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ],
    );
  }
}

/// A tool the agent used: its name and what it was asked to do on one
/// line, a mark for how it went, and under it, opened, the whole of it and
/// what came back.
class _Tool extends StatelessWidget {
  final Map<String, dynamic> body;
  final bool open;
  final ValueChanged<BuildContext> onTap;

  /// Under one auto mode refused: let it be done from now on.
  final VoidCallback? onAllow;

  const _Tool({
    super.key,
    required this.body,
    required this.open,
    required this.onTap,
    this.onAllow,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final done = body['done'] == true;
    final failed = body['failed'] == true;
    final detail = '${body['detail'] ?? ''}'.trim();
    final output = '${body['output'] ?? ''}'.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Line(
          icon: _iconOf('${body['name']}'),
          name: '${body['name']}',
          line: '${body['line'] ?? ''}',
          onTap: detail.isEmpty && output.isEmpty ? null : () => onTap(context),
          open: open,
          trailing: !done
              ? SizedBox.square(
                  dimension: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: p.muted,
                  ),
                )
              : failed
              ? Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: AppColors.danger,
                )
              : null,
        ),
        if (onAllow != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 22, top: 2),
              child: TextButton.icon(
                onPressed: onAllow,
                style: TextButton.styleFrom(
                  foregroundColor: p.text,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: Icon(
                  Icons.verified_user_outlined,
                  size: 15,
                  color: p.muted,
                ),
                label: Text(S.of(context).allowCommand),
              ),
            ),
          ),
        if (open && (detail.isNotEmpty || output.isNotEmpty))
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 6, 0, 2),
            child: SurfaceBox(
              surface: Surface.chatCards,
              radius: BorderRadius.circular(8),
              colour: p.panel,
              child: Container(
                constraints: const BoxConstraints(maxHeight: 320),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Text(
                      [
                        if (detail.isNotEmpty) detail,
                        if (output.isNotEmpty) output,
                      ].join('\n\n'),
                      style: TextStyle(
                        fontFamily: MarkdownText.mono,
                        fontSize: 11.5,
                        height: 1.4,
                        color: failed ? AppColors.danger : p.muted,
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

  static IconData _iconOf(String name) => switch (name) {
    'Bash' || 'Shell' => Icons.terminal_rounded,
    'Read' => Icons.description_outlined,
    'Write' || 'Edit' || 'NotebookEdit' => Icons.edit_outlined,
    'Glob' || 'Grep' => Icons.search_rounded,
    'WebFetch' || 'WebSearch' || 'Search' => Icons.public_rounded,
    'Task' || 'Agent' => Icons.call_split_rounded,
    'TodoWrite' => Icons.checklist_rounded,
    'Skill' => Icons.auto_awesome_outlined,
    _ => Icons.build_outlined,
  };
}

/// One line of work: an icon, a name, what it was about, cut to the width.
class _Line extends StatelessWidget {
  final IconData icon;
  final String name;
  final String line;
  final VoidCallback? onTap;
  final bool open;
  final Widget? trailing;

  const _Line({
    required this.icon,
    required this.name,
    required this.line,
    required this.onTap,
    required this.open,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Icon(icon, size: 16, color: p.faint),
            const SizedBox(width: 10),
            Text(
              name,
              style: TextStyle(
                color: p.muted,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.faint,
                  fontSize: 12,
                  fontFamily: MarkdownText.mono,
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            if (onTap != null)
              Icon(
                open
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: p.faint,
              ),
          ],
        ),
      ),
    );
  }
}

/// A question of permission: what the agent wants to do, and the buttons
/// to say — until it is answered, then what was said.
class _Ask extends StatelessWidget {
  final Map<String, dynamic> body;
  final ValueChanged<String> onAnswer;

  const _Ask({required this.body, required this.onAnswer});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final answer = body['answer'] as String?;
    final choices = [
      for (final c in body['choices'] as List? ?? const []) '$c',
    ];
    final detail = '${body['detail'] ?? ''}'.trim();
    void say(String choice) {
      HapticFeedback.selectionClick();
      onAnswer(choice);
    }

    return SurfaceBox(
      surface: Surface.chatCards,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: answer == null
                ? AppColors.overdue.withValues(alpha: 0.6)
                : p.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${body['tool']}',
              style: TextStyle(
                color: p.text,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            if ('${body['line'] ?? ''}'.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '${body['line']}',
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12.5,
                  fontFamily: MarkdownText.mono,
                  height: 1.4,
                ),
              ),
            ],
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: SingleChildScrollView(
                  child: Text(
                    detail,
                    style: TextStyle(
                      color: p.faint,
                      fontSize: 11.5,
                      fontFamily: MarkdownText.mono,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (answer != null)
              Text(switch (answer) {
                'allow' => s.chatAllowed,
                'always' => s.chatAlwaysAllowed,
                _ => s.chatDenied,
              }, style: TextStyle(color: p.faint, fontSize: 13))
            else
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (choices.contains('deny'))
                    OutlinedButton(
                      onPressed: () => say('deny'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.text,
                        side: BorderSide(color: p.border),
                      ),
                      child: Text(s.chatDeny),
                    ),
                  if (choices.contains('always'))
                    TextButton(
                      onPressed: () => say('always'),
                      style: TextButton.styleFrom(foregroundColor: p.muted),
                      child: Text(s.chatAlways),
                    ),
                  FilledButton(
                    onPressed: () => say('allow'),
                    style: FilledButton.styleFrom(
                      backgroundColor: p.text,
                      foregroundColor: p.bg,
                    ),
                    child: Text(s.chatAllow),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Questions the agent asks the user (Claude's AskUserQuestion): each
/// with its options to tap, one or any, and Other… for words of one's
/// own; Answer once every question has one. Answered, what was said.
class _Questions extends StatefulWidget {
  final Map<String, dynamic> body;
  final void Function(String choice, Map<String, String> answers) onAnswer;

  const _Questions({required this.body, required this.onAnswer});

  @override
  State<_Questions> createState() => _QuestionsState();
}

class _QuestionsState extends State<_Questions> {
  /// Options picked, and words typed, by each question's place.
  final _picked = <int, Set<String>>{};
  final _typed = <int, String>{};

  List<Map> get _questions => [
    for (final q in widget.body['questions'] as List? ?? const [])
      if (q is Map) q,
  ];

  static List<Map> _options(Map q) => [
    for (final o in q['options'] as List? ?? const [])
      if (o is Map) o,
  ];

  /// What is said to question [i]: the options picked in their own order,
  /// then the words typed; several joined as Claude's terminal joins them.
  String _answerOf(int i) {
    final picked = _picked[i] ?? const {};
    return [
      for (final o in _options(_questions[i]))
        if (picked.contains('${o['label']}')) '${o['label']}',
      if ((_typed[i] ?? '').trim().isNotEmpty) _typed[i]!.trim(),
    ].join(', ');
  }

  void _pick(int i, String label) {
    HapticFeedback.selectionClick();
    setState(() {
      final picked = _picked.putIfAbsent(i, () => {});
      if (_questions[i]['multiSelect'] == true) {
        if (!picked.remove(label)) picked.add(label);
      } else {
        // One answer: an option takes the place of words typed.
        _typed.remove(i);
        picked
          ..clear()
          ..add(label);
      }
    });
  }

  Future<void> _other(int i) async {
    final got = await showAppDialog<String>(
      context: context,
      builder: (ctx) => _OtherAnswer(
        question: '${_questions[i]['question']}',
        typed: _typed[i] ?? '',
      ),
    );
    if (got == null || !mounted) return;
    setState(() {
      if (got.trim().isEmpty) {
        _typed.remove(i);
      } else {
        _typed[i] = got.trim();
        // One answer: words typed take the place of an option.
        if (_questions[i]['multiSelect'] != true) _picked.remove(i);
      }
    });
  }

  void _say(String choice) {
    HapticFeedback.selectionClick();
    widget.onAnswer(choice, {
      if (choice == 'answer')
        for (var i = 0; i < _questions.length; i++)
          '${_questions[i]['question']}': _answerOf(i),
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final questions = _questions;
    final answer = widget.body['answer'] as String?;
    final answers = widget.body['answers'] as Map? ?? const {};
    final ready = [
      for (var i = 0; i < questions.length; i++) _answerOf(i),
    ].every((a) => a.isNotEmpty);

    Widget question(int i) {
      final q = questions[i];
      final header = '${q['header'] ?? ''}';
      final many = q['multiSelect'] == true;
      final picked = _picked[i] ?? const {};
      final typed = _typed[i];
      final said = answers['${q['question']}'];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header.isNotEmpty || (many && answer == null))
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                [
                  if (header.isNotEmpty) header.toUpperCase(),
                  if (many && answer == null) s.chatPickAny,
                ].join(' · '),
                style: TextStyle(
                  color: p.faint,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
            ),
          Text(
            '${q['question']}',
            style: TextStyle(
              color: p.text,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 8),
          if (answer != null)
            Text(
              said == null || '$said'.isEmpty ? s.chatNotAnswered : '$said',
              style: TextStyle(
                color: said == null ? p.faint : p.muted,
                fontSize: 13.5,
                height: 1.35,
              ),
            )
          else ...[
            for (final o in _options(q))
              _Option(
                label: '${o['label']}',
                description: '${o['description'] ?? ''}',
                many: many,
                picked: picked.contains('${o['label']}'),
                onTap: () => _pick(i, '${o['label']}'),
              ),
            _Option(
              label: typed ?? s.chatOther,
              description: '',
              many: many,
              picked: typed != null,
              onTap: () => _other(i),
            ),
          ],
        ],
      );
    }

    return SurfaceBox(
      surface: Surface.chatCards,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: answer == null
                ? AppColors.overdue.withValues(alpha: 0.6)
                : p.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < questions.length; i++) ...[
              if (i > 0) const SizedBox(height: 14),
              question(i),
            ],
            if (answer == null) ...[
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => _say('deny'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.text,
                      side: BorderSide(color: p.border),
                    ),
                    child: Text(s.chatSkip),
                  ),
                  FilledButton(
                    onPressed: ready ? () => _say('answer') : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: p.text,
                      foregroundColor: p.bg,
                      disabledBackgroundColor: p.border,
                      disabledForegroundColor: p.faint,
                    ),
                    child: Text(s.chatAnswer),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Words of one's own for a question; its field kept until the dialog
/// has gone, as it is drawn while it fades.
class _OtherAnswer extends StatefulWidget {
  final String question;
  final String typed;

  const _OtherAnswer({required this.question, required this.typed});

  @override
  State<_OtherAnswer> createState() => _OtherAnswerState();
}

class _OtherAnswerState extends State<_OtherAnswer> {
  late final _field = TextEditingController(text: widget.typed);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return PopupDialog(
      title: Text(widget.question),
      content: FieldSurface(
        child: TextField(
          controller: _field,
          autofocus: true,
          minLines: 1,
          maxLines: 5,
          decoration: InputDecoration(hintText: s.chatOtherHint),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _field.text),
          child: Text(s.save),
        ),
      ],
    );
  }
}

/// One of a question's options: a round mark for one answer, a square
/// for any, filled when picked; its description under it.
class _Option extends StatelessWidget {
  final String label;
  final String description;
  final bool many;
  final bool picked;
  final VoidCallback onTap;

  const _Option({
    required this.label,
    required this.description,
    required this.many,
    required this.picked,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: picked ? p.panelHi : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: picked ? p.muted : p.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    many
                        ? (picked
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded)
                        : (picked
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded),
                    size: 18,
                    color: picked ? p.text : p.faint,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 13.5,
                          height: 1.35,
                        ),
                      ),
                      if (description.isNotEmpty && description != label)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            description,
                            style: TextStyle(
                              color: p.faint,
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  final bool error;
  final IconData? icon;

  const _Note({required this.text, required this.error, this.icon});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final colour = error ? AppColors.danger : p.faint;
    final words = Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: colour, fontSize: 12.5, height: 1.4),
    );
    if (icon == null) return words;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 14, color: colour),
        const SizedBox(width: 5),
        Flexible(child: words),
      ],
    );
  }
}

/// The latest turn the account's limit refused: a card saying which limit
/// and when it resets, and a switch to have the chat carry on by itself
/// once it has — off unless the user turns it on.
class _Limit extends StatelessWidget {
  final DateTime stopped;
  final DateTime? resets;
  final ChatUsage? usage;
  final DateTime? carryOnAt;
  final bool savingCarryOn;

  /// Null where its worker can't leave messages for later.
  final VoidCallback? onTap;

  const _Limit({
    required this.stopped,
    required this.resets,
    required this.usage,
    required this.carryOnAt,
    required this.savingCarryOn,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final brief = limitBrief(context, usage, resets: resets);
    final at = carryOnAt;
    final status = at == null
        ? null
        : at.isAfter(DateTime.now())
        ? s.chatCarryOnScheduled(_when(context, at))
        : s.chatCarryOnWaiting;
    final toggle = savingCarryOn ? null : onTap;
    return SelectionContainer.disabled(
      // A Material, so the switch's row inks on it.
      child: SurfaceBox(
        surface: Surface.usageLimit,
        radius: BorderRadius.circular(14),
        colour: p.panel,
        rim: BorderSide(color: p.border),
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Row(
                  children: [
                    LimitRing(
                      from: stopped,
                      until: limitLifts(usage, resets: resets),
                      span: limitSpan(usage, resets: resets),
                      size: 18,
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.chatLimitTitle,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (brief != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                brief,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (onTap != null || status != null) ...[
                Divider(height: 1, thickness: 1, color: p.border),
                InkWell(
                  onTap: toggle,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            liveRegion: status != null,
                            child: Text(
                              status ??
                                  (resets == null
                                      ? s.chatCarryOnSoon
                                      : s.chatCarryOnReset),
                              style: TextStyle(color: p.text, fontSize: 14),
                            ),
                          ),
                        ),
                        if (onTap != null) ...[
                          const SizedBox(width: 8),
                          if (savingCarryOn)
                            const SizedBox(
                              width: 52,
                              height: 40,
                              child: Center(
                                child: SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            )
                          else
                            Switch(
                              value: at != null,
                              onChanged: toggle == null
                                  ? null
                                  : (_) => toggle(),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// While a turn is under way and nothing is being written: a small spinner
/// and the word.
class _Working extends StatelessWidget {
  const _Working();

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Row(
      children: [
        SizedBox.square(
          dimension: 12,
          child: CircularProgressIndicator(strokeWidth: 1.6, color: p.muted),
        ),
        const SizedBox(width: 10),
        Text(
          S.of(context).chatWorking,
          style: TextStyle(color: p.faint, fontSize: 13),
        ),
      ],
    );
  }
}

/// In the user's bubble: when the words were said, and a
/// tick once they are with the agent — two once it has answered, as a
/// messenger marks a message read; a clock while it has not reached the
/// worker yet (one that is away takes it when it runs again). Kept out of
/// a selection.
class _Sent extends StatelessWidget {
  final DateTime? at;
  final bool read;
  final bool pending;

  /// "edited" ahead of the time, as a messenger says it.
  final bool edited;

  const _Sent({
    required this.at,
    required this.read,
    this.pending = false,
    this.edited = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(color: p.faint, fontSize: 11);
    final at = this.at;
    return SelectionContainer.disabled(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (edited) ...[
            Flexible(child: Text(S.of(context).chatEdited, style: style)),
            if (at != null) const SizedBox(width: 4),
          ],
          if (at != null) ...[
            Flexible(child: Text(_time(context, at), style: style)),
            const SizedBox(width: 3),
            Icon(
              pending
                  ? Icons.schedule_rounded
                  : read
                  ? Icons.done_all_rounded
                  : Icons.done_rounded,
              size: 14,
              color: p.faint,
            ),
          ],
        ],
      ),
    );
  }
}

/// A run of two or more tools used one after another.
class _Run {
  final int start;
  final int end;
  final bool trailing;
  final bool mustOpen;
  final String id;

  const _Run({
    required this.start,
    required this.end,
    required this.trailing,
    required this.mustOpen,
    required this.id,
  });
}

/// What a chat's items are laid out with, besides themselves: their runs
/// of tools, folded into a line each; the day each day begins with; and
/// where what came while the chat was left begins.
class _Layout {
  final List<ChatItem> items;
  final bool working;
  final Set<String> openRuns;
  final Set<String> shutRuns;

  /// Each item in a run, by its index.
  final List<_Run?> runOf;

  /// The day an item begins, for its pill.
  final Map<int, DateTime> dayAt;

  /// The first item come since the chat was left, and how many came.
  final int? newAt;
  final int newCount;

  /// The marks above each item, and those after them all.
  final Map<int, List<TalkMark>> marksAt;
  final List<TalkMark> footMarks;

  _Layout._(
    this.items, {
    required this.working,
    required this.openRuns,
    required this.shutRuns,
    required this.runOf,
    required this.dayAt,
    required this.newAt,
    required this.newCount,
    required this.marksAt,
    required this.footMarks,
  });

  factory _Layout.of(
    List<ChatItem> items, {
    required bool working,
    required int? seen,
    required int end,
    required Set<String> openRuns,
    required Set<String> shutRuns,
    required List<TalkMark> marks,
    required bool Function(ChatItem) mustOpen,
  }) {
    final runOf = List<_Run?>.filled(items.length, null);
    for (var i = 0; i < items.length; i++) {
      if (!_TalkViewState._small(items[i])) continue;
      var j = i;
      while (j + 1 < items.length && _TalkViewState._small(items[j + 1])) {
        j++;
      }
      final run = items.sublist(i, j + 1);
      // Folded only where there are tools enough to be worth a line.
      if (run.where((item) => item.kind == 'tool').length >= 2) {
        final r = _Run(
          start: i,
          end: j,
          trailing: j == items.length - 1,
          mustOpen: run.any(mustOpen),
          id: items[i].id,
        );
        for (var k = i; k <= j; k++) {
          runOf[k] = r;
        }
      }
      i = j;
    }
    final layout = _Layout._(
      items,
      working: working,
      openRuns: openRuns,
      shutRuns: shutRuns,
      runOf: runOf,
      dayAt: {},
      newAt: null,
      newCount: 0,
      marksAt: {},
      footMarks: const [],
    );
    // A pill where a day begins, among what is shown.
    final days = <int, DateTime>{};
    DateTime? last;
    for (var i = 0; i < items.length; i++) {
      final at = items[i].at;
      if (at == null || layout.hidden(i)) continue;
      if (last == null || !DateUtils.isSameDay(last, at)) {
        days[i] = at;
      }
      last = at;
    }
    // What came between the last read and the chat's opening, the agent's
    // words and questions counted; nothing for a chat not read here before.
    int? newAt;
    var newCount = 0;
    if (seen != null) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item.seq <= seen || item.seq > end) continue;
        if (item.kind != 'user') newAt ??= runOf[i]?.start ?? i;
        if (counts(item)) newCount++;
      }
      if (newAt == null) newCount = 0;
    }
    // Each mark above the first item said after it: one walk of both in
    // time, as the items are in order. Above a folded run, its head.
    final marksAt = <int, List<TalkMark>>{};
    final byTime = [...marks]..sort((a, b) => a.at.compareTo(b.at));
    var m = 0;
    for (var i = 0; i < items.length && m < byTime.length; i++) {
      final at = items[i].at;
      if (at == null) continue;
      final shownAt = layout.hidden(i) ? runOf[i]!.start : i;
      while (m < byTime.length && byTime[m].at.isBefore(at)) {
        (marksAt[shownAt] ??= []).add(byTime[m++]);
      }
    }
    return _Layout._(
      items,
      working: working,
      openRuns: openRuns,
      shutRuns: shutRuns,
      runOf: runOf,
      dayAt: days,
      newAt: newAt,
      newCount: newCount,
      marksAt: marksAt,
      footMarks: byTime.sublist(m),
    );
  }

  /// What is counted as new: the agent's words and its questions.
  static bool counts(ChatItem item) =>
      item.kind == 'text' || item.kind == 'ask';

  /// A run is open when tapped open, when one of its tools wants the user,
  /// and while it is the one under way, unless tapped shut.
  bool open(_Run run) =>
      run.mustOpen ||
      openRuns.contains(run.id) ||
      (run.trailing && working && !shutRuns.contains(run.id));

  bool hidden(int i) {
    final run = runOf[i];
    return run != null && run.start != i && !open(run);
  }

  /// Whether the agent said or did anything after the user's [i]th item.
  bool answered(int i) => i < _lastAgent;

  late final int _lastAgent = items.lastIndexWhere(
    (item) => item.kind != 'user',
  );
}

/// One shared animation clips the run's rows in their lazy list slots.
class _RunReveal extends StatelessWidget {
  final Animation<double>? motion;
  final bool open;
  final Widget child;

  const _RunReveal({
    super.key,
    required this.motion,
    required this.open,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final size =
        motion ?? (open ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation);
    return AnimatedBuilder(
      animation: size,
      child: IgnorePointer(
        ignoring: !open,
        child: ExcludeSemantics(
          excluding: !open,
          child: ExcludeFocus(excluding: !open, child: child),
        ),
      ),
      builder: (context, child) {
        final amount = size.value;
        if (amount == 0) return const SizedBox.shrink();
        return ClipRect(
          clipBehavior: amount == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: amount,
            child: child,
          ),
        );
      },
    );
  }
}

/// A run of tools as one line: how many, which, and how they went; a tap
/// opens it to each.
class _RunHead extends StatelessWidget {
  final List<ChatItem> items;
  final bool open;
  final ValueChanged<BuildContext> onTap;

  const _RunHead({
    super.key,
    required this.items,
    required this.open,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final tools = [
      for (final item in items)
        if (item.kind == 'tool') item.body,
    ];
    final going = tools.any((t) => t['done'] != true);
    final failed = tools.any((t) => t['failed'] == true);
    // "Read ×4 · Edit ×2 · Bash", in the order first used.
    final counts = <String, int>{};
    for (final t in tools) {
      final name = '${t['name']}';
      counts[name] = (counts[name] ?? 0) + 1;
    }
    final which = [
      for (final MapEntry(key: name, value: n) in counts.entries)
        n > 1 ? '$name ×$n' : name,
    ].join(' · ');
    return SurfaceBox(
      surface: Surface.chatCards,
      radius: BorderRadius.circular(12),
      colour: p.panel,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => onTap(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 9, 12, 9),
            child: Row(
              children: [
                Icon(
                  open
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_right_rounded,
                  size: 20,
                  color: p.muted,
                ),
                const SizedBox(width: 6),
                Text(
                  going
                      ? s.chatRunningTools(tools.length)
                      : s.chatRanTools(tools.length),
                  style: TextStyle(
                    color: p.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    which,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 8),
                if (going)
                  SizedBox.square(
                    dimension: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: p.muted,
                    ),
                  )
                else if (failed)
                  Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: AppColors.danger,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A day's name on a pill where its items begin, as a messenger dates its
/// messages, in place of the day written by every time.
class _DayPill extends StatelessWidget {
  final DateTime day;
  final bool first;

  const _DayPill({required this.day, required this.first});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : 14, bottom: 4),
      child: Center(
        child: SelectionContainer.disabled(
          child: SurfaceBox(
            surface: Surface.pills,
            radius: BorderRadius.circular(12),
            colour: p.panelHi,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                Dates.day(day),
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A line over what came while the chat was left, saying how much.
class _NewSince extends StatelessWidget {
  final int count;

  const _NewSince({required this.count});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final rule = Expanded(child: Divider(color: p.border, height: 1));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: SelectionContainer.disabled(
        child: Row(
          children: [
            rule,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                S.of(context).chatNewSince(count),
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            rule,
          ],
        ),
      ),
    );
  }
}

/// Down to the newest, with how many of the agent's words have come
/// since the reader scrolled up.
class _DownButton extends StatelessWidget {
  final int count;
  final VoidCallback onTap;

  const _DownButton({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SizedBox.square(
      dimension: 48,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              // The shadow it had as a raised Material, now under it.
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: SurfaceBox(
                surface: Surface.pills,
                oval: true,
                colour: p.panelHi,
                rim: BorderSide(color: p.border),
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: IconButton(
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: p.text,
                    ),
                    tooltip: S.of(context).chatJumpDown,
                    onPressed: onTap,
                  ),
                ),
              ),
            ),
          ),
          if (count > 0)
            Positioned(
              top: -6,
              right: -2,
              child: IgnorePointer(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 20),
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: p.text,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      color: p.bg,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
