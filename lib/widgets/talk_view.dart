import 'dart:async' show Timer, unawaited;
import 'dart:math' show max, min, sqrt;

import 'package:caldo_worker/caldo_chat.dart' show CarryOn, ChatUsage, CutOff;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderSliverMultiBoxAdaptor,
        RenderSliverPadding;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/allows.dart' show refusedByAuto;
import '../models/chat_quote.dart';
import '../presentation/tool_edit.dart';
import '../presentation/transcript_layout.dart';
import '../services/agents.dart';
import '../services/chat_cache.dart' show ChatPlace;
import 'package:caldo_worker/services/chat_files.dart';
import '../services/chat_unread.dart';
import '../services/chat_transfer.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart' show Surface;
import '../utils/dates.dart';
import 'chat_bubble_frame.dart';
import 'chat_bubbles.dart';
import 'chat_diff.dart';
import 'chat_reply_indicator.dart';
import 'chat_selection.dart';
import 'chat_tool_rows.dart';
import 'chat_usage.dart' show limitBrief, limitLifts, limitSpan;
import 'chat_working_orbit.dart';
import 'control_motion.dart';
import 'desk.dart';
import 'limit_ring.dart';
import 'markdown_text.dart';
import 'popups.dart';
import 'surface_box.dart';
import 'surface_places.dart';
import 'probe_rows.dart';
import 'scroll_glass.dart';

/// A line of the chat's own among what was said, such as a subchat begun
/// from it: [line] shown above the first item said after [at].
typedef TalkMark = ({String id, DateTime at, Widget line});

/// How far the transcript extends behind the floating composer. Only the
/// viewport, its trailing space and the jump button follow each keyboard
/// frame. The message lists and their delegates stay mounted unchanged.
class TalkOverlap extends InheritedWidget {
  final double height;

  const TalkOverlap({super.key, required this.height, required super.child});

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TalkOverlap>()?.height ?? 0;

  /// Measure above the header so the difference covers only the footer,
  /// including in a wide window where the header takes its own space.
  static Widget behind({required double? height, required Widget child}) =>
      LayoutBuilder(
        builder: (_, pane) => TalkOverlap(
          height: height == null ? 0 : max(0, height - pane.maxHeight),
          // Retain the transcript and its glass while the footer changes.
          child: RepaintBoundary(child: child),
        ),
      );

  @override
  bool updateShouldNotify(TalkOverlap oldWidget) => height != oldWidget.height;
}

/// A conversation with an agent: the user's and agent's messages in
/// Markdown, each tool as one line that opens to what it did, and
/// permission questions with their buttons.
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

  /// The account's read marker for the divider and ongoing read progress.
  /// It also decides where to open when there is no saved local position.
  final ChatUnread? unread;

  /// A message selected in Agents search takes precedence over a saved place.
  final ChatItem? message;

  /// Lines of its own among what was said, by when; those after the last
  /// item at the foot.
  final List<TalkMark> marks;

  /// The composer action for a swipe on this message, when it can be quoted.
  final VoidCallback? Function(ChatItem item, TranscriptRun? run)? replyAction;

  /// Opens the actions for a message.
  final void Function(ChatItem item, MessageTap tap)? onMessage;

  final Set<String> selected;
  final ValueChanged<ChatItem>? onToggle;
  final bool selectQueued;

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
    this.unread,
    this.message,
    this.marks = const [],
    this.onMessage,
    this.selected = const {},
    this.onToggle,
    this.selectQueued = false,
    this.replyAction,
    this.wrapScroll,
  });

  @override
  State<TalkView> createState() => TalkViewState();
}

class TalkViewState extends State<TalkView>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final _scroll = _TalkScrollController(
    () => _atFoot,
    _openingTop,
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
  final _runMotion = <String, _RunMotion>{};
  final _runPulls = <String, _RunPull>{};
  late final _pulse = ChatPulse(vsync: this);
  late final _sendMotion = AnimationController(vsync: this, value: 1);

  late final _deleteMotion = AnimationController(vsync: this, value: 1)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        setState(_leaving.clear);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrolled();
        });
      }
    });
  final _leaving = <String>{};

  /// Last item read across devices when this chat opened, if marked.
  int? _seen;

  /// Whether the opening read has settled enough to place the unread marker.
  bool _placed = false;
  TalkFeed? _opening;
  ChatSeen? _openingSeen;
  // After a bounded read fails to reach the marker, the available history
  // can be shown, but it cannot advance the account's read marker yet.
  bool _waitingForUnreadHistory = false;

  bool get _loadingHistory {
    if (_findingPlace) return true;
    if (_openedAtPlace) return false;
    final feed = widget.feed;
    if (feed.openedFromCache) return !_placed && _seen == null;
    return feed.loadingLatest || (feed.loaded && !_placed);
  }

  bool _findingPlace = false;
  bool _openedAtPlace = false;
  ChatPlace? _saved;
  final _labels = <String, GlobalKey>{};
  var _historyStart = GlobalKey();
  List<int> _rows = const [];
  Map<Key, int> _rowIndices = const {};
  int _splitRow = 0;

  // Day and unread labels can change between visits. Anchor the contents
  // under those labels, even part way through a very tall answer.
  double _labelHeight(String id) {
    final box = _labels[id]?.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.height : 0;
  }

  double? _openingTop() {
    if (!_placing) return null;
    final saved = _saved;
    if (saved == null) return widget.padding.top + 8;
    return widget.padding.top + saved.offset - _labelHeight(saved.id);
  }

  /// Hold the opening row at its chosen height until laid out.
  bool _placing = false;

  /// The latest item the reader has had in view; what comes after it is
  /// counted on the button down and left unread on leaving.
  int _readThrough = -1;
  bool _checkingRead = false;
  String? _readOwner;
  Timer? _saveRead;
  int _reported = -1;
  bool _visible = true;
  bool _animate = false;

  /// Scrolled far enough up for the button down to be worth showing.
  bool _far = false;
  // Crossing the jump button thresholds must not rebuild the slivers
  // or parse the transcript again during a fling.
  final _downRevision = ValueNotifier(0);
  var _liveStart = GlobalKey();

  /// History grows up from this sequence, newer rows down. The split starts
  /// at the saved row, unread marker or foot and can move to a tool.
  int? _splitSeq;
  String? _boundaryId;
  String? _original;
  String? _highlighted;
  Timer? _endHighlight;
  int _jump = 0;
  int _split = 0;
  List<int> _liveThrough = const [];
  int? _historyEnd;

  ({String id, GlobalKey key, double top, bool run})? _toolAnchor;
  bool _movingBoundary = false;

  /// Whether the foot is in view, so what comes is followed.
  bool _atFoot = true;

  // Only the first and last fragment can move the preceding bubble's
  // tail. Let the foot alone rebuild for all the words in between.
  bool _streaming = false;

  void _watchStream() {
    _streaming = widget.feed.pieces.value.isNotEmpty;
    widget.feed.pieces.addListener(_streamChanged);
  }

  void _syncPulse() {
    _pulse.active =
        widget.working &&
        !_streaming &&
        !_far &&
        _visible &&
        _animate &&
        WidgetsBinding.instance.framesEnabled;
  }

  void _streamChanged() {
    final writing = widget.feed.pieces.value.isNotEmpty;
    if (writing != _streaming) {
      setState(() => _streaming = writing);
      _syncPulse();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
    _watchStream();
    _scroll.addListener(_scrolled);
    WidgetsBinding.instance.addObserver(this);
    _place();
  }

  /// Prefer this device's last viewport to the account's furthest read.
  /// A reader who left at the foot still opens at the first unread reply.
  void _place() {
    final unread = widget.unread;
    final feed = widget.feed;
    _readOwner = unread?.owner;
    _reported = -1;
    unread?.opened(feed.chat);
    unread?.addListener(_readElsewhere);
    if (widget.message case final target?) {
      _findingPlace = true;
      unawaited(_openMessage(feed, target));
      return;
    }
    final finding = feed.findingPlace;
    if (finding != null) {
      _findingPlace = true;
      unawaited(
        finding.then((_) {
          if (!mounted || widget.feed != feed) return;
          setState(_startOpening);
        }),
      );
      return;
    }
    _startOpening();
  }

  Future<void> _openMessage(TalkFeed feed, ChatItem target) async {
    final item = await feed.searchResult(target);
    if (!mounted || widget.feed != feed) return;
    if (item != null && TranscriptLayout.isMessage(item)) {
      _openedAtPlace = true;
      _placeOriginal(item);
    } else {
      _originalUnavailable();
    }
    setState(_startOpening);
  }

  void _startOpening() {
    _findingPlace = false;
    final feed = widget.feed;
    final unread = widget.unread;
    final saved = _openedAtPlace ? null : feed.place;
    if (saved != null && feed.items.any((item) => item.id == saved.id)) {
      _openedAtPlace = true;
      _saved = saved;
      _open.addAll(saved.open);
      _openRuns.addAll(saved.openRuns);
      _shutRuns.addAll(saved.shutRuns);
    }
    if (unread == null ||
        (!_openedAtPlace &&
            feed.loaded &&
            !feed.openedFromCache &&
            unread.unreadOf(feed.chat) == 0)) {
      _placed = true;
      if (!feed.loadingLatest) feed.finishOpening();
      return;
    }
    unawaited(_openUnread());
  }

  /// Leave the scroll position and the opening divider where they were.
  /// Only the number still unread on the jump button follows another device.
  void _readElsewhere() {
    final unread = widget.unread;
    if (unread == null || unread.owner != _readOwner || !_placed) return;
    final seq = unread.knownSeen(widget.feed.chat)?.seq;
    if (seq == null || seq <= _readThrough) return;
    _reported = seq;
    _readThrough = seq;
    _downRevision.value++;
  }

  Future<void> _openUnread() async {
    final feed = widget.feed;
    if (_opening == feed || (_placed && !_waitingForUnreadHistory)) return;
    _opening = feed;
    try {
      final seen =
          widget.unread?.knownSeen(feed.chat) ??
          await widget.unread!.seen(feed.chat);
      if (!mounted || feed != widget.feed) return;
      Future<void>? cached;
      if (!_placed) {
        _openingSeen = seen;
        if (_previewCached(feed)) {
          setState(() {});
        } else {
          cached = feed.readCachedBack(seq: seen.seq, since: seen.since);
        }
      }
      if (!feed.loaded) await feed.cacheReady;
      if (!mounted || feed != widget.feed) return;
      await feed.readBack(seq: seen.seq, since: seen.since);
      // Offline, let the local search finish before falling back.
      if (cached != null && !feed.reaches(seq: seen.seq, since: seen.since)) {
        await cached;
      }
      // Not read at all yet: tried again as the first page comes.
      if (!mounted || feed != widget.feed || !feed.loaded) return;
      final latest = widget.unread?.knownSeen(feed.chat) ?? seen;
      final reached = feed.reaches(seq: latest.seq, since: latest.since);
      if (_placed && !reached) return;
      feed.finishOpening();
      setState(() {
        if (_waitingForUnreadHistory) {
          _historyEnd = null;
          if (_original == null && !_openedAtPlace) _splitSeq = null;
        }
        _waitingForUnreadHistory = !reached;
        _placeAtSeen(feed, latest);
      });
    } finally {
      if (_opening == feed) _opening = null;
    }
  }

  /// Never paint a cached tail as the opening page while looking for an
  /// earlier unread reply. A local boundary can position the list, but
  /// only server coverage lets it advance the saved read marker.
  bool _previewCached(TalkFeed feed) {
    // A later page can introduce a gap even after we have shown the
    // reader's own messages. Recheck until the opening row is pinned.
    if (_splitSeq != null) return false;
    _seen = null;
    final seen = _openingSeen;
    if (seen == null ||
        !feed.openedFromCache ||
        feed.items.isEmpty ||
        feed.needsEarlierCache(seq: seen.seq, since: seen.since)) {
      return false;
    }
    final through = seen.seq ?? _seenBy(feed, seen.since);
    if (!feed.continuousToReply(through)) return false;
    if (widget.unread!.unreadOf(feed.chat) > 0 &&
        !feed.items.any((item) => item.seq > through && item.countsAsUnread)) {
      return false;
    }
    _seen = through;
    return true;
  }

  void _placeAtSeen(TalkFeed feed, ChatSeen seen) {
    _seen = seen.seq ?? _seenBy(feed, seen.since);
    _readThrough = _seen!;
    _reported = seen.seq ?? -1;
    _placed = true;
  }

  /// For a chat never read, the last item said by [since].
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

  /// Coalesce scrolling, but publish progress even if the chat stays open.
  void _reportRead() {
    if (_readOwner == null || _readThrough <= _reported) return;
    _saveRead ??= Timer(const Duration(milliseconds: 500), _keepSeen);
  }

  void _keepSeen([TalkFeed? left]) {
    _saveRead?.cancel();
    _saveRead = null;
    final unread = widget.unread;
    if (unread == null ||
        unread.owner != _readOwner ||
        !_placed ||
        _waitingForUnreadHistory) {
      return;
    }
    final feed = left ?? widget.feed;
    final through = _readThrough;
    if (through <= _reported) return;
    _reported = through;
    unawaited(
      unread.read(feed.chat, through, left: _unreadAfter(feed, through)),
    );
  }

  /// The agent's words and questions said after [seq].
  static int _unreadAfter(TalkFeed feed, int seq) {
    final latest = feed.latestConfirmedSeq;
    if (seq >= latest) return 0;
    return feed.items
        .where((item) => item.seq > seq && item.seq <= latest)
        .where((item) => item.countsAsUnread)
        .length;
  }

  /// The latest item whose top has come into view, once this frame is
  /// laid out: what the reader has had the chance to read.
  void _trackRead() {
    if (!_placed ||
        _waitingForUnreadHistory ||
        _checkingRead ||
        _reported >= widget.feed.latestConfirmedSeq) {
      return;
    }
    _checkingRead = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkingRead = false;
      if (!mounted ||
          !_scroll.hasClients ||
          !_visible ||
          !_placed ||
          _waitingForUnreadHistory) {
        return;
      }
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      final feed = widget.feed;
      if (_atFoot) {
        _readThrough = max(_readThrough, feed.latestConfirmedSeq);
        _reportRead();
        return;
      }
      final sliver = _liveStart.currentContext?.findRenderObject();
      if (sliver is! RenderSliverMultiBoxAdaptor) return;
      final viewport = RenderAbstractViewport.of(sliver);
      final bottom = context.size!.height;
      final latest = feed.latestConfirmedSeq;
      var through = _readThrough;
      for (
        var child = sliver.firstChild;
        child != null;
        child = sliver.childAfter(child)
      ) {
        final row = sliver.indexOf(child);
        if (row >= _liveThrough.length) continue;
        final seq = _liveThrough[row];
        if (seq > latest || seq <= through) continue;
        final top = child.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (top < bottom) through = seq;
      }
      if (through != _readThrough) {
        _readThrough = through;
        _downRevision.value++;
      }
      _reportRead();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncPulse();
    if (state == AppLifecycleState.resumed) {
      _trackRead();
    } else {
      _keepSeen();
      if (_visible) _keepPlace(widget);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ticking = TickerMode.of(context);
    _visible = ticking && ModalRoute.isCurrentOf(context) != false;
    _sendMotion.duration = controlMotionOf(context);
    // The confirmation dialog can still be closing when deletion arrives.
    _deleteMotion.duration = ticking ? _sendMotion.duration : Duration.zero;
    _animate = _sendMotion.duration != Duration.zero;
    _syncPulse();
    if (_deleteMotion.duration == Duration.zero) {
      _deleteMotion.stop();
      _leaving.clear();
    }
    if (!_animate) {
      _clearRunMotion();
      _sendMotion.value = 1;
    }
  }

  @override
  void didUpdateWidget(TalkView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      _keepPlace(oldWidget);
      _keepSeen(oldWidget.feed);
      _findingPlace = false;
      _openedAtPlace = false;
      _saved = null;
      _labels.clear();
      _open.clear();
      _openRuns.clear();
      _shutRuns.clear();
      oldWidget.unread?.removeListener(_readElsewhere);
      if (oldWidget.unread?.owner == _readOwner) {
        oldWidget.unread?.closed(oldWidget.feed.chat);
      }
      oldWidget.feed.removeListener(_changed);
      oldWidget.feed.pieces.removeListener(_streamChanged);
      _watchStream();
      widget.feed.addListener(_changed);
      _historyEnd = null;
      _splitSeq = null;
      _boundaryId = null;
      _original = null;
      _jump++;
      _endHighlight?.cancel();
      _highlighted = null;
      _seen = null;
      _openingSeen = null;
      _placed = false;
      _waitingForUnreadHistory = false;
      _placing = false;
      _toolAnchor = null;
      _movingBoundary = false;
      _clearRunMotion();
      _deleteMotion.stop();
      _leaving.clear();
      _sendMotion.value = 1;
      _readThrough = -1;
      _atFoot = true;
      _place();
    } else if (oldWidget.sentFrom != widget.sentFrom) {
      if (widget.sentFrom != null && _atFoot && _animate) {
        _sendMotion.forward(from: 0);
      } else {
        _sendMotion.value = 1;
      }
    }
    _syncPulse();
  }

  @override
  void deactivate() {
    // At disposal the lazy rows and their viewport have already unmounted.
    _keepPlace(widget);
    super.deactivate();
  }

  void _keepPlace(TalkView view) {
    if (_findingPlace || _placing || _splitSeq == null || !_scroll.hasClients) {
      return;
    }
    final at = _scroll.position;
    if (!at.hasContentDimensions) return;
    if (at.extentAfter <= 0.5) {
      view.feed.rememberPlace(null);
      return;
    }
    // Both halves are lazy. Inspect only mounted rows, in reading order.
    final header = view.padding.top;
    for (final history in [true, false]) {
      final key = history ? _historyStart : _liveStart;
      final list = key.currentContext?.findRenderObject();
      if (list is! RenderSliverMultiBoxAdaptor) continue;
      // During deactivation the viewport is detached. Its centre sits
      // at anchor 1, with history measured upwards from that boundary.
      final boundary = at.viewportDimension - at.pixels;
      for (
        var box = history ? list.lastChild : list.firstChild;
        box != null;
        box = history ? list.childBefore(box) : list.childAfter(box)
      ) {
        final i = list.indexOf(box);
        final index = _rows[history ? _splitRow - 1 - i : _splitRow + i];
        final item = _layout.items[index];
        final distance = list.childScrollOffset(box)!;
        final top = history
            ? boundary - distance - box.size.height
            : boundary + distance;
        if (!top.isFinite ||
            top + box.size.height <= header ||
            _leaving.contains(item.id) ||
            TalkFeed.pending(item)) {
          continue;
        }
        final run = _layout.runOf[index];
        view.feed.rememberPlace((
          id: item.id,
          seq: item.seq,
          offset: top + _labelHeight(item.id) - header,
          open: {..._open},
          openRuns: {
            ..._openRuns,
            if (run != null && _layout.open(run)) run.id,
          },
          shutRuns: {..._shutRuns},
        ));
        return;
      }
    }
  }

  @override
  void dispose() {
    _keepSeen();
    widget.unread?.removeListener(_readElsewhere);
    if (widget.unread?.owner == _readOwner) {
      widget.unread?.closed(widget.feed.chat);
    }
    WidgetsBinding.instance.removeObserver(this);
    widget.feed.removeListener(_changed);
    widget.feed.pieces.removeListener(_streamChanged);
    _clearRunMotion();
    _endHighlight?.cancel();
    _pulse.dispose();
    _sendMotion.dispose();
    _deleteMotion.dispose();
    _downRevision.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // The feed has already committed the removal. Keep the previous rows
  // just for the exit, sharing one clock across a selection and any
  // realtime echoes that arrive before the delete request returns.
  void _beginDeletion(TalkFeed feed) {
    if (_deleteMotion.duration == Duration.zero ||
        !_placed ||
        _rows.isEmpty ||
        !_scroll.hasClients ||
        _loadingHistory ||
        feed.items.length >= _layout.items.length) {
      return;
    }
    final remaining = {for (final item in feed.items) item.id};
    final removed = {
      for (final item in _layout.items)
        if (!remaining.contains(item.id) &&
            (!TalkFeed.pending(item) || widget.selectQueued))
          item.id,
    };
    if (removed.isEmpty) return;
    if (!_deleteMotion.isAnimating) {
      // Deleting older history on another device needn't hold up live
      // messages when none of the disappearing rows is mounted here.
      if (!_mountedRemoval(removed)) return;
      _deleteMotion.forward(from: 0);
    }
    _leaving.addAll(removed);
  }

  bool _mountedRemoval(Set<String> removed) {
    for (final history in [true, false]) {
      final key = history ? _historyStart : _liveStart;
      final list = key.currentContext?.findRenderObject();
      if (list is! RenderSliverMultiBoxAdaptor) continue;
      for (var box = list.firstChild; box != null; box = list.childAfter(box)) {
        final i = list.indexOf(box);
        final index = _rows[history ? _splitRow - 1 - i : _splitRow + i];
        if (removed.contains(_layout.items[index].id)) return true;
      }
    }
    return false;
  }

  void _changed() {
    // Its first page come: where it opens can be told now.
    final feed = widget.feed;
    if (_findingPlace) {
      setState(() {});
      return;
    }
    _beginDeletion(feed);
    if (!_placed) _previewCached(feed);
    if (!_placed || (_waitingForUnreadHistory && feed.reaches())) {
      unawaited(_openUnread());
    } else if (!feed.loadingLatest) {
      feed.finishOpening();
    }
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
      _atFoot = foot;
      _far = far;
      _syncPulse();
      _downRevision.value++;
    }
    _trackRead();
    _nearTop();
  }

  ValueChanged<String>? _quoteAction(ChatItem item) {
    if (item.kind != 'user' ||
        item.body['sender'] is Map ||
        !item.text.startsWith('> ')) {
      return null;
    }
    return (excerpt) =>
        jumpToReply(ReplyTarget.fromId(item.id), reply: item, excerpt: excerpt);
  }

  /// Legacy replies contain only the quoted Markdown. Only consider earlier
  /// messages, and never fall back to matching words for a known ID.
  Future<void> jumpToReply(
    ReplyTarget? target, {
    ChatItem? reply,
    String? excerpt,
  }) async {
    final request = ++_jump;
    final feed = widget.feed;
    var pages = 0;
    while (mounted && request == _jump && _scroll.hasClients) {
      final items = feed.items;
      final end = reply == null
          ? items.length
          : items.indexWhere((item) => item.id == reply.id);
      if (end < 0) return;
      for (var i = end - 1; i >= 0; i--) {
        final item = items[i];
        if (target != null &&
            TranscriptLayout.isRunItem(item) &&
            target.matches(item)) {
          final run = TranscriptRun.index(items, feed.gapsBefore)[i];
          _scrollToOriginal(run?.items.first ?? item, request);
          return;
        }
        if (!TranscriptLayout.isMessage(item)) continue;
        if (target != null
            ? target.matches(item)
            : replyExcerpt(item) == excerpt) {
          _scrollToOriginal(item, request);
          return;
        }
      }
      final seq = target?.seq;
      if ((seq != null && feed.reaches(seq: seq - 1)) ||
          (seq == null && pages++ >= 5) ||
          !await feed.loadOlderForReply()) {
        if (!mounted || request != _jump) return;
        _originalUnavailable();
        return;
      }
    }
  }

  void _originalUnavailable() {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      Notice(S.of(context).chatOriginalUnavailable, icon: Icons.info_outline),
    );
  }

  void _scrollToOriginal(ChatItem item, int request) {
    if (!_animate) {
      _placeOriginal(item);
      return;
    }
    final at = _scroll.position as _TalkScrollPosition;
    _ReplyOffset? target() {
      if (!mounted || request != _jump) return null;
      return _replyOffset(item.id);
    }

    final start = target();
    if (start != null && start.rowsAway == 0 && start.pixels == at.pixels) {
      _highlight(item.id);
      return;
    }
    // Older pages can arrive before their rows have been laid out. The
    // first tick runs after the tap and looks up the current row by ID.
    at.beginActivity(_ToReply(at, target, () => _highlight(item.id)));
  }

  /// Use the same coordinates as the saved place. If the original is
  /// outside the cache, travel only as far as the nearest measured edge
  /// this frame so even a very tall message cannot cause an overshoot.
  _ReplyOffset? _replyOffset(String id) {
    final row = _rowIndices[ValueKey(id)];
    if (row == null || _leaving.contains(id)) return null;
    final history = row < _splitRow;
    final key = history ? _historyStart : _liveStart;
    final list = key.currentContext?.findRenderObject();
    if (list is! RenderSliverMultiBoxAdaptor || list.firstChild == null) {
      return null;
    }
    final index = history ? _splitRow - 1 - row : row - _splitRow;
    var child = list.lastChild!;
    if (index < list.indexOf(child)) {
      child = list.firstChild!;
      while (list.indexOf(child) < index) {
        child = list.childAfter(child)!;
      }
    }
    final i = list.indexOf(child);
    var edge = list.childScrollOffset(child)!;
    // History grows upwards, so the far edge is the top of the row.
    if (index > i || (index == i && history)) edge += child.size.height;
    final at = _scroll.position;
    final boundary = at.viewportDimension - widget.padding.top - 8;
    final pixels = history ? boundary - edge : boundary + edge;
    return (
      pixels: pixels.clamp(at.minScrollExtent, at.maxScrollExtent),
      rowsAway: (i - index).abs(),
    );
  }

  void _placeOriginal(ChatItem item) {
    // The opening boundary places even an unbuilt row below the header in
    // one layout. Keep the read marker and the unread divider independent.
    _splitSeq = item.seq;
    _boundaryId = item.id;
    _historyStart = GlobalKey();
    _liveStart = GlobalKey();
    _atFoot = false;
    _placing = true;
    _highlight(item.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _placing = false;
      _scrolled();
    });
  }

  void _highlight(String id) {
    _endHighlight?.cancel();
    setState(() => _original = _highlighted = id);
    _endHighlight = Timer(const Duration(milliseconds: 1500), () {
      setState(() => _highlighted = null);
    });
  }

  Future<void> _toFoot() async {
    if (!_scroll.hasClients) return;
    _jump++;
    final at = _scroll.position as _TalkScrollPosition;
    if (!_animate) {
      at.jumpTo(at.maxScrollExtent);
      return;
    }
    final glide = _ToFoot(at);
    at.beginActivity(glide);
    await glide.done;
    // Layout can clamp a shorter than estimated list without notifying us.
    if (mounted) _scrolled();
  }

  /// Within a screen and a half of the earliest item read, the page before
  /// it is asked for.
  void _nearTop() {
    if ((!_placed && !widget.feed.openedFromCache) ||
        !_scroll.hasClients ||
        widget.feed.historyComplete) {
      return;
    }
    final at = _scroll.position;
    if (!at.hasContentDimensions) return;
    if (at.pixels - at.minScrollExtent < at.viewportDimension * 1.5) {
      widget.feed.wantAboveViewport();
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
    String? fileId,
  }) {
    final id = fileId ?? item.id;
    final box = row.findRenderObject()! as RenderBox;
    final viewport = RenderAbstractViewport.of(box);
    final anchor = (
      id: id,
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
        _boundaryId = _original = null;
        _historyStart = GlobalKey();
        _liveStart = GlobalKey();
        _movingBoundary = true;
      }
      if (runOpen == true) {
        _openRuns.remove(item.id);
        _shutRuns.add(item.id);
      } else if (runOpen == false) {
        _openRuns.add(item.id);
        _shutRuns.remove(item.id);
      } else if (!_open.remove(id)) {
        _open.add(id);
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
      () => _RunMotion(vsync: this, value: open ? 0 : 1),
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

  Key? _toolAnchorKey(String id, {required bool run}) {
    final anchor = _toolAnchor;
    return anchor != null && anchor.id == id && anchor.run == run
        ? anchor.key
        : null;
  }

  /// What is laid out around the items, worked out once a build.
  late TranscriptLayout<TalkMark> _layout;
  ({TranscriptLayout<TalkMark> layout, Map<String, int> index})? _afterDeletion;

  @override
  Widget build(BuildContext context) {
    final feed = widget.feed;
    final loading = _loadingHistory;
    final items = loading ? feed.itemsWhileOpening : feed.items;
    final ready = feed.loaded && !loading && _placed;
    if (items.isNotEmpty || _leaving.isNotEmpty) {
      return _buildTranscript(items, ready: ready);
    }
    return ValueListenableBuilder(
      valueListenable: feed.pieces,
      builder: (context, pieces, _) {
        if (pieces.isNotEmpty || (ready && widget.working)) {
          return _buildTranscript(items, ready: ready, pieces: pieces);
        }
        if (!ready) return const _HistoryProgress();
        return Center(
          child: Text(
            S.of(context).chatEmpty,
            style: TextStyle(color: AppTheme.of(context).faint, fontSize: 14),
          ),
        );
      },
    );
  }

  Widget _buildTranscript(
    List<ChatItem> current, {
    required bool ready,
    Map<String, String>? pieces,
  }) {
    final feed = widget.feed;
    final end = ready
        ? _historyEnd ??= feed.latestConfirmedSeq
        : feed.latestConfirmedSeq;
    final layout = TranscriptLayout<TalkMark>.of(
      current,
      working: widget.working,
      seen: _seen,
      end: end,
      openRuns: _openRuns,
      shutRuns: _shutRuns,
      gapsBefore: _loadingHistory ? const {} : feed.gapsBefore,
      marks: widget.marks,
      markTime: (mark) => mark.at,
      mustOpen: (item) => widget.onAllow != null && refusedByAuto(item.body),
    );
    if (_leaving.isEmpty) {
      _layout = layout;
      _afterDeletion = null;
    } else {
      // Neighbours can become one group. Close their two half-gaps
      // along with the deleted row so the final frame doesn't jump.
      _afterDeletion = (
        layout: layout,
        index: {for (final (i, item) in layout.items.indexed) item.id: i},
      );
    }
    final items = _layout.items;
    // Put the saved item at the sliver boundary so no height estimates
    // above it affect its position. A missing item falls back to unread.
    if (_splitSeq == null &&
        (_openedAtPlace || ready || (_seen != null && _layout.newCount > 0))) {
      final saved = _saved;
      int? first;
      if (saved != null) {
        final found = items.indexWhere((item) => item.id == saved.id);
        if (found >= 0) {
          first = _layout.hidden(found) ? _layout.runOf[found]!.start : found;
        }
        if (first == found) {
          _boundaryId = saved.id;
        } else {
          _saved = null;
        }
      }
      first ??= _layout.newCount > 0 ? _layout.newAt : null;
      _splitSeq = first == null ? end + 1 : items[first].seq;
      if (first != null) {
        _placing = true;
        _atFoot = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || widget.feed != feed) return;
          _placing = false;
          _saved = null;
          _scrolled();
        });
      } else {
        _atFoot = true;
      }
    }
    // Keep the boundary through feed updates so paging above it and receiving
    // messages below it preserve the scroll offsets on both sides.
    final boundary = _splitSeq ?? end + 1;
    // Sequences can tie and a queued original can change its sequence.
    var firstLive = _boundaryId == null
        ? -1
        : items.indexWhere((item) => item.id == _boundaryId);
    if (firstLive < 0) {
      _boundaryId = null;
      firstLive = items.indexWhere((item) => item.seq >= boundary);
    } else {
      _splitSeq = items[firstLive].seq;
    }
    _split = firstLive < 0 ? items.length : firstLive;
    final rows = _layout.rowIndices(moving: _runMotion.containsKey);
    final firstRow = rows.indexWhere((index) => index >= _split);
    final split = firstRow < 0 ? rows.length : firstRow;
    _rows = rows;
    _splitRow = split;
    // A folded header represents everything up to the next visible row.
    // Keep these positions with the sliver even as the feed changes.
    _liveThrough = [
      for (var i = split; i < rows.length; i++)
        items[i + 1 < rows.length ? rows[i + 1] - 1 : items.length - 1].seq,
    ];
    final indices = {
      for (var i = 0; i < rows.length; i++) ValueKey(items[rows[i]].id): i,
    };
    _rowIndices = indices;
    // Only the latest stop at the limit can be ticked, and only until the
    // user writes again: what was said after it stands in for carrying on.
    var live = items.lastIndexWhere(
      (item) => CarryOn.stops(item.kind, item.body),
    );
    if (live >= 0 && items.skip(live + 1).any((item) => item.kind == 'user')) {
      live = -1;
    }
    // Stamp the user's words, the lead-in to a tool bubble and the agent's
    // last answer once the turn ends, so its time stays still while working.
    final stamped = <int>{};
    var answered = !widget.working;
    for (var i = items.length - 1; i >= 0; i--) {
      final kind = items[i].kind;
      if (kind == 'user') {
        stamped.add(i);
        answered = true;
      } else if (kind == 'text' &&
          (answered ||
              (i + 1 < items.length && _layout.runOf[i + 1] != null))) {
        stamped.add(i);
        answered = false;
      }
    }
    // The first and last message now carry their half of the outer gaps.
    final firstInset = items.isNotEmpty && _messageBand(0)
        ? _halfGap(items.first)
        : 0.0;
    final lastInset =
        items.isNotEmpty &&
            _messageBand(items.length - 1) &&
            _layout.groupAt(items.length - 1, streaming: _streaming).last
        ? 7.0
        : 0.0;
    final scroll = CustomScrollView(
      scrollBehavior: PhoneScrolling.of(context),
      cacheExtent: ProbeRows.enabled ? 720 : GlassSliver.extentOf(context),
      key: ObjectKey(feed),
      controller: _scroll,
      center: _liveStart,
      anchor: 1,
      slivers: [
        _HistoryTop(
          top: widget.padding.top + 8 - firstInset,
          measure: (extent) => _historyExtent = extent,
        ),
        (ProbeRows.enabled ? ProbeSliver.builder : GlassSliver.builder)(
          key: _historyStart,
          itemCount: split,
          findChildIndexCallback: (key) {
            final i = indices[key];
            return i != null && i < split ? split - 1 - i : null;
          },
          itemBuilder: (context, i) {
            final index = rows[split - 1 - i];
            return _tile(items, index, live, stamped.contains(index));
          },
        ),
        (ProbeRows.enabled ? ProbeSliver.builder : GlassSliver.builder)(
          key: _liveStart,
          itemCount: rows.length - split,
          findChildIndexCallback: (key) {
            final i = indices[key];
            return i != null && i >= split ? i - split : null;
          },
          itemBuilder: (context, i) {
            final index = rows[split + i];
            return _tile(items, index, live, stamped.contains(index));
          },
        ),
        SliverToBoxAdapter(
          child: pieces != null
              ? _foot(pieces)
              : ValueListenableBuilder(
                  valueListenable: feed.pieces,
                  builder: (context, pieces, _) => _foot(pieces),
                ),
        ),
        Builder(
          builder: (context) => SliverPadding(
            padding: EdgeInsets.only(
              bottom:
                  widget.padding.bottom +
                  TalkOverlap.of(context) +
                  12 -
                  lastInset,
            ),
          ),
        ),
      ],
    );
    final down = ListenableBuilder(
      listenable: _downRevision,
      builder: (context, _) {
        final unread = _atFoot || !_placed
            ? 0
            : _unreadAfter(feed, _readThrough);
        return _far || unread > 0
            ? _DownButton(count: unread, onTap: _toFoot)
            : const SizedBox.shrink();
      },
    );
    final messages = SelectionArea(
      child: NotificationListener<ScrollNotification>(
        onNotification: (event) {
          if (event.depth != 0) return false;
          // A drag can also take over while the quoted page is loading.
          if (event is ScrollStartNotification && event.dragDetails != null) {
            _jump++;
          }
          // A desktop window may close without disposing the route.
          if (event is ScrollEndNotification) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && widget.feed == feed && _visible) {
                _keepPlace(widget);
              }
            });
          }
          return false;
        },
        child: GlassBody(child: widget.wrapScroll?.call(scroll) ?? scroll),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final overlap = TalkOverlap.of(context);
        final height = box.maxHeight + overlap;
        _trackRead();
        return OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: height,
          maxHeight: height,
          child: Stack(
            children: [
              Positioned.fill(child: messages),
              Positioned(
                right: 14,
                bottom: widget.padding.bottom + overlap + 12,
                child: down,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _foot(Map<String, String> pieces) => GlassRow(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final mark in _layout.footMarks)
          _TranscriptColumn(key: ValueKey('m${mark.id}'), child: mark.line),
        for (final (i, MapEntry(key: id, value: text))
            in pieces.entries.indexed)
          _streamBubble(id, text, _layout.streamGroup(i, pieces.length)),
        if (_loadingHistory && !widget.feed.openedFromCache)
          const _TranscriptColumn(
            child: _Spaced(top: 14, child: _HistoryProgress()),
          )
        else if (widget.working && pieces.isEmpty)
          _TranscriptColumn(child: _Spaced(top: 14, child: _Working(_pulse))),
      ],
    ),
  );

  Widget _streamBubble(String id, String text, BubbleGroup group) =>
      _TranscriptColumn(
        key: ValueKey('w$id'),
        halfPane: true,
        child: _Spaced(
          top: group.first ? 14 : ChatBubbleFrame.gap,
          child: IncomingChatBubble(
            media: _bubbleMedia,
            text: '$text ▍',
            group: group,
          ),
        ),
      );

  /// [list]'s item [i], spaced from the one above it: tools in a run sit
  /// close, as one block of work.
  Widget _tile(List<ChatItem> list, int i, int live, bool stamp) {
    final item = list[i];
    final layout = _layout;
    final run = layout.runOf[i];
    final motion = _runMotion[run?.id];
    Widget tile = _itemTile(list, i, live, stamp);
    if (_messageBand(i)) {
      final source = run?.items.first ?? item;
      final picked = widget.selected.contains(source.id);
      final selecting = widget.selected.isNotEmpty;
      final toggle = selecting ? _toggleAction(source) : null;
      // Keep the bubble mounted through entry and exit. During selection
      // its whole row, including photos, links and reactions, toggles it.
      tile = Semantics(
        selected: selecting ? picked : null,
        child: GestureDetector(
          behavior: selecting
              ? HitTestBehavior.opaque
              : HitTestBehavior.deferToChild,
          onTap: toggle,
          onLongPress: toggle,
          child: TweenAnimationBuilder<double>(
            duration: controlMotionOf(context),
            curve: Curves.easeOutCubic,
            tween: Tween(end: picked ? 1 : 0),
            child: IgnorePointer(ignoring: selecting, child: tile),
            builder: (context, amount, child) {
              if (amount == 0) {
                return ColoredBox(color: Colors.transparent, child: child);
              }
              final colour = SurfaceBox.drawnOf(
                context,
                Surface.messageSelection,
              ).colour;
              return ColoredBox(
                color: colour.withValues(alpha: colour.a * amount),
                child: child,
              );
            },
          ),
        ),
      );
    }
    if (item.id == _original) {
      // Fade just the paint so an original photo stays mounted.
      final active = item.id == _highlighted && widget.selected.isEmpty;
      final accent = AppTheme.accentOf(context).color;
      tile = TweenAnimationBuilder<double>(
        duration: controlMotionOf(context),
        tween: Tween(end: active ? 0.22 : 0),
        child: tile,
        builder: (_, alpha, child) => ColoredBox(
          key: ValueKey(('reply', item.id)),
          color: accent.withValues(alpha: alpha),
          child: child,
        ),
      );
    }
    final leaving = _afterDeletion != null && _leaving.contains(item.id);
    final day = layout.dayAt[i];
    final removeDay =
        leaving &&
        day != null &&
        !_afterDeletion!.layout.dayAt.values.any(
          (at) => DateUtils.isSameDay(at, day),
        );
    Widget dismiss(Widget child) => _DeletingMessage(
      motion: _deleteMotion,
      right: item.kind == 'user' && _outgoingAlignment == Alignment.centerRight,
      child: child,
    );
    if (leaving && !removeDay) tile = dismiss(tile);
    final news = layout.newAt == i ? layout.newCount : 0;
    final marks = layout.marksAt[i] ?? const <TalkMark>[];
    // A day's pill, what happened before the item, and the line over what
    // came while the chat was left, above the item they begin with.
    final gap = layout.gapsBefore.contains(i);
    if (gap || day != null || news > 0 || marks.isNotEmpty) {
      final labels = [
        if (gap)
          _TranscriptColumn(
            child: _HistoryGap(feed: widget.feed, after: list[i - 1].seq),
          ),
        if (day != null)
          _TranscriptColumn(
            halfPane: true,
            child: _DayPill(day: day, first: i == 0),
          ),
        for (final mark in marks)
          _TranscriptColumn(key: ValueKey('m${mark.id}'), child: mark.line),
        if (news > 0) _TranscriptColumn(child: _NewSince(count: news)),
      ];
      final heading = Column(
        key: _labels.putIfAbsent(item.id, GlobalKey.new),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: labels,
      );
      tile = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (run != null && i != run.start)
            _RunReveal(motion: motion, open: layout.open(run), child: heading)
          else
            heading,
          KeyedSubtree(key: const ValueKey('item'), child: tile),
        ],
      );
    }
    return KeyedSubtree(
      key: ValueKey(item.id),
      child: GlassRow(child: removeDay ? dismiss(tile) : tile),
    );
  }

  bool _messageBand(int i, [TranscriptLayout<TalkMark>? layout]) {
    final rows = layout ?? _layout;
    return widget.onToggle != null &&
        (rows.runOf[i] != null || TranscriptLayout.isMessage(rows.items[i]));
  }

  List? _photoFiles(ChatItem item) {
    final files = item.body['files'];
    return (item.kind == 'text' ||
                (item.kind == 'user' && item.body['sender'] is! Map)) &&
            files is List &&
            files.isNotEmpty &&
            ChatFiles.isPhotoReference(files.last)
        ? files
        : null;
  }

  double _halfGap(ChatItem item) => _photoFiles(item) != null ? 4 : 7;

  EdgeInsets _spacing(
    TranscriptLayout<TalkMark> layout,
    int i,
    BubbleGroup group,
  ) {
    final list = layout.items;
    final item = list[i];
    final above = i > 0 ? list[i - 1] : null;
    // Split each gap between the two rows even outside selection mode.
    // Neighbouring highlights meet without moving the scroll anchor.
    final run = layout.runOf[i];
    final after = (run?.end ?? i) + 1;
    final band = _messageBand(i, layout);
    final split = above == null ? band : _messageBand(i - 1, layout);
    final top = split ? 7.0 : (above == null ? 0.0 : 14.0);
    final joinedTop = split ? ChatBubbleFrame.gap / 2 : ChatBubbleFrame.gap;
    final bottom = !band
        ? 0.0
        : after == list.length
        ? (group.last ? 7.0 : 0.0)
        : group.last
        ? _halfGap(list[after])
        : ChatBubbleFrame.gap / 2;
    final close =
        above != null &&
        TranscriptLayout.isRunItem(above) &&
        TranscriptLayout.isRunItem(item);
    if (run != null) {
      final first = run.start == i;
      final open = layout.open(run) || _runMotion.containsKey(run.id);
      final last = open ? run.end == i : first;
      return EdgeInsets.only(
        top: first ? (group.first ? top : joinedTop) : 0,
        bottom: last ? bottom : 0,
      );
    }
    final separateTop = _photoFiles(item) != null
        ? (split ? 4.0 : (above == null ? 0.0 : 8.0))
        : (close ? 4.0 : top);
    return EdgeInsets.only(
      top: group.first ? separateTop : joinedTop,
      bottom: bottom,
    );
  }

  Widget _itemTile(List<ChatItem> list, int i, int live, bool stamp) {
    final item = list[i];
    final group = _layout.groupAt(i, streaming: _streaming);
    final run = _layout.runOf[i];
    final at = item.at;
    Widget spaced({Key? key, required Widget child}) {
      final padding = _spacing(_layout, i, group);
      final next = _afterDeletion;
      final j = next?.index[item.id];
      if (next != null && j != null) {
        final target = _spacing(
          next.layout,
          j,
          next.layout.groupAt(j, streaming: _streaming),
        );
        if (target != padding) {
          return AnimatedBuilder(
            key: key,
            animation: _deleteMotion,
            child: child,
            builder: (_, child) => Padding(
              padding: EdgeInsets.lerp(padding, target, _deleteMotion.value)!,
              child: child,
            ),
          );
        }
      }
      return Padding(key: key, padding: padding, child: child);
    }

    if (run != null) {
      final open = _layout.open(run);
      final first = run.start == i;
      final motion = _runMotion[run.id];
      final revealing = open || motion != null;
      final last = revealing ? run.end == i : first;
      final source = run.items.first;
      // Shrink the contents inside the frame so the clip follows the
      // visible bottom and the gap to the next message stays constant.
      final tool = _RunReveal(
        motion: motion,
        open: open,
        child: Padding(
          padding: EdgeInsets.fromLTRB(13, 3, 12, i == run.end ? 9 : 3),
          child: _shown(item, i, live),
        ),
      );
      final part = _RunPart(
        group: group,
        first: first,
        last: last,
        open: revealing,
        runEnd: motion?.end,
        child: first
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _RunHead(
                    pulse: _pulse,
                    key: _toolAnchorKey(item.id, run: true),
                    run: run,
                    open: open,
                    onTap: (row) {
                      if (!run.mustOpen) {
                        _toggleTool(row, item, i, runOpen: open);
                      }
                    },
                  ),
                  tool,
                ],
              )
            : tool,
      );
      return spaced(child: _messageRow(source, i, part, halfPane: !revealing));
    }
    if (_photoFiles(item) case final files?) {
      final attachments = ChatAttachments(
        media: _bubbleMedia,
        files: files,
        uploaded: _uploadOf(item),
        right: item.kind == 'user',
        alignLeft: Desk.wideOf(context),
        group: group,
        caption: item.text,
        onQuote: _quoteAction(item),
        at: at,
        stamp: stamp,
        holdForMenu: !_canSelect(item),
        onActions: _messageActions(item),
      );
      return spaced(
        key: ValueKey(item.id),
        child: _messageRow(
          item,
          i,
          item.kind == 'user'
              ? Align(
                  alignment: _outgoingAlignment,
                  child: ChatMessageLift(
                    lift: _liftFor(item.id),
                    child: attachments,
                  ),
                )
              : attachments,
        ),
      );
    }
    final edits = _layout.editsAt(i);
    final message = item.kind == 'text'
        ? IncomingChatBubble(
            footer: edits.isEmpty ? null : ChatChangesButton(edits),
            media: _bubbleMedia,
            text: item.text,
            group: group,
            files: item.body['files'],
            at: stamp ? at : null,
            onActions: _messageActions(item),
          )
        : _shown(item, i, live, group: group);
    return spaced(
      key: ValueKey(item.id),
      child: _messageRow(
        item,
        i,
        stamp &&
                at != null &&
                !TranscriptLayout.carriedOn(item) &&
                item.kind != 'text' &&
                !(item.kind == 'user' && item.body['sender'] is! Map)
            ? _Stamped(at: at, child: message)
            : message,
      ),
    );
  }

  Alignment get _outgoingAlignment =>
      Desk.wideOf(context) ? Alignment.centerLeft : Alignment.centerRight;

  ChatUpload? _uploadOf(ChatItem item) =>
      TalkFeed.pending(item) && item.body['files'] is List
      ? Agents.instance.uploadOf(widget.feed.chat, item.id)
      : null;

  ChatBubbleMedia get _bubbleMedia => (
    load: widget.feed.photo,
    known: widget.feed.knownPhoto,
    download: widget.feed.downloadOf,
    video: widget.feed.video,
  );

  ChatSendLift? _liftFor(String id) {
    final from = widget.sentFrom;
    if (from == null || from.id != id || _sendMotion.isCompleted) return null;
    return (origin: from.origin, motion: _sendMotion);
  }

  bool _canSelect(ChatItem item) =>
      widget.onToggle != null &&
      (widget.selectQueued || !TalkFeed.pending(item));

  VoidCallback? _toggleAction(ChatItem item) =>
      _canSelect(item) ? () => widget.onToggle!(item) : null;

  ValueChanged<MessageTap>? _messageActions(ChatItem item) =>
      widget.onMessage != null &&
          TranscriptLayout.isMessage(item) &&
          (_canSelect(item) ||
              widget.replyAction != null ||
              item.text.trim().isNotEmpty ||
              widget.feed.canReact(item) ||
              (item.kind == 'user' &&
                  item.body['sender'] is! Map &&
                  item.at != null))
      ? (tap) => widget.onMessage!(item, tap)
      : null;

  Widget _messageRow(
    ChatItem item,
    int i,
    Widget message, {
    bool halfPane = true,
  }) {
    final run = _layout.runOf[i];
    final canSwipe = run != null || TranscriptLayout.isMessage(item);
    // Keep the entire row touchable, including the gutters and the space
    // beside a narrow bubble. Leave reactions outside the swipe.
    Widget column(Widget child) => _TranscriptColumn(
      halfPane: canSwipe && halfPane,
      child: _Spaced(top: 0, child: child),
    );

    // Claim a hold on the bubble before the transcript's SelectionArea.
    // Once selecting, the whole row handles both taps and holds.
    final selecting = widget.selected.isNotEmpty;
    final bubble = canSwipe
        ? _SwipeReply(
            key: ValueKey(run?.id),
            run: run == null ? null : (view: this, id: run.id),
            onReply: selecting ? null : widget.replyAction?.call(item, run),
            child: column(
              GestureDetector(
                onLongPress: selecting ? null : _toggleAction(item),
                child: message,
              ),
            ),
          )
        : column(message);
    final sender = item.body['sender'];
    final right = item.kind == 'user' && sender is! Map;
    final reaction = item.reaction?.emoji;
    final chip = reaction == null
        ? null
        : column(_reaction(item, reaction, right));
    if (!_messageBand(i)) {
      return _withReaction(bubble, chip);
    }

    // Slide into the spare width beside a bubble without rewrapping its
    // words on every frame. Full-width event cards have no spare width.
    final wide = Desk.wideOf(context);
    final full = sender is Map && sender['event'] != null;
    final room = (MediaQuery.sizeOf(context).width - 32) * 0.06;
    final offset = wide || full
        ? 32.0
        : right
        ? 10.0
        : min(32.0, 10 + room);
    return TweenAnimationBuilder<double>(
      duration: controlMotionOf(context),
      curve: Curves.easeOutCubic,
      tween: Tween(end: widget.selected.isNotEmpty ? 1 : 0),
      child: bubble,
      builder: (_, amount, child) {
        final dx = amount * offset;
        return Transform.translate(
          offset: Offset(dx, 0),
          child: _withReaction(
            Stack(
              clipBehavior: Clip.none,
              fit: StackFit.passthrough,
              children: [
                if (full && !wide)
                  Padding(
                    padding: EdgeInsets.only(right: 22 * amount),
                    child: child,
                  )
                else
                  child!,
                if (amount > 0 &&
                    _canSelect(item) &&
                    (run == null || i == run.start))
                  Positioned(
                    // Keep the ring centred 20pt from the left edge
                    // and 18pt above the bubble foot, clear of reactions.
                    left:
                        20 - MessageCheck.diameter / 2 - dx - 32 * (1 - amount),
                    bottom: run == null ? 18 - MessageCheck.diameter / 2 : null,
                    top: run == null ? null : 22 - MessageCheck.diameter / 2,
                    child: MessageCheck(
                      picked: widget.selected.contains(item.id),
                    ),
                  ),
              ],
            ),
            chip,
          ),
        );
      },
    );
  }

  Widget _withReaction(Widget bubble, Widget? chip) => chip == null
      ? bubble
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [bubble, chip],
        );

  Widget _reaction(ChatItem item, String emoji, bool right) {
    final actions = _messageActions(item);
    return Align(
      alignment: right ? _outgoingAlignment : Alignment.centerLeft,
      child: SelectionContainer.disabled(
        child: Builder(
          builder: (context) => IconButton(
            tooltip: S.of(context).chatReaction,
            style: IconButton.styleFrom(
              backgroundColor: AppTheme.of(context).panelHi,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            onPressed: actions == null
                ? null
                : () => actions((bubble: context, position: null)),
            icon: Text(emoji, style: const TextStyle(fontSize: 16)),
          ),
        ),
      ),
    );
  }

  Widget _toolRows(ChatItem item, int index) {
    final edits = ToolEdit.of(item.body);
    Widget row(String id, ToolEdit? edit) => ChatToolRow(
      pulse: _pulse,
      key: _toolAnchorKey(id, run: false),
      name: '${item.body['name']}',
      line: '${item.body['line'] ?? ''}',
      edit: edit,
      detail: '${item.body['detail'] ?? ''}'.trim(),
      output: '${item.body['output'] ?? ''}'.trim(),
      done: item.body['done'] == true,
      failed: item.body['failed'] == true,
      open: _open.contains(id),
      onTap: (row) => _toggleTool(row, item, index, fileId: id),
      onAllow: widget.onAllow == null || !refusedByAuto(item.body)
          ? null
          : () => widget.onAllow!(item),
    );
    if (edits.length <= 1) return row(item.id, edits.firstOrNull);
    return Column(
      children: [
        for (final (i, edit) in edits.indexed) row('${item.id}:file:$i', edit),
      ],
    );
  }

  Widget _shown(
    ChatItem item,
    int i,
    int live, {
    BubbleGroup group = const BubbleGroup(),
  }) => switch (item.kind) {
    'user' when TranscriptLayout.carriedOn(item) => _Note(
      text: item.text.trim() == CutOff.words
          ? S.of(context).chatCarriedOnCut
          : S.of(context).chatCarriedOn,
      error: false,
      icon: Icons.play_arrow_rounded,
    ),
    'user' => OutgoingChatBubble(
      alignment: _outgoingAlignment,
      group: group,
      text: item.text,
      files: item.body['files'],
      media: _bubbleMedia,
      sender: item.body['sender'],
      at: item.at,
      read: _layout.answered(i),
      pending: TalkFeed.pending(item),
      uploaded: _uploadOf(item),
      edited: item.body['edited'] == true,
      lift: _liftFor(item.id),
      onTap: _messageActions(item),
      onQuote: _quoteAction(item),
    ),
    'thinking' => ChatThinkingRow(
      text: item.text,
      open: _open.contains(item.id),
      onTap: () => _toggle(item.id),
    ),
    'tool' => _toolRows(item, i),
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
}

// The last sliver above the live boundary knows the height of all history.
// Read it during layout so scrolling never needs to rebuild this spacer.
class _HistoryTop extends SliverPadding {
  final ValueChanged<double> measure;

  _HistoryTop({required double top, required this.measure})
    : super(padding: EdgeInsets.only(top: top));

  @override
  RenderSliverPadding createRenderObject(BuildContext context) =>
      _HistoryPadding(padding: padding, measure: measure);

  @override
  void updateRenderObject(BuildContext context, _HistoryPadding renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject.measure = measure;
  }
}

class _HistoryPadding extends RenderSliverPadding {
  ValueChanged<double> measure;
  _HistoryPadding({required super.padding, required this.measure});

  @override
  void performLayout() {
    super.performLayout();
    measure(constraints.precedingScrollExtent + geometry!.scrollExtent);
  }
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

typedef _ReplyOffset = ({double pixels, int rowsAway});

/// Keep one interruptible scroll while the lazy lists measure the way to
/// the original. A drag disposes the activity without triggering a highlight.
class _ToReply extends ScrollActivity {
  final _ReplyOffset? Function() target;
  final VoidCallback arrived;
  late final Ticker _ticker;
  Duration _previous = Duration.zero;
  double? _acceleration;

  _ToReply(_TalkScrollPosition at, this.target, this.arrived) : super(at) {
    _ticker = at.context.vsync.createTicker(_tick)..start();
  }

  @override
  bool get shouldIgnorePointer => true;
  @override
  bool get isScrolling => true;
  @override
  double velocity = 0;

  void _tick(Duration elapsed) {
    final seconds =
        (elapsed - _previous).inMicroseconds / Duration.microsecondsPerSecond;
    _previous = elapsed;
    if (seconds == 0) return;
    final goal = target();
    final at = delegate as ScrollMetrics;
    if (goal == null || at.viewportDimension == 0) {
      delegate.goIdle();
      return;
    }
    final remaining = goal.pixels - at.pixels;
    // Allow a short bubble per unseen row only to decide when to brake.
    // At 64 screens/s² a one-screen trip takes about a quarter second.
    final estimate = remaining.abs() + goal.rowsAway * 44.0;
    final acceleration = _acceleration ??=
        64 * min(at.viewportDimension, 2 * estimate);
    final speed = min(
      velocity.abs() + acceleration * seconds,
      sqrt(2 * acceleration * estimate),
    );
    // Bound layout work and keep intervening rows visible on late frames.
    final step = min(
      (velocity.abs() + speed) * seconds / 2,
      at.viewportDimension / 2,
    );
    velocity = speed * remaining.sign;
    if (remaining.abs() > step) {
      delegate.setPixels(at.pixels + step * remaining.sign);
      return;
    }
    if (remaining != 0) delegate.setPixels(goal.pixels);
    if (goal.rowsAway != 0 && remaining != 0) return;
    delegate.goIdle();
    if (goal.rowsAway == 0) arrived();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// Glide from the reader's position even when many screens away. The lazy
/// list revises its length as rows come into view. Travel the same fraction
/// of the remaining distance each frame as on the original curve.
class _ToFoot extends DrivenScrollActivity {
  final double _end;
  double _previous;

  _ToFoot(_TalkScrollPosition super.at)
    : _end = at.maxScrollExtent,
      _previous = at.pixels,
      super(
        from: at.pixels,
        to: at.maxScrollExtent,
        duration: _duration(at),
        curve: at.extentAfter > 2 * at.viewportDimension
            ? Curves.easeInOut
            : Curves.easeOutCubic,
        vsync: at.context.vsync,
      );

  static Duration _duration(ScrollMetrics at) {
    final screens = at.extentAfter / max(1.0, at.viewportDimension);
    return Duration(
      milliseconds: (280 + 36 * (screens - 2)).clamp(280, 720).round(),
    );
  }

  @override
  bool applyMoveTo(double value) {
    final at = delegate as ScrollMetrics;
    if (value >= _end) return super.applyMoveTo(at.maxScrollExtent);
    final fraction = (value - _previous) / (_end - _previous);
    _previous = value;
    return super.applyMoveTo(at.pixels + at.extentAfter * fraction);
  }
}

class _TalkScrollPosition extends ScrollPositionWithSingleContext {
  final bool Function() followsFoot;
  final double? Function() placesAt;
  final double Function() historyExtent;
  final double? Function(ScrollPosition) toolScrollCorrection;
  double? _toolMin;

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
      // Allow room above a short chat as a tool opens. As it folds, let
      // the header move down once the last row reaches the foot.
      final target = min(pixels + shift, maxScrollExtent);
      _toolMin = target < minScrollExtent ? target : null;
      minScrollExtent = min(minScrollExtent, target);
      if ((pixels - target).abs() > 0.01) {
        correctPixels(target);
        return false;
      }
      return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
    }
    if (_toolMin case final offset?) {
      // Retire that extra room once the reader scrolls back into the chat.
      if (pixels >= minScrollExtent) {
        _toolMin = null;
      } else {
        minScrollExtent = min(minScrollExtent, offset);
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
                activity is! _ToReply &&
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
              Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context)),
              style: TextStyle(color: p.faint, fontSize: 11.5),
            ),
          ),
        ),
      ],
    );
  }
}

class _DeletingMessage extends StatelessWidget {
  final Animation<double> motion;
  final bool right;
  final Widget child;

  const _DeletingMessage({
    required this.motion,
    required this.right,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: ExcludeFocus(
        child: AnimatedBuilder(
          animation: motion,
          child: child,
          builder: (_, child) {
            final t = motion.value;
            final height =
                1 -
                const Interval(.25, 1, curve: Curves.easeInOut).transform(t);
            return ClipRect(
              child: Align(
                heightFactor: height,
                child: Opacity(
                  opacity: 1 - const Interval(0, .85).transform(t),
                  child: Transform.scale(
                    alignment: right
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    scale: 1 - .38 * t,
                    child: child,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}

/// Keep rows on the left. Messages take at most half the pane, and
/// interactive cards and notices can use the full reading width.
class _TranscriptColumn extends StatelessWidget {
  final bool halfPane;
  final Widget child;

  const _TranscriptColumn({
    super.key,
    this.halfPane = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => Desk.wideOf(context)
      ? Align(
          alignment: Alignment.topLeft,
          child: LayoutBuilder(
            builder: (_, box) => SizedBox(
              width: min(640.0, halfPane ? box.maxWidth / 2 : box.maxWidth),
              child: child,
            ),
          ),
        )
      : child;
}

class _Spaced extends StatelessWidget {
  final double top;
  final Widget child;

  const _Spaced({required this.top, required this.child});

  @override
  Widget build(BuildContext context) =>
      Padding(padding: EdgeInsets.fromLTRB(16, top, 16, 0), child: child);
}

// An expanded run is one bubble spread across lazy rows. Move its mounted
// parts together and draw a single arrow in the row containing their centre.
class _RunPull extends AnimationController {
  final rows = <BuildContext>{};
  BuildContext? arrow;
  double? top;

  _RunPull({required super.vsync, required super.upperBound});

  void centreArrow() {
    final bounds = <BuildContext, Rect>{};
    for (final row in rows) {
      final box = row.findRenderObject()! as RenderBox;
      if (!box.attached || !box.hasSize || box.size.isEmpty) continue;
      bounds[row] = box.localToGlobal(Offset.zero) & box.size;
    }
    if (bounds.isEmpty) return;
    final middle = bounds.values
        .reduce((a, b) => a.expandToInclude(b))
        .center
        .dy;
    final host = bounds.entries.firstWhere(
      (e) => e.value.bottom >= middle && e.value.top <= middle,
      orElse: () => bounds.entries.first,
    );
    arrow = host.key;
    top = middle - host.value.top - ChatReplyIndicator.extent / 2;
  }
}

class _SwipeReply extends StatefulWidget {
  final ({TalkViewState view, String id})? run;
  final VoidCallback? onReply;
  final Widget child;

  const _SwipeReply({
    super.key,
    required this.run,
    required this.onReply,
    required this.child,
  });

  @override
  State<_SwipeReply> createState() => _SwipeReplyState();
}

class _SwipeReplyState extends State<_SwipeReply>
    with SingleTickerProviderStateMixin {
  static const _commitDistance = 40.0;
  static const _freeTravel = 64.0;
  static const _stretch = 48.0;
  late final AnimationController _pull;
  Offset? _start;
  bool _fullyRevealed = false;

  @override
  void initState() {
    super.initState();
    const limit = _freeTravel + _stretch;
    final run = widget.run;
    if (run == null) {
      _pull = AnimationController(vsync: this, upperBound: limit);
    } else {
      _pull = run.view._runPulls.putIfAbsent(
        run.id,
        () => _RunPull(vsync: run.view, upperBound: limit),
      )..rows.add(context);
    }
  }

  @override
  void didUpdateWidget(_SwipeReply oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onReply == null) _settle();
  }

  @override
  void dispose() {
    final pull = _pull;
    if (pull is _RunPull) {
      pull.rows.remove(context);
      if (pull.rows.isEmpty) {
        final run = widget.run!;
        run.view._runPulls.remove(run.id);
        pull.dispose();
      } else {
        if (pull.arrow == context) pull.arrow = null;
        if (_start != null && pull.value > 0) pull.animateTo(0);
      }
    } else {
      pull.dispose();
    }
    super.dispose();
  }

  void _update(DragUpdateDetails details) {
    final start = _start;
    if (start == null) return;
    // _ReplyDrag already checks touch slop. Track the full swipe past the
    // reply threshold before easing into resistance on longer pulls.
    final pull = max(0.0, start.dx - details.globalPosition.dx);
    final revealed = pull >= _commitDistance;
    if (revealed && !_fullyRevealed) {
      unawaited(HapticFeedback.heavyImpact());
    }
    _fullyRevealed = revealed;
    if (MediaQuery.disableAnimationsOf(context)) return;
    final extra = pull - _freeTravel;
    _pull.value = extra <= 0
        ? pull
        : _freeTravel + _stretch * extra / (_stretch + extra);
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
    // Match the chat's Back flick in the opposite direction.
    final flick = travel.dx >= 20 && (details.primaryVelocity ?? 0) <= -400;
    if (reply != null &&
        (travel.dx >= _commitDistance || flick) &&
        travel.dx > travel.dy.abs()) {
      reply();
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    // Flutter ends an accepted drag even when its pointer is cancelled.
    onPointerCancel: (_) => _settle(),
    child: RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        if (widget.onReply != null)
          _ReplyDrag: GestureRecognizerFactoryWithHandlers<_ReplyDrag>(
            _ReplyDrag.new,
            // Match Back's touch slop or it can win a gradual left drag
            // before this recognizer reaches Flutter's default threshold.
            (drag) => drag
              ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
              ..onStart = (details) {
                _pull.stop();
                if (_pull case final _RunPull run) {
                  run.duration = controlMotionOf(context);
                  run.centreArrow();
                }
                _start = details.globalPosition;
                _fullyRevealed = false;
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
          final run = _pull is _RunPull ? _pull : null;
          return Stack(
            alignment: Alignment.centerRight,
            fit: StackFit.passthrough,
            clipBehavior: Clip.none,
            children: [
              if (pull > 0 && (run == null || run.arrow == this.context))
                Positioned(
                  top: run?.top,
                  right: 16 + (pull - ChatReplyIndicator.extent) / 2,
                  child: ChatReplyIndicator(
                    reveal: min(1.0, pull / _commitDistance),
                    returning: _pull.isAnimating,
                  ),
                ),
              Transform.translate(offset: Offset(-pull, 0), child: child),
            ],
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
        ? s.chatCarryOnScheduled(chatTimeLabel(context, at))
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

class _HistoryGap extends StatefulWidget {
  final TalkFeed feed;
  final int after;

  const _HistoryGap({required this.feed, required this.after});

  @override
  State<_HistoryGap> createState() => _HistoryGapState();
}

class _HistoryGapState extends State<_HistoryGap> {
  bool _loading = false;

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      await widget.feed.fillGap(widget.after);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: SelectionContainer.disabled(
      child: TextButton.icon(
        onPressed: _loading ? null : _load,
        icon: _loading
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.unfold_more_rounded, size: 18),
        label: Text(S.of(context).loadMissingMessages),
      ),
    ),
  );
}

class _HistoryProgress extends StatelessWidget {
  const _HistoryProgress();

  @override
  Widget build(BuildContext context) => Center(
    child: SizedBox.square(
      dimension: 24,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: AppTheme.of(context).muted,
      ),
    ),
  );
}

class _Working extends StatelessWidget {
  final Animation<double> pulse;

  const _Working(this.pulse);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Row(
      children: [
        ChatWorkingOrbit(pulse: pulse),
        const SizedBox(width: 7),
        Text(
          S.of(context).chatRunning,
          style: TextStyle(color: p.faint, fontSize: 13),
        ),
      ],
    );
  }
}

class _RunMotion extends AnimationController {
  final end = GlobalKey();

  _RunMotion({required super.vsync, required super.value})
    : super(animationBehavior: AnimationBehavior.preserve);
}

/// One shared animation clips the run's rows in their lazy list slots.
class _RunReveal extends StatelessWidget {
  final Animation<double>? motion;
  final bool open;
  final Widget child;

  const _RunReveal({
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
            alignment: Alignment.topLeft,
            heightFactor: amount,
            child: SizedBox(width: double.infinity, child: child),
          ),
        );
      },
    );
  }
}

/// Keep long runs lazy. The head and each revealed row paint adjoining
/// sections of one bubble, with a single check beside the summary.
class _RunPart extends StatelessWidget {
  final BubbleGroup group;
  final bool first;
  final bool last;
  final bool open;
  final GlobalKey? runEnd;
  final Widget child;

  const _RunPart({
    required this.runEnd,
    required this.group,
    required this.first,
    required this.last,
    required this.open,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final wide = Desk.wideOf(context);
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: wide ? 1 : .94,
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wide && !open ? 240 : double.infinity,
          ),
          child: ChatBubbleFrame(
            key: last ? runEnd : null,
            runEnd: runEnd,
            right: false,
            group: group,
            continuesAbove: !first,
            continuesBelow: !last,
            child: SurfaceBox(
              surface: Surface.chatCards,
              colour: AppTheme.of(context).panel,
              child: Padding(
                padding: ChatBubbleFrame.inset(false),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RunHead extends StatelessWidget {
  final Animation<double> pulse;
  final TranscriptRun run;
  final bool open;
  final ValueChanged<BuildContext> onTap;

  const _RunHead({
    super.key,
    required this.pulse,
    required this.run,
    required this.open,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final summary = ToolSummary(S.of(context), run);
    final at = run.items.last.at;
    final compact = !open && Desk.wideOf(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onTap(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 11, 12, 11),
          child: Row(
            mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
            children: [
              Icon(
                open
                    ? Icons.keyboard_arrow_down_rounded
                    : Icons.keyboard_arrow_right_rounded,
                size: 20,
                color: p.muted,
              ),
              const SizedBox(width: 4),
              Flexible(
                fit: compact ? FlexFit.loose : FlexFit.tight,
                child: _RunLabel(summary),
              ),
              if (run.running || summary.failed) const SizedBox(width: 8),
              if (run.running)
                ChatWorkingOrbit(pulse: pulse)
              else if (summary.failed)
                Icon(
                  Icons.error_outline_rounded,
                  size: 15,
                  color: AppColors.danger,
                ),
              if (at != null) ...[
                const SizedBox(width: 10),
                SelectionContainer.disabled(
                  child: Text(
                    Dates.time(
                      at,
                      h24: MediaQuery.alwaysUse24HourFormatOf(context),
                    ),
                    style: TextStyle(color: p.faint, fontSize: 11.5),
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

class _RunLabel extends StatelessWidget {
  final ToolSummary summary;

  const _RunLabel(this.summary);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final label = LayoutBuilder(
      builder: (_, box) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth),
            child: Text(
              summary.count,
              style: TextStyle(
                color: p.text,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: Text(
                summary.names,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            ),
          ),
        ],
      ),
    );
    final changes = summary.changes;
    if (changes.empty) return label;
    final count = Tooltip(
      message: S.of(context).chatChanges,
      triggerMode: TooltipTriggerMode.manual,
      child: InkWell(
        onTap: () => showChatChanges(context, summary.edits),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 3),
          child: ChatChangeCount(changes),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (_, box) {
        // Keep the tool count readable in a narrow split pane or at large type.
        if (box.maxWidth < MediaQuery.textScalerOf(context).scale(168)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [label, count],
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .42),
              child: count,
            ),
          ],
        );
      },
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
