import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart'
    show CarryOn, ChatUsage, UsageLimit, Wire;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/agents.dart' show sizeWord;
import 'package:caldo_worker/mcp/allows.dart';
import 'package:caldo_worker/mcp/subscriptions.dart' show Subscription;
import 'package:caldo_worker/models/chat_context.dart'
    show bigContext, roughTokens;
import '../models/chat_quote.dart';
import '../models/failed_chat_reply.dart' show restoreFailedChatReply;
import '../presentation/transcript_layout.dart';
import 'package:caldo_worker/models/task.dart';
import '../services/agents.dart';
import '../services/attachments.dart';
import '../services/chat_uploads.dart';
import '../services/chat_transfer.dart';
import '../services/local_connection.dart';
import 'package:caldo_worker/services/chat_files.dart';
import '../services/push.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/scroll_glass.dart';
import '../widgets/terminal_keys.dart';
import '../widgets/terminal_lines.dart';
import '../widgets/probe_rows.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import 'package:caldo_worker/utils/uuid.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_attachment_picker.dart';
import '../widgets/chat_bubbles.dart' show MessageTap;
import '../widgets/chat_transfer_overlay.dart';
import '../widgets/chat_composer.dart';
import '../widgets/chat_header_glass.dart';
import '../widgets/chat_reply_indicator.dart';
import '../widgets/chat_selection.dart';
import '../widgets/chat_tool_rows.dart' show ToolSummary;
import '../widgets/chat_usage.dart';
import '../widgets/choice_sheet.dart';
import '../widgets/control_motion.dart';
import '../widgets/date_time_pickers.dart';
import '../widgets/desk.dart';
import '../widgets/form_actions.dart';
import '../widgets/glass.dart';
import '../widgets/islands.dart';
import '../widgets/photo_viewer.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show BarRoom, KeyboardRoom;
import '../widgets/screen_header.dart';
import '../widgets/settings_glyph.dart';
import '../widgets/settings_panel.dart';
import '../widgets/surface_places.dart';
import '../widgets/talk_view.dart';
import 'agent_catalog_screens.dart';
import 'agent_chat_widgets.dart';
import 'agent_labels.dart';
import 'agent_routes.dart';
import 'chat_model_picker.dart';
import 'chat_rows.dart';
import 'chat_subscriptions.dart';
import 'chat_terminal.dart';
import 'new_chat_screen.dart';

part 'chat_profile_motion.dart';
part 'chat_settings.dart';

/// One chat: Claude's or Codex's as a chat ([TalkView]), and beside it its
/// terminal, where the agent's own screen runs; any other agent's terminal
/// alone. One program at a time has the session, so moving between the
/// two moves the chat — the side not holding it says so, with a button.
///
/// Live shells take keys at the prompt. The optional command field keeps
/// a draft local until Send, Tab or a cursor key hands it to the shell.
class ChatScreen extends StatefulWidget {
  final String chat;

  /// The chat selected in the list, at the root of the conversation pane.
  final bool paneRoot;
  final ChatItem? message;

  /// Copies made elsewhere in the app, in the field to go with the next
  /// message ([sendToAgent]).
  final List<Attachment> files;

  const ChatScreen({
    super.key,
    required this.chat,
    this.files = const [],
    this.paneRoot = false,
    this.message,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ReactionChoices extends PopupMenuEntry<String> {
  final String? selected;

  const _ReactionChoices({required this.selected});

  @override
  double get height => 48;

  @override
  bool represents(String? value) => ChatItem.reactionChoices.contains(value);

  @override
  State<_ReactionChoices> createState() => _ReactionChoicesState();
}

class _ReactionChoicesState extends State<_ReactionChoices> {
  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceEvenly,
    children: [
      for (final emoji in ChatItem.reactionChoices)
        SizedBox(
          width: 42,
          height: widget.height,
          child: IconButton(
            isSelected: emoji == widget.selected,
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              backgroundColor: emoji == widget.selected
                  ? Theme.of(context).colorScheme.secondaryContainer
                  : null,
            ),
            onPressed: () => Navigator.pop(context, emoji),
            icon: Text(
              emoji,
              style: const TextStyle(fontSize: 22),
              textScaler: TextScaler.noScaling,
            ),
          ),
        ),
    ],
  );
}

enum _ChatRequest {
  start,
  restart,
  interrupt,
  stop;

  bool get startsChat => this == start || this == restart;
}

bool _turnActive(String? state) => state == 'running' || state == 'asking';

typedef _SelectedMessage = ({ChatItem item, TranscriptRun? run});

class _ChatScreenState extends State<ChatScreen>
    with SingleTickerProviderStateMixin {
  final _agents = Agents.instance;
  // A conversation can stay in chat for its entire lifetime.
  late final _terminal =
      (_chat?.agent == 'shell'
            ? ShellTerminal(onBlockedPaste: _plainLineOnly)
            : Terminal(maxLines: 10000))
        ..onOutput = _typed
        ..onResize = (cols, rows, _, _) => _sized(cols, rows);
  final _controller = TerminalController();
  final _termScroll = ScrollController();
  final _termFocus = FocusNode();
  late bool _draftingCommand;
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _inputKey = GlobalKey();
  final _undoInput = UndoHistoryController();
  final _composerKey = GlobalKey();
  ({String id, Offset origin})? _sentFrom;
  double? _compactComposerHeight;
  late final _expansion = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.dismissed) {
        setState(() => _compactComposerHeight = null);
      }
    });
  late final ValueNotifier<String> _draft;
  final _transcript = GlobalKey<TalkViewState>();
  late final ValueNotifier<ChatQuote?> _replyDraft;
  late final ValueNotifier<List<FailedChatReply>> _failedReplies;
  ChatFeed? _feed;
  TalkFeed? _talk;
  bool _checkedEntrance = false;
  Animation<double>? _entrance;
  Completer<void>? _entered;
  double _font = TerminalFont.standard;
  Offset? _backSwipeStart;
  AgentChatRoute? _backSwipeRoute;

  /// Which side is on show, once chosen: else the side holding the chat.
  bool? _asChat;

  final _selected = <String>{};
  bool _deleting = false;

  /// The message being edited and the draft to restore afterwards.
  ChatItem? _editing;
  bool _queuedEdit = false;
  bool _savingEdit = false;

  Chat? get _chat => _agents.chat(widget.chat);

  @override
  void initState() {
    super.initState();
    if (widget.message != null) _asChat = true;
    _draft = _agents.draftOf(widget.chat)..addListener(_restoreDraft);
    _replyDraft = _agents.replyDraftOf(widget.chat);
    _failedReplies = _agents.failedRepliesOf(widget.chat);
    _lastChat = _chat;
    _joinStart();
    _agents.sendChanges.addListener(_joinStart);
    _restoreDraft();
    _attachmentDraft = _agents.attachmentDraftOf(widget.chat);
    if (widget.files.isNotEmpty) {
      _attachmentDraft.value = [..._files, ...widget.files];
    }
    _draftingCommand = _input.text.isNotEmpty || _files.isNotEmpty;
    _attachmentDraft.addListener(_attachmentsChanged);
    _input.addListener(_saveDraft);
    _agents.addListener(_changed);
    _agents.watch();
    if (_chat == null && _agents.signedIn) unawaited(_readChat());
    Push.looking(widget.chat);
    unawaited(_readLater());
    TerminalFont.read().then((size) {
      if (mounted && _font != size) setState(() => _font = size);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expansion.duration = controlMotionOf(context);
    if (_expansion.duration == Duration.zero && _expansion.isAnimating) {
      _expansion.value = _expansion.isForwardOrCompleted ? 1 : 0;
    }
    if (_checkedEntrance) return;
    _checkedEntrance = true;
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    // Flutter can lay out the destination offstage for Hero measurement
    // before the visible slide. Its animation looks complete in that frame.
    if (animation != null &&
        (route?.offstage == true ||
            animation.status == AnimationStatus.forward)) {
      _entered = Completer<void>();
      _entrance = animation..addStatusListener(_entranceChanged);
    }
    _follow();
  }

  void _entranceChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) _finishEntrance();
  }

  void _finishEntrance() {
    _entrance?.removeStatusListener(_entranceChanged);
    _entrance = null;
    final entered = _entered;
    if (entered != null && !entered.isCompleted) entered.complete();
  }

  void _attachmentsChanged() => setState(() {});

  void _saveDraft() {
    if (_editing == null) _draft.value = _input.text;
  }

  void _restoreDraft() {
    if (_editing != null) return;
    final text = _draft.value;
    if (_input.text == text) return;
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Muted, or heard again; a refusal said, not lost.
  Future<void> _mute() async {
    final chat = _chat;
    if (chat == null) return;
    try {
      await _agents.mute([chat.id], muted: !chat.muted);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  void dispose() {
    Push.left(widget.chat);
    _agents.removeListener(_changed);
    _agents.sendChanges.removeListener(_joinStart);
    _agents.unwatch();
    _feed?.close();
    _finishEntrance();
    _talk?.dispose();
    _sizing?.cancel();
    _laterCheck?.cancel();
    _requestFeedback?.cancel();
    _draft.removeListener(_restoreDraft);
    _attachmentDraft.removeListener(_attachmentsChanged);
    _expansion.dispose();
    _input.dispose();
    _inputFocus.dispose();
    _undoInput.dispose();
    _controller.dispose();
    _termScroll.dispose();
    _termFocus.dispose();
    super.dispose();
  }

  bool _readingChat = false;

  Future<void> _readChat() async {
    if (_readingChat) return;
    setState(() => _readingChat = true);
    try {
      await _agents.readChat(widget.chat);
    } catch (_) {
      // The list can still supply the row. Otherwise offer another try.
    } finally {
      if (mounted) setState(() => _readingChat = false);
    }
  }

  Chat? _lastChat;
  Object? _lastChatView;
  List<Chat> _lastChildren = const [];

  void _changed() {
    if (!mounted) return;
    final chat = _chat;
    final worker = _agents.worker(chat?.workerId);
    final kind = _kindOf(chat);
    final children = _agents.childrenOf(widget.chat);
    final snapshot = (
      chat,
      _agents.chat(chat?.parentId ?? ''),
      _agents.signedIn,
      _agents.loaded,
      _agents.canStartAgain(widget.chat),
      _agents.canLaunch(widget.chat),
      _agents.workers.length > 1 ? worker?.name : null,
      (
        chat != null && _agents.away(chat) != null,
        chat != null && _agents.checkingWorker(chat),
      ),
      (
        kind?.label,
        kind?.prompt,
        kind?.files,
        kind?.later,
        kind?.clears,
        kind?.compacts,
        _canSubchat,
      ),
      chat == null ? null : _agents.accountOf(chat),
    );
    if (snapshot == _lastChatView && listEquals(children, _lastChildren)) {
      return;
    }
    _lastChatView = snapshot;
    _lastChildren = children;
    if (_compactComposerHeight != null && chat?.live != true && !_held(chat)) {
      _expansion.value = 0;
    }
    final previous = _lastChat;
    _lastChat = chat;
    final stateChanged = chat?.state != previous?.state;
    final stateAdvanced =
        chat != null && previous != null && chat.reportsStateAfter(previous);
    // A refresh can skip a whole turn and return to the same state name.
    if (stateChanged || stateAdvanced) {
      _talk?.state.value = null;
    }
    _requestProgress();
    // The worker can move a saved retry when a turn hits the limit again.
    final note = chat?.note;
    final reachedLimit = chat?.state == ChatState.limited && stateChanged;
    if (reachedLimit || (note != previous?.note && note != null)) {
      unawaited(_readLater());
    }
    _follow();
    _checkSelection();
    // Started again: it takes the size it is shown at.
    final view = _viewSize;
    if ((_chat?.live ?? false) && view != null && _toldSize != view) {
      _sized(view.$1, view.$2);
    }
    setState(() {});
  }

  /// The size the view lays the terminal out at, while it does.
  (int, int)? _viewSize;
  bool _forcing = false;

  /// Starts reading the chat once it is known whether it has ended: opened
  /// from a task's form, the list may not have been read yet.
  ///
  /// What it wrote is drawn at the size it was last written at: drawn at
  /// another, xterm loses the alternate screen Claude draws in as it
  /// resizes, and only the bits redrawn since show. A live chat is then
  /// told the view's size, and redraws whole at it.
  void _follow() {
    final chat = _chat;
    if (chat == null) return;
    if (chat.talks && _talk == null) {
      try {
        _talk = _agents.talk(widget.chat, showHistoryAfter: _entered?.future)
          ..addListener(_checkSelection)
          ..state.addListener(_requestProgress);
      } catch (_) {
        // Signed out meanwhile.
      }
    }
    _showOpening();
    // A chat in its chat has no terminal to read until it is moved there.
    if (_feed != null || (chat.talks && chat.inChat)) return;
    if (!chat.live || _viewSize == null) {
      _forcing = true;
      _terminal.resize(chat.cols, chat.rows);
      _forcing = false;
    }
    try {
      _feed = _agents.feed(widget.chat, _show);
    } catch (_) {
      // Signed out meanwhile: nothing to show.
    }
  }

  /// An ended chat keeps the last of its alternate screen: Claude draws
  /// there, and leaving it as it exits would leave nothing to read back.
  late final _clean = TermCleaner(keepAlternate: () => !(_chat?.live ?? true));

  /// While what the agent wrote is being drawn: whatever the terminal
  /// says then is its answer to a question in it (what terminal is this,
  /// where is the cursor), which tmux on the worker has answered already.
  /// Sent on, it would be typed into the agent — and again each time the
  /// chat's past is read back.
  bool _drawing = false;

  void _show(String data) {
    _drawing = true;
    try {
      _terminal.write(_clean.add(data));
    } finally {
      _drawing = false;
    }
  }

  // The send queue combines keys while a previous write is in flight.
  void _typed(String data) {
    if (_drawing || !mounted || _chat?.live != true) return;
    final keys = TermSwipe.wheelFixed(data);
    if (keys.isNotEmpty) {
      unawaited(_sendTerminal(() => _agents.keys(widget.chat, keys)));
    }
  }

  Future<void> _sendTerminal(
    Future<void> Function() send, {
    String? draft,
  }) async {
    try {
      await send();
    } catch (error) {
      if (draft != null &&
          _draft.value.isEmpty &&
          error is! LocalDeliveryUnconfirmed) {
        _draft.value = draft;
      }
      if (!mounted) return;
      final s = S.of(context);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            error is LocalDeliveryUnconfirmed
                ? s.chatUnconfirmed
                : s.chatSendFailed,
          ),
        ),
      );
    }
  }

  /// The terminal laid out at a new size: told to the worker once it has
  /// settled, not on every frame of the keyboard sliding.
  Timer? _sizing;
  (int, int)? _toldSize;

  void _sized(int cols, int rows) {
    if (_forcing) return;
    _viewSize = (cols, rows);
    // An ended chat is shown at its own size; sent, it would be drawn at
    // the wrong one next time.
    if (!(_chat?.live ?? false)) return;
    _sizing?.cancel();
    _sizing = Timer(const Duration(milliseconds: 400), () {
      final chat = _chat;
      if (_toldSize == (cols, rows) || chat == null || !chat.live) return;
      // After a local resize the saved dimensions can lag behind tmux.
      final first = _toldSize == null;
      _toldSize = (cols, rows);
      if (first && chat.cols == cols && chat.rows == rows) return;
      unawaited(_sendTerminal(() => _agents.resize(widget.chat, cols, rows)));
    });
  }

  Future<void> _send() async {
    if (_savingEdit) return;
    if (_editing case final item?) {
      final text = _input.text.trimRight();
      if (text.trim().isEmpty) return;
      if (!_queuedEdit) {
        _stopEditing();
        unawaited(_agents.edit(widget.chat, item, text, over: _talk));
        return;
      }
      if (text == item.text) {
        _stopEditing();
        return;
      }
      setState(() => _savingEdit = true);
      bool saved;
      try {
        saved = await _agents.editQueued(widget.chat, item, text);
      } catch (_) {
        saved = false;
      }
      if (!mounted) return;
      setState(() => _savingEdit = false);
      if (saved) {
        _stopEditing();
      } else {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          Notice(S.of(context).chatEditFailed, icon: Icons.error_outline),
        );
      }
      return;
    }
    final files = _files;
    final text = _input.text;
    final chat = _chat;
    if (chat != null &&
        chat.agent == 'shell' &&
        chat.live &&
        files.isEmpty &&
        text.isEmpty) {
      _terminal.keyInput(TerminalKey.enter);
      return;
    }
    if (files.isEmpty &&
        text.trim().isEmpty &&
        (chat == null || chat.inChat || _held(chat) || !chat.live)) {
      return;
    }
    final over = chat?.inChat == true || _held(chat) ? _talk : null;
    final onLocalMessage = _liftFromInput(over);
    final quote = over == null ? null : _replyDraft.value;
    if (quote != null) _replyDraft.value = null;
    if (files.isNotEmpty) _attachmentDraft.value = const [];
    _input.clear();
    _closeComposerAfterSend();
    if (files.isEmpty &&
        quote == null &&
        chat != null &&
        chat.inChat &&
        chat.live) {
      // In a terminal, the program reads these commands itself.
      if (text.trim() == '/clear' && _canClear) {
        unawaited(_agents.clear(widget.chat));
        return;
      }
      if (text.trim() == '/compact' && _canCompact) {
        unawaited(_agents.compact(widget.chat));
        return;
      }
    }
    final sent = await _sendLine(
      text,
      quote: quote,
      over: over,
      files: files,
      onLocalMessage: onLocalMessage,
    );
    if (!sent) {
      _restoreFailedLine(text, quote, files: files);
    }
  }

  /// Send the excerpt as ordinary Markdown so it follows the message through
  /// history and gives the agent the same context that the user can see.
  static String _withQuote(String text, ChatQuote? quote) {
    if (quote == null) return text;
    final block = quote.text.split('\n').map((line) => '> $line').join('\n');
    return text.isEmpty ? block : '$block\n\n$text';
  }

  ValueChanged<String>? _liftFromInput(TalkFeed? over) {
    if (over == null || controlMotionOf(context) == Duration.zero) return null;
    final box = _inputKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    // Capture the draft's position before clearing it can shrink the field,
    // close the expanded editor, or dismiss the keyboard. Offset for the
    // difference between the field and the bubble's text insets.
    final origin = box.localToGlobal(const Offset(2, 5));
    if (!origin.isFinite) return null;
    return (id) => setState(() => _sentFrom = (id: id, origin: origin));
  }

  Future<bool> _sendLine(
    String text, {
    ChatQuote? quote,
    TalkFeed? over,
    List<Attachment> files = const [],
    ValueChanged<String>? onLocalMessage,
  }) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final s = S.of(context);
    final chat = _chat;
    final wake =
        chat != null &&
        !chat.live &&
        !_startingChat &&
        _agents.canLaunch(widget.chat);
    final afterDelivery =
        chat != null &&
        _agents.queuesMessages(chat) &&
        chat.state != ChatState.failed;
    if (wake && !afterDelivery) {
      if (chat.state != ChatState.waiting) {
        unawaited(_requestChat(_ChatRequest.restart));
      } else if (chat.taskUuid != null) {
        unawaited(_requestChat(_ChatRequest.start));
      }
    }
    try {
      await _agents.line(
        widget.chat,
        _withQuote(chat?.agent == 'shell' ? text : text.trimRight(), quote),
        replyTo: quote?.target,
        releaseFiles: true,
        wakeAfterSend: wake && afterDelivery && !_deleting && _request == null,
        over: over,
        files: files,
        onLocalMessage: onLocalMessage,
      );
    } on ChatTransferCancelled {
      return false;
    } catch (error) {
      if (messenger?.mounted ?? false) {
        messenger!.showSnackBar(
          SnackBar(
            content: Text(switch (error) {
              LocalDeliveryUnconfirmed() => s.chatUnconfirmed,
              ChatUploadFailure(:final name, unreadable: true) =>
                '${s.attachmentReadFailed} ($name)',
              ChatUploadFailure(:final name, temporary: true) =>
                '${s.chatSendFailed} ($name)',
              ChatUploadFailure(:final name) => s.chatFilesFailed(name),
              _ when files.isNotEmpty && chatConnectionLost(error) =>
                s.chatUnconfirmed,
              _ => s.chatSendFailed,
            }),
          ),
        );
      }
      return false;
    }
    return true;
  }

  void _restoreFailedLine(
    String text,
    ChatQuote? quote, {
    DateTime? at,
    List<Attachment> files = const [],
  }) {
    final failed = (text: text, quote: quote, at: at, files: files);
    final restored = restoreFailedChatReply(
      failed,
      draft: _draft.value,
      quote: _replyDraft.value,
      busy: _editing != null || _savingEdit,
      hasFiles: _files.isNotEmpty,
    );
    if (restored == null) {
      _failedReplies.value = [..._failedReplies.value, failed];
      return;
    }
    if (files.isNotEmpty) _attachmentDraft.value = files;
    if (restored.quote != null) _replyDraft.value = restored.quote;
    _draft.value = restored.text;
  }

  Future<void> _retryFailedReply(List<FailedChatReply> displayed) async {
    if (!identical(_failedReplies.value, displayed)) return;
    final reply = displayed.first;
    _failedReplies.value = displayed.sublist(1);
    final at = reply.at;
    final sent = at == null
        ? await _sendLine(
            reply.text,
            quote: reply.quote,
            over: _talk,
            files: reply.files,
          )
        : await _saveLater(reply.text.trim(), reply.quote, at);
    if (!sent) {
      _failedReplies.value = [reply, ..._failedReplies.value];
    }
  }

  Widget _failedReplyBar(S s, {required bool flush}) => ValueListenableBuilder(
    valueListenable: _failedReplies,
    builder: (context, replies, _) {
      if (replies.isEmpty) return const SizedBox.shrink();
      final reply = replies.first;
      final preview = [
        if (reply.files.isNotEmpty)
          reply.files.map((file) => file.name).join(', '),
        if (reply.text.isNotEmpty) reply.text,
      ].join(' · ');
      return ChatMessageContextBar(
        text: preview,
        label: s.chatFailed,
        icon: Icons.error_outline_rounded,
        flush: flush,
        details: _withQuote(preview, reply.quote),
        action: IconButton(
          tooltip: s.chatRetrySend,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          onPressed: () => _retryFailedReply(replies),
        ),
        onCancel: () {
          if (identical(_failedReplies.value, replies)) {
            _failedReplies.value = replies.sublist(1);
            reply.files.forEach(Attachments.instance.discardChatCopy);
          }
        },
      );
    },
  );

  List<_SelectedMessage> get _selectedMessages {
    final feed = _talk!;
    final items = feed.items;
    late final runs = TranscriptRun.index(items, feed.gapsBefore);
    return [
      for (final (i, item) in items.indexed)
        if (_selected.contains(item.id) && _selectable(item))
          if (TranscriptLayout.isMessage(item))
            (item: item, run: null)
          else if (runs[i]?.start == i)
            (item: item, run: runs[i]),
    ];
  }

  String _selectionText(
    List<_SelectedMessage> messages,
    String Function(ChatItem) words,
  ) {
    final s = S.of(context);
    return [
      for (final (:item, :run) in messages)
        run == null ? words(item) : ToolSummary(s, run).text,
    ].join('\n\n');
  }

  void _checkSelection() {
    if (_selected.isEmpty) return;
    final remaining = _selectedMessages;
    // A selected run may finish or acquire a different head during paging.
    if (remaining.length != _selected.length ||
        remaining.any((m) => m.run != null)) {
      setState(() => _selected.retainAll(remaining.map((m) => m.item.id)));
    }
  }

  bool _selectable(ChatItem item) => !TalkFeed.pending(item) || _held(_chat);

  void _toggleMessage(ChatItem item) {
    if (_deleting || !_selectable(item)) return;
    if (_selected.isEmpty) {
      _inputFocus.unfocus();
      if (!_talk!.items.any((current) => current.id == item.id)) return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selected.remove(item.id)) _selected.add(item.id);
    });
  }

  void _clearSelection() => setState(_selected.clear);

  Future<void> _deleteMessages() async {
    final s = S.of(context);
    final selection = _selectedMessages;
    final messages = [
      for (final (:item, :run) in selection) ...(run?.items ?? [item]),
    ];
    final chat = _chat;
    if (chat == null || messages.isEmpty) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(s.deleteMessagesQuestion(selection.length)),
        content: Text(s.cannotBeUndone),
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
    if (!mounted || confirmed != true) return;
    setState(() => _deleting = true);
    try {
      if (messages.any(TalkFeed.pending)) {
        await _agents.deleteQueued(chat, messages, _talk!);
      } else {
        await _talk!.deleteMessages(messages);
      }
      if (mounted && messages.any((item) => item.id == _editing?.id)) {
        _stopEditing();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(s.deleteMessagesFailed)));
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(Notice(S.of(context).chatCopied, icon: Icons.copy_rounded));
  }

  void _replyTo(ChatItem source, String excerpt) {
    if (_savingEdit) return;
    _stopEditing();
    _replyDraft.value = (text: excerpt, target: ReplyTarget.of(source));
    _inputFocus.requestFocus();
  }

  Future<void> _messageTapped(
    ChatItem item,
    MessageTap tap, {
    required TalkFeed talk,
    required bool canEdit,
    required bool held,
    required bool canReply,
  }) async {
    final s = S.of(context);
    final outgoing = item.kind == 'user' && item.body['sender'] is! Map;
    final reactions = talk.canReact(item);
    final excerpt = canReply ? replyExcerpt(item) : '';
    final canCopy = item.text.trim().isNotEmpty;
    final opening = held && item.id == 'u${Wire.openingKey}';
    PopupMenuItem<String> action(String value, IconData icon, String label) =>
        PopupMenuItem(
          value: value,
          child: Row(
            children: [
              Icon(
                icon,
                size: 22,
                color: value == 'reply' ? replyIconColourOf(context) : null,
              ),
              const SizedBox(width: 14),
              Flexible(child: Text(label)),
            ],
          ),
        );

    final what = await showMessageMenu<String>(
      bubble: tap.bubble,
      position: tap.position,
      alignRight: outgoing && !Desk.wideOf(context),
      reactions: reactions
          ? _ReactionChoices(selected: item.reaction?.emoji)
          : null,
      items: [
        if (excerpt.isNotEmpty)
          action('reply', Icons.reply_rounded, s.chatReply),
        if (canCopy) action('copy', Icons.copy_outlined, s.chatCopy),
        if (outgoing && canEdit && (opening || canCopy))
          action('edit', Icons.edit_outlined, s.chatEdit),
      ],
    );
    if (what == null || !mounted) return;
    if (ChatItem.reactionChoices.contains(what)) {
      try {
        await talk.setReaction(
          item,
          item.reaction?.emoji == what ? null : what,
        );
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(SnackBar(content: Text(s.chatReactionFailed)));
        }
      }
      return;
    }
    if (what == 'reply') {
      _replyTo(item, excerpt);
      return;
    }
    if (what == 'copy') {
      await _copy(item.text);
      return;
    }
    if (_savingEdit) return;
    if (opening) {
      final chat = _chat;
      if (chat != null && _held(chat)) _editHeld(chat);
      return;
    }
    setState(() {
      _editing = item;
      _queuedEdit = held;
    });
    _input.value = TextEditingValue(
      text: item.text,
      selection: TextSelection.collapsed(offset: item.text.length),
    );
    _inputFocus.requestFocus();
  }

  /// The field as it was before the edit.
  void _stopEditing() {
    if (_editing == null) return;
    setState(() => _editing = null);
    _restoreDraft();
  }

  void _expandComposer() {
    setState(
      () => _compactComposerHeight = _composerKey.currentContext!.size!.height,
    );
    _expansion.animateTo(1, curve: Curves.easeOutCubic);
    _inputFocus.requestFocus();
  }

  void _collapseComposer() {
    if (_expansion.isForwardOrCompleted) {
      _expansion.animateBack(0, curve: Curves.easeOutCubic);
    }
  }

  void _closeComposerAfterSend() {
    if (_compactComposerHeight == null ||
        _input.text.isNotEmpty ||
        _files.isNotEmpty) {
      return;
    }
    _inputFocus.unfocus();
    // Let the message lift straight from the expanded field into the transcript.
    _expansion.value = 0;
  }

  /// Photos and files to go with the next message, copies on this device.
  late final ValueNotifier<List<Attachment>> _attachmentDraft;
  List<Attachment> get _files => _attachmentDraft.value;

  /// Whether the chat's worker takes files: one not reinstalled since
  /// would say the words and leave the files on the server.
  bool get _canAttach => _kindOf(_chat)?.files ?? false;

  /// Whether the chat's worker clears its context when asked.
  bool get _canClear => _kindOf(_chat)?.clears ?? false;

  /// Whether the chat's worker compacts its context when asked.
  bool get _canCompact => _kindOf(_chat)?.compacts ?? false;

  /// Whether the chat's computer begins subchats, with any of its agents.
  bool get _canSubchat => _agents.canStartSubchat(_chat);

  AgentKind? _kindOf(Chat? chat) => chat == null
      ? null
      : _agents
            .worker(chat.workerId)
            ?.agents
            .where((a) => a.id == chat.agent)
            .firstOrNull;

  /// Not begun yet, with a first message to edit: shown as said, with the
  /// field under it for more, said after it once the chat begins.
  bool _held(Chat? chat) =>
      chat != null &&
      chat.canEditFirstMessage &&
      _kindOf(chat)?.prompt != 'none';

  /// Taken by its worker, which says its first message back only once
  /// its folder is made and its program started: seconds.
  bool _beginning(Chat? chat) =>
      chat != null &&
      chat.state == ChatState.running &&
      chat.session == null &&
      chat.talks &&
      chat.inChat &&
      _kindOf(chat)?.prompt != 'none';

  /// A held chat's first message in its feed, as it is now: shown again
  /// after each edit of it, and on its way while its chat begins, until
  /// its worker says it back.
  void _showOpening() {
    final chat = _chat;
    final talk = _talk;
    if (talk == null || chat == null) return;
    if (!_held(chat) && !_beginning(chat)) return;
    final said = chat.firstMessageText.trim();
    // A task's chat given no words of its own is told its task.
    final text = said.isNotEmpty ? said : chat.prompt.trim();
    _agents.firstFiles(chat.id).then((files) {
      if (!mounted || _talk != talk || _chat != chat) return;
      final shown = [for (final f in files) f.cast<String, Object?>()];
      if (_held(_chat)) {
        talk.opening(text, files: shown, at: chat.createdAt);
      } else if (_beginning(_chat)) {
        unawaited(talk.openingOnItsWay(text, files: shown, at: chat.createdAt));
      }
    }, onError: (Object _) {});
  }

  _ChatRequest? _request;
  bool _requestQueued = false;
  Future<bool>? _startWrite;
  String? _restartKey;
  Timer? _requestFeedback;

  bool get _startingChat =>
      _request?.startsChat == true ||
      _chat?.state == ChatState.asked ||
      _beginning(_chat);

  bool _canRequest(_ChatRequest request) {
    final chat = _chat;
    if (chat == null) return false;
    return switch (request) {
      _ChatRequest.start => chat.state == ChatState.waiting,
      _ChatRequest.restart => !chat.live && chat.state != ChatState.asked,
      _ChatRequest.interrupt =>
        _turnActive(_talk?.state.value ?? chat.state.name) ||
            _agents.sendStatus(chat) != null,
      _ChatRequest.stop => chat.live || _startingChat,
    };
  }

  void _clearRequest() {
    _requestFeedback?.cancel();
    setState(() {
      _request = null;
      _requestQueued = false;
      _startWrite = null;
      _restartKey = null;
    });
  }

  void _requestProgress() {
    if (_requestQueued && !_canRequest(_request!)) _clearRequest();
  }

  // A reopened chat joins the same write so Stop can still target it.
  void _joinStart() {
    if (_request != null) return;
    final write = _agents.pendingStart(widget.chat);
    if (write == null) return;
    setState(() {
      _restartKey = _agents.pendingRestartKey(widget.chat);
      _request = _restartKey == null
          ? _ChatRequest.start
          : _ChatRequest.restart;
    });
    unawaited(_watchStart(write));
  }

  Future<void> _watchStart(Future<bool> write) async {
    final request = _request!;
    _startWrite = write;
    bool queued;
    try {
      queued = await write;
    } catch (_) {
      queued = false;
    }
    if (!mounted || _request != request || _startWrite != write) {
      return;
    }
    if (queued && request == _ChatRequest.restart && _canRequest(request)) {
      setState(() => _requestQueued = true);
      _requestFeedback = Timer(const Duration(seconds: 10), _clearRequest);
      return;
    }
    if (!queued && _canRequest(request)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of(context).chatStartRequestFailed)),
      );
    }
    _clearRequest();
  }

  Future<void> _requestChat(_ChatRequest request) async {
    if (_deleting && request == _ChatRequest.start) return;
    if (request.startsChat && !_agents.canLaunch(widget.chat)) return;
    final stopStarting = request == _ChatRequest.stop && _startingChat;
    final previous = _request;
    if ((previous != null && !(stopStarting && previous.startsChat)) ||
        !_canRequest(request)) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final s = S.of(context);
    _requestFeedback?.cancel();
    setState(() {
      _request = request;
      _requestQueued = false;
    });
    HapticFeedback.selectionClick();
    var queued = true;
    var stoppedBeforeClaim = false;
    try {
      switch (request) {
        case _ChatRequest.start:
          return _watchStart(_agents.startNow(widget.chat));
        case _ChatRequest.restart:
          final key = _restartKey = newUuid();
          await (_startWrite = _agents
              .again(widget.chat, key: key)
              .then((_) => true));
        case _ChatRequest.interrupt:
          await _agents.interrupt(widget.chat);
        case _ChatRequest.stop:
          if (stopStarting) {
            stoppedBeforeClaim = !await _agents.stopStarting(
              widget.chat,
              startWrite: _startWrite,
              restartKey: _restartKey,
            );
          } else {
            await _agents.stop(widget.chat);
          }
      }
    } catch (_) {
      queued = false;
    }
    if (!mounted || _request != request) return;
    final canRetry = _canRequest(request);
    if (queued && !request.startsChat && !stoppedBeforeClaim) {
      messenger.showSnackBar(SnackBar(content: Text(s.chatStopRequested)));
    } else if (!queued) {
      final failed = request.startsChat
          ? s.chatStartRequestFailed
          : s.chatStopRequestFailed;
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    }
    if (queued &&
        !stoppedBeforeClaim &&
        (canRetry || previous == _ChatRequest.restart)) {
      setState(() => _requestQueued = true);
      // A worker can take a request without reporting a new state. Let
      // the user retry if the state still hasn't changed after ten seconds.
      _requestFeedback = Timer(const Duration(seconds: 10), _clearRequest);
    } else {
      _clearRequest();
    }
  }

  Future<void> _attach() async {
    final fits = await _pickForChat(context);
    if (!mounted) return fits.forEach(Attachments.instance.discardChatCopy);
    _appendFiles(fits);
  }

  Future<bool> _pasteImage() async {
    final attachments = Attachments.instance;
    final picked = await attachments.pasteChatImage();
    if (picked == null) return false;
    if (!mounted ||
        !_inputFocus.hasFocus ||
        !_canAttach ||
        _savingEdit ||
        _editing != null) {
      picked.attached.forEach(attachments.discardChatCopy);
      return true;
    }
    _appendFiles(_chatFiles(context, picked));
    return true;
  }

  void _appendFiles(List<Attachment> fits) {
    if (fits.isEmpty) return;
    _attachmentDraft.value = [..._files, ...fits];
  }

  void _unattach(Attachment a) {
    _attachmentDraft.value = [..._files]..remove(a);
    Attachments.instance.discardChatCopy(a);
  }

  /// Messages left for later and not yet said, soonest first.
  List<LaterLine> _later = const [];
  Timer? _laterCheck;
  bool _laterLoaded = false;
  int _laterRevision = 0;

  /// Whether the chat's worker says messages left for later: one not
  /// reinstalled since would leave them unsaid.
  bool get _canLater => _kindOf(_chat)?.later ?? false;

  /// Read again a little after the next is due, when its worker has said
  /// it — and every so often after, while one due is still waiting (its
  /// worker away, or the chat not running).
  Future<void> _readLater() async {
    _laterCheck?.cancel();
    final revision = ++_laterRevision;
    try {
      final later = await _agents.laterOf(widget.chat);
      if (!mounted || revision != _laterRevision) return;
      _laterLoaded = true;
      if (later.isNotEmpty || _later.isNotEmpty) setState(() => _later = later);
    } catch (_) {
      // Signed out, or offline: what is shown stays.
    }
    if (!mounted || revision != _laterRevision) return;
    if (_later.isEmpty) return;
    final wait = _later.first.at.difference(DateTime.now());
    _laterCheck = Timer(
      wait.isNegative
          ? const Duration(seconds: 15)
          : wait + const Duration(seconds: 3),
      _readLater,
    );
  }

  /// What is written, left to be said later: when is asked first.
  Future<void> _sendLater() async {
    final draft = _input.text;
    final text = draft.trim();
    if (text.isEmpty) return;
    final quote = _chat?.inChat == true ? _replyDraft.value : null;
    final at = await _whenLater();
    if (at == null || !mounted) return;
    if (_input.text == draft &&
        (_chat?.inChat != true || _replyDraft.value == quote)) {
      if (quote != null) _replyDraft.value = null;
      _input.clear();
    }
    if (await _saveLater(text, quote, at)) {
      if (mounted) _closeComposerAfterSend();
    } else {
      _restoreFailedLine(draft, quote, at: at);
    }
  }

  Future<bool> _saveLater(String text, ChatQuote? quote, DateTime at) async {
    try {
      final line = await _agents.later(
        widget.chat,
        _withQuote(text, quote),
        at,
        replyTo: quote?.target,
      );
      if (mounted) {
        setState(
          () =>
              _later = [..._later, line]..sort((a, b) => a.at.compareTo(b.at)),
        );
        unawaited(_readLater());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<DateTime?> _whenLater() async {
    final s = S.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = DateTime.now();
    final morning = DateTime(now.year, now.month, now.day + 1, 9);
    final minutes = await choose<int>(
      context,
      title: s.chatLater,
      selected: null,
      options: [
        Option(30, s.chatLater30, icon: Icons.schedule_rounded),
        Option(60, s.chatLater60, icon: Icons.schedule_rounded),
        Option(180, s.chatLater180, icon: Icons.schedule_rounded),
        Option(
          -1,
          s.chatLaterTomorrow(Dates.time(morning, h24: h24)),
          icon: Icons.wb_twilight_rounded,
        ),
        Option(-2, s.chatLaterPick, icon: Icons.event_rounded),
      ],
    );
    if (minutes == null || !mounted) return null;
    if (minutes == -1) return morning;
    if (minutes > 0) return DateTime.now().add(Duration(minutes: minutes));
    final day = await showAppDatePicker(
      context: context,
      initial: now,
      firstDate: DateTime(now.year, now.month, now.day),
    );
    if (day == null || !mounted) return null;
    final soon = now.add(const Duration(hours: 1));
    final time = await showAppTimePicker(
      context: context,
      initial: TimeOfDay(hour: soon.hour, minute: 0),
    );
    if (time == null) return null;
    // A time already past is said at once.
    return DateTime(day.year, day.month, day.day, time.hour, time.minute);
  }

  bool _savingCarryOn = false;

  /// Schedule or cancel the retry shown on the latest usage-limit card.
  /// A command Claude's auto mode refused, allowed in every Claude chat
  /// from now on as the user words the rule; this one is started again
  /// with it and told to try again.
  Future<void> _allow(ChatItem item, TalkFeed feed) async {
    final line = '${item.body['line'] ?? ''}';
    final rule = await showAllowSheet(
      context,
      rule: allowRuleOf('${item.body['name']}', line),
      refused: line,
    );
    if (rule == null) return;
    try {
      await _agents.allow(rule, chat: widget.chat, over: feed);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _carry(ChatItem item) async {
    if (_savingCarryOn) return;
    setState(() => _savingCarryOn = true);
    try {
      if (!_laterLoaded) {
        await _readLater();
        if (!mounted) return;
        if (!_laterLoaded) {
          throw StateError('Could not read scheduled messages');
        }
      }
      final left = _later.where((line) => line.carriesOn).toList();
      if (left.isNotEmpty) {
        for (final line in left) {
          await _agents.takeBack(line);
          if (!mounted) return;
          setState(
            () => _later = _later.where((l) => l.id != line.id).toList(),
          );
        }
      } else {
        final resets = item.body['resets'];
        final at = CarryOn.at(
          resets is num
              ? DateTime.fromMillisecondsSinceEpoch(resets.round())
              : null,
          DateTime.now(),
        );
        final line = await _agents.later(
          widget.chat,
          CarryOn.words,
          at,
          carryOn: true,
        );
        if (!mounted) return;
        setState(
          () =>
              _later = [..._later.where((l) => l.id != line.id), line]
                ..sort((a, b) => a.at.compareTo(b.at)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(S.of(context).chatCarryOnFailed)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _savingCarryOn = false);
        unawaited(_readLater());
      }
    }
  }

  /// A message left for later, tapped: said now, written again, or put
  /// away. Unless its worker has said it meanwhile.
  Future<void> _laterTapped(LaterLine line) async {
    final s = S.of(context);
    final what = await choose<String>(
      context,
      title: line.text.split('\n').first,
      selected: null,
      options: [
        Option('now', s.chatSendNow, icon: Icons.arrow_upward_rounded),
        Option('edit', s.chatLaterEdit, icon: Icons.edit_outlined),
        Option('delete', s.delete, icon: Icons.delete_outline_rounded),
      ],
    );
    if (what == null || !mounted) return;
    await _takeBack(line, then: what);
  }

  Future<void> _takeBack(LaterLine line, {String then = 'delete'}) async {
    setState(() => _later = [..._later]..remove(line));
    bool back;
    try {
      back = await _agents.takeBack(line);
    } catch (_) {
      unawaited(_readLater());
      return;
    }
    if (!back || !mounted) return;
    switch (then) {
      case 'now':
        final chat = _chat;
        unawaited(
          _agents.line(
            widget.chat,
            line.text,
            replyTo: line.replyTo,
            over: chat != null && chat.inChat ? _talk : null,
          ),
        );
      case 'edit':
        final was = _input.text.trim();
        _input.text = was.isEmpty ? line.text : '$was\n${line.text}';
        _inputFocus.requestFocus();
    }
  }

  Future<void> _toTerminal() async {
    final s = S.of(context);
    if (_chat?.state == ChatState.running) {
      final ok = await showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(s.chatMoveStops),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.chatToTerminal),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _asChat = false);
    await _agents.move(widget.chat, toChat: false);
  }

  Future<void> _toChat() async {
    setState(() => _asChat = true);
    await _agents.move(widget.chat, toChat: true);
  }

  void _shellInput({required bool draft}) {
    // The shell can end while the menu is open.
    if (_chat?.live != true) return;
    setState(() => _draftingCommand = draft);
    (draft ? _inputFocus : _termFocus).requestFocus();
  }

  void _plainLineOnly() {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(S.of(context).shellPlainLine)));
  }

  // Hardware keys in the field edit the draft until Tab hands it over.
  // With the field empty the cursor and Backspace belong to the prompt.
  KeyEventResult _shellKey(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = switch (event.logicalKey) {
      LogicalKeyboardKey.tab => TerminalKey.tab,
      LogicalKeyboardKey.arrowLeft => TerminalKey.arrowLeft,
      LogicalKeyboardKey.arrowRight => TerminalKey.arrowRight,
      LogicalKeyboardKey.arrowUp => TerminalKey.arrowUp,
      LogicalKeyboardKey.arrowDown => TerminalKey.arrowDown,
      LogicalKeyboardKey.backspace => TerminalKey.backspace,
      _ => null,
    };
    if (key == null ||
        key != TerminalKey.tab &&
            (_input.text.isNotEmpty || keyboard.isShiftPressed)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyUpEvent) _key(key, shift: keyboard.isShiftPressed);
    return KeyEventResult.handled;
  }

  void _key(TerminalKey key, {bool shift = false, bool ctrl = false}) {
    HapticFeedback.selectionClick();
    if (_chat?.agent == 'shell' &&
        _draftingCommand &&
        _input.text.isNotEmpty &&
        (key == TerminalKey.tab ||
            key == TerminalKey.arrowLeft ||
            key == TerminalKey.arrowRight ||
            key == TerminalKey.arrowUp ||
            key == TerminalKey.arrowDown)) {
      final text = _input.text;
      // Raw control characters could submit a pasted command before Enter.
      if (_files.isNotEmpty || !ShellTerminal.plain(text)) {
        _plainLineOnly();
        return;
      }
      final sequence = _terminal.inputHandler?.call(
        TerminalKeyboardEvent(
          key: key,
          shift: shift,
          ctrl: ctrl,
          alt: false,
          state: _terminal,
          altBuffer: _terminal.isUsingAltBuffer,
          platform: _terminal.platform,
        ),
      );
      if (sequence == null) return;
      // One write, so completion cannot race the prefix or lose its spaces.
      _input.clear();
      unawaited(
        _sendTerminal(
          () => _agents.keys(widget.chat, text + sequence),
          draft: text,
        ),
      );
      return;
    }
    _terminal.keyInput(key, shift: shift, ctrl: ctrl);
  }

  Future<void> _setFont(double size) async {
    setState(() => _font = size.clamp(7, 24));
    await TerminalFont.write(_font);
  }

  void _backSwipeMoved(DragUpdateDetails details) {
    final start = _backSwipeStart;
    if (start == null) return;
    final travel = details.globalPosition - start;
    // The drag recognizer reports the movement it waited to claim as well.
    // Leave that slop out of the slide so the chat moves smoothly from rest.
    final slop = computeHitSlop(
      details.kind ?? PointerDeviceKind.touch,
      MediaQuery.maybeGestureSettingsOf(context),
    );
    final distance = travel.dx - slop;
    if (_selected.isEmpty &&
        _backSwipeRoute == null &&
        distance > 0 &&
        travel.dx > travel.dy.abs() &&
        !MediaQuery.disableAnimationsOf(context)) {
      final route = ModalRoute.of(context);
      if (route is AgentChatRoute && route.startSwipe()) {
        _backSwipeRoute = route;
      }
    }
    _backSwipeRoute?.updateSwipe(distance / context.size!.width);
  }

  void _finishBackSwipe({bool commit = false}) {
    final route = _backSwipeRoute;
    _backSwipeRoute = null;
    _backSwipeStart = null;
    if (route != null) {
      route.endSwipe(commit: commit);
    } else if (commit && ModalRoute.isCurrentOf(context) == true) {
      final nav = Navigator.of(context);
      if (!nav.userGestureInProgress) unawaited(nav.maybePop());
    }
  }

  void _backSwipeEnded(DragEndDetails details) {
    final start = _backSwipeStart;
    if (start == null) return;
    final travel = details.globalPosition - start;
    // A flick can run out of room before reaching the drag's full distance.
    final flick = travel.dx >= 20 && (details.primaryVelocity ?? 0) >= 400;
    _finishBackSwipe(
      commit: travel.dx > travel.dy.abs() && (travel.dx >= 64 || flick),
    );
  }

  Widget _withBackSwipe(Widget child) => Listener(
    // Flutter also ends an accepted drag when its pointer is cancelled.
    onPointerCancel: (_) => _finishBackSwipe(),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      },
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) =>
          _backSwipeStart = details.globalPosition,
      onHorizontalDragUpdate: _backSwipeMoved,
      onHorizontalDragEnd: _backSwipeEnded,
      child: child,
    ),
  );

  void _editHeld(Chat chat) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => _HeldTaskScreen(chat: chat.id)),
  );

  Future<void> _settings(BuildContext anchor) async {
    final profile = ChatProfileScreen(chat: widget.chat, feed: _talk);
    if (!onDesktop) {
      _openFromIsland(Navigator.of(context), anchor, profile);
      return;
    }
    // A subchat belongs on the conversation stack, outside the dialog.
    final action = await showChatDialog<_ProfileAction>(context, profile);
    if (!mounted || action == null) return;
    if (action.create) {
      _openSubchat(context, action.id);
    } else {
      await openChat(context, action.id);
    }
  }

  Future<void> _rename() async {
    final chat = _chat;
    if (chat == null) return;
    final s = S.of(context);
    var title = chat.title;
    final saved = await showAppDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.chatRename),
        scrollable: true,
        content: FieldSurface(
          child: TextFormField(
            initialValue: chat.title,
            autofocus: true,
            decoration: InputDecoration(
              labelText: s.chatTitle,
              hintText: chat.automaticTitle,
            ),
            textInputAction: TextInputAction.done,
            onChanged: (value) => title = value,
            onFieldSubmitted: (value) => Navigator.pop(ctx, value.trim()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, title.trim()),
            child: Text(s.save),
          ),
        ],
      ),
    );
    if (!mounted || saved == null || saved == chat.title.trim()) return;
    try {
      await _agents.change(chat.id, {'title': saved});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _delete() async {
    final ok = await confirmChatDeletion(context, count: 1);
    if (ok != true || !mounted) return;
    unawaited(deleteConfirmedChats(context, [widget.chat]));
    Navigator.of(context).pop();
  }

  /// The text size at which [cols] columns fill [width], no bigger than
  /// the chosen one. A monospace cell is about 0.6 of its size wide.
  double _fitted(double width, int cols) =>
      (width / (cols * 0.6)).clamp(5.0, _font);

  /// Made again only for another palette: xterm tells themes apart by
  /// identity, and a new one throws away every letter it has laid out —
  /// on every rebuild, which the keyboard's slide makes each frame.
  TerminalTheme _theme(AppPalette p) {
    if (!identical(p, _themedFor)) {
      _themedFor = p;
      _themed = _themeOf(p);
    }
    return _themed!;
  }

  AppPalette? _themedFor;
  TerminalTheme? _themed;

  static TerminalTheme _themeOf(AppPalette p) => TerminalTheme(
    cursor: p.text.withValues(alpha: 0.75),
    selection: p.muted.withValues(alpha: 0.4),
    foreground: p.text,
    background: p.bg,
    black: const Color(0xFF000000),
    red: const Color(0xFFE06C6C),
    green: const Color(0xFF7CC67C),
    yellow: const Color(0xFFE0C068),
    blue: const Color(0xFF6C9BE0),
    magenta: const Color(0xFFC08CE0),
    cyan: const Color(0xFF68C0D0),
    white: const Color(0xFFD8D8D8),
    brightBlack: const Color(0xFF6E6E70),
    brightRed: const Color(0xFFF08080),
    brightGreen: const Color(0xFF98DC98),
    brightYellow: const Color(0xFFF0D890),
    brightBlue: const Color(0xFF90B8F0),
    brightMagenta: const Color(0xFFD8A8F0),
    brightCyan: const Color(0xFF90D8E8),
    brightWhite: const Color(0xFFFFFFFF),
    searchHitBackground: const Color(0xFFFFFF2B),
    searchHitBackgroundCurrent: const Color(0xFF31FF26),
    searchHitForeground: const Color(0xFF000000),
  );

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = _chat;
    final live = chat?.live ?? false;
    final talks = chat != null && chat.talks;
    final asChat = talks && (_asChat ?? chat.inChat);
    final talk = _talk;
    final flush =
        Desk.wideOf(context) &&
        Navigator.of(context) != Navigator.of(context, rootNavigator: true);
    final statusChanges = Listenable.merge([_agents.sendChanges, talk?.state]);
    final waits = chat?.state == ChatState.waiting;
    final starting = _startingChat;
    final stopping = _request?.startsChat == false;
    final away = chat == null ? null : _agents.away(chat);
    final checkingWorker = chat != null && _agents.checkingWorker(chat);
    final later = _later.where((line) => !line.carriesOn).toList();
    // As [_held], written out so that it says [chat] is there.
    final canEditFirst =
        chat != null &&
        chat.canEditFirstMessage &&
        _kindOf(chat)?.prompt != 'none';
    // Not begun, and spoken to in messages: its first message stands as
    // said, with the field under it for more.
    final heldTalk = canEditFirst && talk != null;
    final loading = _agents.signedIn && (_readingChat || !_agents.loaded);
    final talking = (asChat || heldTalk) && talk != null;
    final terminal =
        chat != null && !canEditFirst && !asChat && !(talks && chat.inChat);
    final shell = terminal && live && chat.agent == 'shell';
    final direct = shell && !_draftingCommand;
    // Let messages and terminal output pass behind the floating controls.
    // Standalone notices and attachment previews need their own space.
    final composerFloats =
        !flush &&
        (heldTalk || live && (terminal || asChat && chat.inChat)) &&
        later.isEmpty &&
        away == null &&
        (direct || _files.isEmpty) &&
        _editing == null;
    final gestureInset = MediaQuery.viewPaddingOf(context).bottom;
    final again =
        chat != null &&
            !live &&
            (starting || stopping || _agents.canLaunch(widget.chat))
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton.tonal(
                onPressed: stopping
                    ? null
                    : starting
                    ? () => _requestChat(_ChatRequest.stop)
                    : () => _requestChat(
                        waits ? _ChatRequest.start : _ChatRequest.restart,
                      ),
                child: Text(
                  stopping
                      ? s.chatStopping
                      : starting
                      ? s.chatStop
                      : (waits ? s.chatStartNow : s.chatAgain),
                ),
              ),
            ),
          )
        : null;
    final canCompose =
        heldTalk ||
        asChat &&
            chat.inChat &&
            talk != null &&
            (live ||
                starting ||
                stopping ||
                _agents.canStartAgain(widget.chat)) ||
        live && !(talks && chat.inChat);
    final expanded = canCompose && _compactComposerHeight != null;
    final canReply = canCompose && !_savingEdit;
    Widget composer() => ListenableBuilder(
      listenable: statusChanges,
      builder: (context, _) {
        final state = asChat && talk != null
            ? talk.state.value ?? chat.state.name
            : null;
        final send = chat != null && !_turnActive(state)
            ? _agents.sendStatus(chat)
            : null;
        return ChatComposer(
          key: _composerKey,
          inputKey: _inputKey,
          controller: _input,
          focus: _inputFocus,
          undo: _undoInput,
          contextBar: asChat || heldTalk
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _failedReplyBar(s, flush: flush),
                    if (_editing case final item?)
                      ChatMessageContextBar(
                        text: item.text,
                        label: s.chatEditing,
                        icon: Icons.edit_outlined,
                        flush: flush,
                        onCancel: _savingEdit ? null : _stopEditing,
                      )
                    else
                      ValueListenableBuilder(
                        valueListenable: _replyDraft,
                        builder: (context, quote, _) => quote == null
                            ? const SizedBox.shrink()
                            : ChatMessageContextBar(
                                text: quote.text,
                                onJump: () => _transcript.currentState
                                    ?.jumpToReply(quote.target),
                                label: s.chatReply,
                                icon: Icons.reply_rounded,
                                iconColour: replyIconColourOf(context),
                                flush: flush,
                                onCancel: () => _replyDraft.value = null,
                              ),
                      ),
                  ],
                )
              : null,
          richText: asChat || heldTalk,
          onShellKey: shell ? _shellKey : null,
          flush: flush,
          floating: composerFloats,
          expansion: expanded
              ? (progress: _expansion, height: _compactComposerHeight!)
              : null,
          onExpand: _expandComposer,
          onCollapse: expanded ? _collapseComposer : null,
          onSend: _send,
          editing: _editing != null,
          // Its files could not be put back to edit it. Nothing is said
          // later to a chat not begun.
          onLater:
              live &&
                  _canLater &&
                  _files.isEmpty &&
                  _editing == null &&
                  !heldTalk
              ? _sendLater
              : null,
          onStart: _request == null && !live && _agents.canLaunch(widget.chat)
              ? () => _requestChat(
                  waits ? _ChatRequest.start : _ChatRequest.restart,
                )
              : null,
          status: stopping
              ? s.chatStopping
              : starting
              ? s.chatStartRequested
              : send != null || _turnActive(state)
              ? s.chatRunning
              : null,
          stopping: stopping,
          starting: starting && !stopping,
          // A pending opening can be stopped even when its worker is away.
          onStop: starting
              ? () => _requestChat(_ChatRequest.stop)
              : away == null && (send != null || _turnActive(state))
              ? () => _requestChat(_ChatRequest.interrupt)
              : null,
          stopLabel: starting ? s.chatStop : null,
          onAttach: _canAttach && _editing == null ? _attach : null,
          onPasteImage: _canAttach && _editing == null ? _pasteImage : null,
          attachmentImage: onDesktop ? _attachmentImage : null,
          files: _editing == null ? _files : const [],
          sending: _savingEdit,
          onUnattach: _unattach,
        );
      },
    );

    Widget compactComposer({bool keys = false}) {
      Widget field() =>
          expanded ? SizedBox(height: _compactComposerHeight) : composer();
      final input = keys
          ? BackdropGroup(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TerminalKeys(
                    // Keep the way back to the prompt visible after Symbols.
                    key: ValueKey(direct),
                    onKey: _key,
                    floating: composerFloats,
                    shell: shell
                        ? (
                            draft: direct ? null : _input,
                            type: _terminal.textInput,
                            onPrompt: () => _shellInput(draft: false),
                          )
                        : null,
                  ),
                  if (!direct) field(),
                ],
              ),
            )
          : field();
      if (!composerFloats || expanded) return input;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: -BarRoom.above,
            bottom: -gestureInset,
            child: const EdgeFade(surface: Surface.messageBar),
          ),
          input,
        ],
      );
    }

    final selecting = chat != null && _selected.isNotEmpty;
    final runningTool =
        selecting && _selectedMessages.any((m) => m.run?.running == true);
    final taskDetails =
        heldTalk &&
        (chat.taskUuid != null || chat.preface != null) &&
        (chat.preface?.trim().isEmpty ?? true) &&
        _selected.contains('u${Wire.openingKey}');
    // In split view leave the scaffold's Screens texture visible behind
    // both bars, just as it is behind the chat list.
    final header = Column(
      key: flush ? const Key('split-chat-header') : null,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: flush
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        ListenableBuilder(
          listenable: statusChanges,
          builder: (context, _) => _Head(
            chat: chat,
            heard: ChatState.values
                .where((state) => state.name == talk?.state.value)
                .firstOrNull,
            status: stopping
                ? s.chatStopping
                : (starting ? s.chatStartRequested : null),
            flush: flush,
            showBack: !flush || !widget.paneRoot,
            onSettings: _settings,
            onActions: (button) =>
                _actions(button, talks, asChat, direct: direct, flush: flush),
            selection: selecting
                ? (
                    count: _selected.length,
                    onCancel: _clearSelection,
                    onCopy: _deleting
                        ? null
                        : () {
                            final text = _selectionText(
                              _selectedMessages,
                              messageText,
                            );
                            _clearSelection();
                            _copy(text);
                          },
                    onReply: !canReply || _deleting
                        ? null
                        : () {
                            final messages = _selectedMessages;
                            if (messages.isEmpty) return;
                            final quote = _selectionText(
                              messages,
                              replyExcerpt,
                            );
                            _clearSelection();
                            _replyTo(messages.first.item, quote);
                          },
                    onDelete: _deleting || taskDetails || runningTool
                        ? null
                        : _deleteMessages,
                  )
                : null,
          ),
        ),
        // On either side, and once it has stopped: what a chat spent
        // is still worth reading in its terminal, or after it ended.
        if (chat != null) _usage(chat, talk, flush: flush),
      ],
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: flush
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        if (flush) header else ChatHeaderGlass(child: header),
        if (chat != null && !flush)
          ChatFamilyStrip(
            parent: _agents.chat(chat.parentId ?? ''),
            children: Chat.listOrder(_agents.childrenOf(chat.id)),
            onOpen: (id) => openChat(context, id),
            onSubchat: _canSubchat
                ? (anchor) => _openSubchat(context, widget.chat, island: anchor)
                : null,
          ),
        if (chat?.taskUuid case final task?) ChatTaskBar(uuid: task),
      ],
    );
    final footer = <Widget>[
      // Carrying on after the limit is the switch on its card, not
      // a message of the user's left for later.
      if (later.isNotEmpty)
        LaterList(
          lines: later,
          onTap: _laterTapped,
          onDelete: _takeBack,
          flush: flush,
        ),
      if (away != null) _Away(worker: away),
      // Started from the field's own button.
      if (heldTalk)
        compactComposer()
      // A tap on the card above edits it until the worker claims it.
      else if (canEditFirst) ...[
        if (waits && _agents.canLaunch(widget.chat) || starting)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Center(
              child: FilledButton.icon(
                onPressed: stopping
                    ? null
                    : () => _requestChat(
                        starting ? _ChatRequest.stop : _ChatRequest.start,
                      ),
                style: FilledButton.styleFrom(
                  shape: const StadiumBorder(),
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.fromLTRB(18, 0, 24, 0),
                ),
                icon: Icon(
                  starting || stopping
                      ? Icons.stop_rounded
                      : Icons.play_arrow_rounded,
                  size: 22,
                ),
                label: Text(
                  stopping
                      ? s.chatStopping
                      : (starting ? s.chatStop : s.chatStartNow),
                ),
              ),
            ),
          ),
      ] else if (asChat) ...[
        if (!chat.inChat)
          _MoveBar(
            text: s.chatInTerminalNow,
            action: s.chatToChat,
            onTap: _toChat,
          )
        else if (canCompose)
          compactComposer()
        else
          ?again,
      ] else if (!(talks && chat.inChat)) ...[
        if (canCompose) compactComposer(keys: true) else ?again,
      ],
    ];

    final body = SafeArea(
      top: false,
      // The gesture bar's strip stays reserved under the keys, as it
      // does in the shell; `KeyboardGap` takes the lift from there.
      maintainBottomViewPadding: true,
      child: _ComposerLayout(
        expanded: expanded ? composer() : null,
        expansion: _expansion,
        onCollapse: _collapseComposer,
        builder: (context, layout) => Column(
          children: [
            // Both views scroll under the islands and keep them clear at rest.
            Expanded(
              child: TalkOverlap.behind(
                height: composerFloats ? layout.maxHeight + gestureInset : null,
                child: GlassTop(
                  underlay: !flush && (talking || terminal)
                      ? const EdgeFade(
                          surface: Surface.chatIslands,
                          atTop: true,
                        )
                      : null,
                  // The family pills and header share the first backdrop.
                  below: flush ? controls : BackdropGroup(child: controls),
                  body: Builder(
                    builder: (context) {
                      final room = HeadRoom.of(context);
                      final transcript = Padding(
                        padding: EdgeInsets.only(
                          top: talking || terminal ? 0 : room,
                        ),
                        child: chat == null
                            ? loading
                                  ? const Center(
                                      child: CircularProgressIndicator(),
                                    )
                                  : _Elsewhere(
                                      icon: Icons.chat_bubble_outline_rounded,
                                      text: _agents.signedIn
                                          ? s.chatUnavailable
                                          : s.agentsSignInHint,
                                      action: _agents.signedIn
                                          ? s.chatRetryLoad
                                          : null,
                                      onTap: _readChat,
                                    )
                            // Not begun, and no feed to show it in: the task it was
                            // made as.
                            : canEditFirst && talk == null
                            ? _HeldTask(
                                chat: chat,
                                onEdit: () => _editHeld(chat),
                              )
                            : talking
                            ? ValueListenableBuilder(
                                valueListenable: talk.state,
                                builder: (context, heard, _) => TalkView(
                                  key: _transcript,
                                  feed: talk,
                                  message: widget.message,
                                  sentFrom: _sentFrom,
                                  wrapScroll: _withBackSwipe,
                                  selected: _selected,
                                  onToggle: _toggleMessage,
                                  selectQueued: heldTalk,
                                  padding: EdgeInsets.only(top: room),
                                  unread: _agents.unread,
                                  marks: [
                                    for (final sub in _agents.childrenOf(
                                      chat.id,
                                    ))
                                      if (sub.createdAt case final at?)
                                        (
                                          id: sub.id,
                                          at: at,
                                          line: ChatBegunLine(
                                            chat: sub,
                                            onOpen: () =>
                                                openChat(context, sub.id),
                                          ),
                                        ),
                                  ],
                                  // Nobody is working on a computer that is away.
                                  working:
                                      away == null &&
                                      !checkingWorker &&
                                      chat.inChat &&
                                      (heard ?? chat.state.name) == 'running',
                                  onAnswer: (item, choice, answers) =>
                                      _agents.answer(
                                        widget.chat,
                                        item,
                                        choice,
                                        answers: answers,
                                      ),
                                  carryOnAt: _later
                                      .where((line) => line.carriesOn)
                                      .firstOrNull
                                      ?.at,
                                  savingCarryOn: _savingCarryOn,
                                  onCarry: chat.inChat && live && _canLater
                                      ? _carry
                                      : null,
                                  onAllow: chat.agent == 'claude' && live
                                      ? (item) => _allow(item, talk)
                                      : null,
                                  // The chat's own: the account's, newer, would
                                  // no longer show the limit spent once it resets.
                                  usage: talk.usage.value ?? chat.usage,
                                  replyAction: canReply
                                      ? (item, run) {
                                          if (run != null) {
                                            return () => _replyTo(
                                              item,
                                              ToolSummary(s, run).text,
                                            );
                                          }
                                          if (heldTalk &&
                                              item.id ==
                                                  'u${Wire.openingKey}') {
                                            return null;
                                          }
                                          final excerpt = replyExcerpt(item);
                                          return excerpt.isEmpty
                                              ? null
                                              : () => _replyTo(item, excerpt);
                                        }
                                      : null,
                                  onMessage: (item, tap) => _messageTapped(
                                    item,
                                    tap,
                                    talk: talk,
                                    held: heldTalk,
                                    canReply: canReply,
                                    canEdit:
                                        canCompose &&
                                        !_savingEdit &&
                                        (!heldTalk || TalkFeed.pending(item)),
                                  ),
                                ),
                              )
                            : talks && chat.inChat
                            ? _Elsewhere(
                                text: s.chatInChatNow(_agentName(chat)),
                                action: live ? s.chatToTerminal : null,
                                onTap: _toTerminal,
                              )
                            : asChat
                            ? const SizedBox.shrink()
                            : _terminalView(chat, live, p, direct: direct),
                      );
                      if (!flush) {
                        return talking || terminal
                            ? transcript
                            : GlassBody(onGround: true, child: transcript);
                      }
                      // Tint the app's themed ground in place so the list
                      // and transcript remain distinct with custom looks.
                      final ground = SurfaceBox.groundColourOf(context);
                      final dark =
                          Theme.of(context).brightness == Brightness.dark;
                      final tint = ground.computeLuminance() < 0.003
                          ? Colors.white.withValues(alpha: 0.04)
                          : Colors.black.withValues(alpha: dark ? 0.4 : 0.04);
                      return ColoredBox(
                        key: const Key('split-chat-transcript-ground'),
                        color: tint,
                        child: transcript,
                      );
                    },
                  ),
                ),
              ),
            ),
            if (flush)
              Column(
                key: const Key('split-chat-composer'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: footer,
              )
            else
              ...footer,
            const KeyboardRoom(),
          ],
        ),
      ),
    );
    return AppScaffold(
      backgroundColor: p.bg,
      resizeToAvoidBottomInset: false,
      body: PopScope<void>(
        canPop: !selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && selecting) _clearSelection();
        },
        child: ScrollGlass(
          enabled:
              !flush &&
              // xterm paints a single viewport, without GlassRow captures.
              !terminal &&
              !ProbeRows.enabled &&
              (ScrollGlass.needsPixels(context, Surface.chatIslands) ||
                  composerFloats &&
                      ScrollGlass.needsPixels(context, Surface.messageBar)),
          child: _withBackSwipe(body),
        ),
      ),
    );
  }

  /// What is done to the chat, in a menu growing out of the top right
  /// corner of the ⋮'s island (asked 2026-12-09), not a sheet from below:
  /// which side is on show, for a chat with both, then the rest.
  Future<void> _actions(
    BuildContext island,
    bool talks,
    bool asChat, {
    required bool direct,
    required bool flush,
  }) async {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = _chat;
    PopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback? act, {
      Color? ink,
    }) => PopupMenuItem(
      value: act,
      enabled: act != null,
      height: 44,
      child: Row(
        children: [
          Icon(icon, size: 19, color: ink ?? p.muted),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: ink ?? p.text, fontSize: 14),
            ),
          ),
        ],
      ),
    );

    final anchor = _IslandAnchor(island, Navigator.of(context)).bounds();
    if (anchor == null) return;
    final chosen = await showCornerMenu<VoidCallback>(
      context: context,
      anchor: anchor,
      matchAnchorRadius: !flush,
      items: [
        if (direct)
          item(
            Icons.edit_note_rounded,
            s.shellCommandEditor,
            () => _shellInput(draft: true),
          ),
        if (talks)
          asChat
              ? item(
                  Icons.terminal_rounded,
                  s.chatAsTerminal,
                  () => setState(() => _asChat = false),
                )
              : item(
                  Icons.chat_bubble_outline_rounded,
                  s.chatAsChat,
                  () => setState(() => _asChat = true),
                ),
        if (chat != null) item(Icons.edit_outlined, s.chatRename, _rename),
        if (_request?.startsChat == false)
          item(Icons.stop_rounded, s.chatStopping, null)
        else if (_startingChat || chat?.live == true)
          item(
            Icons.stop_rounded,
            s.chatStop,
            () => _requestChat(_ChatRequest.stop),
          )
        else if (chat != null &&
            chat.state != ChatState.asked &&
            chat.state != ChatState.waiting &&
            _agents.canLaunch(widget.chat))
          item(
            Icons.replay_rounded,
            s.chatAgain,
            () => _requestChat(_ChatRequest.restart),
          ),
        if (chat != null && chat.inChat && chat.live && _canClear)
          item(
            Icons.cleaning_services_outlined,
            s.chatClear,
            () => _agents.clear(widget.chat),
          ),
        if (chat != null && chat.inChat && chat.live && _canCompact)
          item(
            Icons.compress_rounded,
            s.chatCompact,
            () => _agents.compact(widget.chat),
          ),
        if (chat != null)
          chat.muted
              ? item(Icons.notifications_outlined, s.chatUnmute, _mute)
              : item(Icons.notifications_off_outlined, s.chatMute, _mute),
        if (chat != null && chat.live && !chat.inChat)
          item(
            Icons.copy_rounded,
            s.chatAttach('c${chat.id.substring(0, 8)}…'),
            () => Clipboard.setData(
              ClipboardData(
                text: 'tmux -L caldo attach -t c${chat.id.replaceAll('-', '')}',
              ),
            ),
          ),
        // The terminal's, on its side.
        if (!talks || !asChat) _FontEntry(font: _font, onFont: _setFont),
        const PopupMenuDivider(height: 9),
        item(
          Icons.delete_outline,
          s.chatDelete,
          _delete,
          ink: AppColors.danger,
        ),
      ],
    );
    if (chosen != null && mounted) chosen();
  }

  /// The chat's figures as last heard: broadcast while it runs, else as
  /// its row keeps them. Nothing for a chat that has none (a shell).
  /// The chat's figures under its head, with its account's limits as
  /// the worker last read them: the chat's own copy is as old as its last
  /// turn, which for a chat left a while is old indeed.
  Widget _usage(Chat chat, TalkFeed? talk, {required bool flush}) {
    ChatUsage? withAccount(ChatUsage? own) {
      final current = _chat ?? chat;
      final account = _agents.accountOf(current)?.usage;
      if (own == null && account == null) return null;
      return (own ?? const ChatUsage()).withLimitsOf(account);
    }

    String? accountName() {
      final account = _agents.accountOf(_chat ?? chat);
      return account == null ? null : accountTitle(account);
    }

    // What it is told at every start, against [bigContext].
    int start() {
      final told = _agents.startContextOf(_chat ?? chat);
      return told == null ? 0 : roughTokens(told);
    }

    Widget strip(ChatUsage? usage) => usage == null || usage.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Builder(
              builder: (island) {
                final content = Material(
                  type: MaterialType.transparency,
                  child: ChatUsageStrip(
                    usage: usage,
                    start: start(),
                    big: bigContext,
                    hoverColor: flush ? Colors.transparent : null,
                    onTap: () {
                      final anchor = _IslandAnchor(
                        island,
                        Navigator.of(island),
                      ).bounds();
                      if (anchor == null) return;
                      showChatUsage(
                        island,
                        anchor: anchor,
                        matchAnchorRadius: !flush,
                        changes: talk == null
                            ? _agents
                            : Listenable.merge([_agents, talk.usage]),
                        read: () =>
                            withAccount(talk?.usage.value ?? _chat?.usage),
                        account: accountName,
                        start: start,
                        big: bigContext,
                        onContext: () =>
                            unawaited(openChatContext(context, _chat ?? chat)),
                      );
                    },
                  ),
                );
                return flush
                    ? content
                    : Island.around(onGround: true, child: content);
              },
            ),
          );
    if (talk == null) return strip(withAccount(chat.usage));
    return ValueListenableBuilder(
      valueListenable: talk.usage,
      builder: (context, heard, _) => strip(withAccount(heard ?? chat.usage)),
    );
  }

  String _agentName(Chat chat) =>
      _agents
          .worker(chat.workerId)
          ?.agents
          .where((a) => a.id == chat.agent)
          .firstOrNull
          ?.label ??
      chat.agent;

  Widget _terminalView(
    Chat chat,
    bool live,
    AppPalette p, {
    required bool direct,
  }) => LayoutBuilder(
    builder: (context, box) {
      const gutter = EdgeInsets.symmetric(
        horizontal: TerminalFont.side,
        vertical: 4,
      );
      final top = HeadRoom.of(
        context,
      ).clamp(0.0, box.deflate(gutter).maxHeight);
      final bottom = TalkOverlap.of(context);
      final height = box.maxHeight + bottom;
      final writable = direct || onDesktop && live && chat.agent != 'shell';
      final view = TerminalView(
        _terminal,
        scrollController: _termScroll,
        focusNode: _termFocus,
        controller: _controller,
        theme: _theme(p),
        backgroundOpacity: 0,
        // An ended chat's text is made small enough for the width it was
        // written at to fit; the view's size is only told to a live one.
        textStyle: TerminalFont.style(
          live ? _font : _fitted(box.maxWidth - gutter.horizontal, chat.cols),
        ),
        padding: gutter,
        readOnly: !writable,
        // A read-only xterm still listens for hardware keys on Android.
        hardwareKeyboardOnly: onDesktop || !writable,
        deleteDetection: direct && !onDesktop,
        autofocus: writable,
        keyboardAppearance: Brightness.dark,
      );
      // xterm subtracts MediaQuery padding from the grid height but still
      // paints scrollback there. Keep its outer padding for the gutters.
      return OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: height,
        maxHeight: height,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: EdgeInsets.only(top: top, bottom: bottom),
          ),
          child: TermSwipe(
            terminal: _terminal,
            lineHeight: _font * 1.2,
            cellWidth: _font * 0.6,
            padding: Offset(gutter.left, top + gutter.top),
            enabled: live,
            child: ScrollConfiguration(
              behavior: PhoneScrolling.of(context),
              child: _lines(view),
            ),
          ),
        ),
      );
    },
  );

  Widget _lines(TerminalView view) =>
      defaultTargetPlatform == TargetPlatform.android
      ? TerminalLines(view: view)
      : view;
}

/// The side of a chat not holding it: what is going on, and a button to
/// bring the chat here.
class _Elsewhere extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback onTap;

  const _Elsewhere({
    this.icon = Icons.terminal_rounded,
    required this.text,
    required this.action,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: p.faint),
            const SizedBox(height: 14),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: p.muted, fontSize: 14, height: 1.4),
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              FilledButton.tonal(onPressed: onTap, child: Text(action!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Over the field while the chat's computer is away: since when, and that
/// what is sent waits for it (`chat_in` keeps it; a worker started again
/// takes it up).
class _Away extends StatelessWidget {
  final AgentWorker worker;

  const _Away({required this.worker});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final seen = worker.seenAt;
    final when = DateUtils.isSameDay(seen, DateTime.now())
        ? Dates.time(seen)
        : '${Dates.shortDay(seen)} ${Dates.time(seen)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.cloud_off_rounded, size: 16, color: p.muted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              s.chatAwayHint(worker.name, when),
              style: TextStyle(color: p.muted, fontSize: 13, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

/// Under the chat while the chat is in its terminal: where it is, and the
/// way back.
class _MoveBar extends StatelessWidget {
  final String text;
  final String action;
  final VoidCallback onTap;

  const _MoveBar({
    required this.text,
    required this.action,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 10, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: TextStyle(color: p.muted, fontSize: 13)),
          ),
          FilledButton.tonal(onPressed: onTap, child: Text(action)),
        ],
      ),
    );
  }
}

void _openSubchat(BuildContext context, String parent, {BuildContext? island}) {
  final conversation = Navigator.of(context);
  // The main navigator keeps the desktop layout while a form is open.
  final main = Navigator.of(context, rootNavigator: true);
  final form = NewChatScreen(
    parent: parent,
    showCreatedChat: conversation == main
        ? null
        : (chat, files) {
            if (!conversation.mounted ||
                MediaQuery.sizeOf(main.context).width < Desk.breakpoint) {
              return false;
            }
            unawaited(conversation.push(AgentChatRoute(chat, files: files)));
            return true;
          },
  );
  if (!onDesktop && island != null) {
    _openFromIsland(main, island, form);
  } else {
    openNewChat(context, form);
  }
}

void _openFromIsland(
  NavigatorState navigator,
  BuildContext island,
  Widget page,
) {
  if (!island.mounted) return;
  final anchor = _IslandAnchor(island, navigator);
  final openedAt = anchor.bounds();
  if (openedAt == null) return;
  final reduceMotion = MediaQuery.disableAnimationsOf(island);
  navigator.push(
    PageRouteBuilder<void>(
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 220),
      reverseTransitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      pageBuilder: (context, _, _) => page,
      transitionsBuilder: (context, animation, _, child) => ClipRRect(
        clipBehavior: animation.isCompleted ? Clip.none : Clip.antiAlias,
        clipper: IslandReveal(
          openedAt,
          animation.drive(CurveTween(curve: Curves.easeOutCubic)),
          closingBounds: animation.status == AnimationStatus.reverse
              ? anchor.bounds
              : null,
        ),
        child: child,
      ),
    ),
  );
}

/// An island measured in the Navigator overlay's coordinates.
class _IslandAnchor {
  final RenderBox _box;
  final RenderBox _overlay;

  _IslandAnchor(BuildContext island, NavigatorState navigator)
    : _box = island.findRenderObject()! as RenderBox,
      _overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;

  Rect? bounds() {
    if (!_box.attached || !_box.hasSize || !_overlay.attached) return null;
    final origin = _box.localToGlobal(Offset.zero, ancestor: _overlay);
    return origin.isFinite ? origin & _box.size : null;
  }
}

typedef _MessageSelection = ({
  int count,
  VoidCallback onCancel,
  VoidCallback? onCopy,
  VoidCallback? onReply,
  VoidCallback? onDelete,
});

class _SelectionActions extends StatelessWidget {
  final _MessageSelection selection;

  const _SelectionActions(this.selection);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ink = AppTheme.of(context).text;
    Widget action(MessageGlyph glyph, String label, VoidCallback? onPressed) =>
        SizedBox(
          width: 40,
          height: _Head.height,
          child: IconButton(
            color: glyph == MessageGlyph.reply
                ? replyIconColourOf(context) ?? ink
                : ink,
            tooltip: label,
            icon: MessageActionIcon(glyph),
            onPressed: onPressed,
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          action(MessageGlyph.copy, s.chatCopy, selection.onCopy),
          action(MessageGlyph.reply, s.chatReply, selection.onReply),
          action(MessageGlyph.delete, s.delete, selection.onDelete),
        ],
      ),
    );
  }
}

/// Back, chat identity and settings, and the overflow menu. The split
/// pane places them together on its header surface.
class _Head extends StatelessWidget {
  final Chat? chat;
  final String? status;
  final ChatState? heard;
  final ValueChanged<BuildContext> onSettings;
  final bool flush;
  final bool showBack;
  final _MessageSelection? selection;

  /// What is done to it, in a menu from its ⋮ (the context of the island
  /// it stands on, whose top right corner the menu grows out of).
  final ValueChanged<BuildContext> onActions;

  const _Head({
    required this.chat,
    this.status,
    this.heard,
    required this.onSettings,
    required this.onActions,
    required this.flush,
    required this.showBack,
    required this.selection,
  });

  /// The islands' height, the back button's a circle of it.
  static const height = 48.0;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = this.chat;
    final picked = selection;
    final duration = controlMotionOf(context);
    // Keep each island in place as its contents slide and the action pill
    // borrows width from the middle one.
    Widget surface(Widget child) {
      final slide = ControlSlide(
        selection: picked == null ? 0 : 1,
        child: child,
      );
      return flush ? slide : Island.around(onGround: true, child: slide);
    }

    Widget actions(BuildContext island) {
      final child = picked != null
          ? _SelectionActions(picked)
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Its settings a tap away (asked 2026-12-01: "open
                  // settings from one button"); what is done to it in
                  // the menu beside.
                  if (chat != null)
                    IconButton(
                      icon: SizedBox.square(
                        dimension: 24,
                        child: SettingsGlyph(selected: false, color: p.text),
                      ),
                      tooltip: s.chatSettings,
                      onPressed: () => onSettings(island),
                    ),
                  IconButton(
                    icon: Icon(Icons.more_vert_rounded, color: p.text),
                    tooltip: s.chatMore,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      onActions(island);
                    },
                  ),
                ],
              ),
            );
      if (duration == Duration.zero) return child;
      return AnimatedSize(
        duration: duration,
        curve: Curves.easeOutCubic,
        alignment: AlignmentDirectional.centerEnd,
        child: child,
      );
    }

    return AnimatedPadding(
      duration: duration,
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.symmetric(
        horizontal: picked == null ? 8 : 6,
        vertical: 6,
      ),
      // As tall as the name and the line under it, at a larger text size.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showBack || picked != null) ...[
              SizedBox(
                width: height,
                child: surface(
                  picked != null
                      ? IconButton(
                          color: p.text,
                          tooltip: s.cancel,
                          icon: const MessageActionIcon(MessageGlyph.close),
                          onPressed: picked.onCancel,
                        )
                      : IconButton(
                          icon: Icon(Icons.arrow_back, color: p.text),
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).backButtonTooltip,
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (picked != null || chat != null)
              Expanded(
                child: surface(
                  picked != null
                      ? Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            18,
                            2,
                            10,
                            0,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                s.chatSelectedCount(picked.count),
                                maxLines: 1,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        )
                      : _HeadName(
                          chat: chat!,
                          status: status,
                          heard: heard,
                          flush: flush,
                          onSettings: onSettings,
                        ),
                ),
              )
            else
              const Spacer(),
            if (picked != null || chat != null) ...[
              const SizedBox(width: 6),
              Builder(
                builder: (island) => ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: height),
                  child: surface(actions(island)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The head's middle island: the chat's agent's logo, its state in the
/// corner as in the list, and its name, opening its settings; what it runs
/// with under them, the three changed most, in a sheet (asked 2026-12-01).
class _HeadName extends StatelessWidget {
  final Chat chat;
  final String? status;
  final ChatState? heard;
  final ValueChanged<BuildContext> onSettings;
  final bool flush;

  const _HeadName({
    required this.chat,
    this.status,
    this.heard,
    required this.onSettings,
    required this.flush,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final content = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => onSettings(context),
        hoverColor: flush ? Colors.transparent : null,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 4, 16, 4),
          child: Row(
            children: [
              _ProfilePart.logo.link(
                chat,
                ChatLogo(
                  chat: chat,
                  size: 36,
                  heard: heard,
                  ground: Island.colourOver(
                    context,
                    p.bg,
                    surface: Surface.chatIslands,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _ProfilePart.title.link(
                      chat,
                      Text(
                        chat.name.isEmpty ? unnamedChatLabel(chat) : chat.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _quickSettings(
                        context,
                        chat.id,
                        () => onSettings(context),
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: _ProfilePart.info.link(
                          chat,
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text.rich(
                                  chatInfoLine(
                                    context,
                                    chat,
                                    status: status,
                                    heard: heard,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: p.muted,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.expand_more_rounded,
                                size: 16,
                                color: p.faint,
                              ),
                            ],
                          ),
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
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _Head.height),
      child: content,
    );
  }
}

/// The terminal's text size in the head's menu, stepped there without
/// closing it, the terminal behind following.
class _FontEntry extends PopupMenuEntry<VoidCallback> {
  final double font;
  final ValueChanged<double> onFont;

  const _FontEntry({required this.font, required this.onFont});

  @override
  double get height => 44;

  @override
  bool represents(VoidCallback? value) => false;

  @override
  State<_FontEntry> createState() => _FontEntryState();
}

class _FontEntryState extends State<_FontEntry> {
  late double _font = widget.font;

  void _step(int by) {
    setState(() => _font = (_font + by).clamp(7, 24));
    widget.onFont(_font);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return SizedBox(
      height: widget.height,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 12),
        child: Row(
          children: [
            Icon(Icons.format_size_rounded, size: 19, color: p.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${s.chatTextSize} ${_font.round()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.text, fontSize: 14),
              ),
            ),
            IconButton(
              icon: Icon(Icons.remove_rounded, size: 20, color: p.text),
              tooltip: s.chatSmaller,
              visualDensity: VisualDensity.compact,
              onPressed: _font <= 7 ? null : () => _step(-1),
            ),
            IconButton(
              icon: Icon(Icons.add_rounded, size: 20, color: p.text),
              tooltip: s.chatBigger,
              visualDensity: VisualDensity.compact,
              onPressed: _font >= 24 ? null : () => _step(1),
            ),
          ],
        ),
      ),
    );
  }
}

/// What is done to a chat, as tiles in a row, at the top of its profile.
class _ActionTiles extends StatelessWidget {
  final List<(IconData, String, VoidCallback)> tiles;

  const _ActionTiles({required this.tiles});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    if (tiles.isEmpty) return const SizedBox.shrink();
    // All as tall as the tallest, a name on two lines or not.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (icon, label, act)) in tiles.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: SurfaceBox(
                surface: Surface.panel,
                radius: BorderRadius.circular(16),
                colour: p.panel,
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: act,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 14,
                        horizontal: 6,
                      ),
                      child: Column(
                        children: [
                          Icon(icon, color: p.text),
                          const SizedBox(height: 6),
                          Text(
                            label,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.text, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The three settings changed most — model, effort, permissions — in a
/// sheet from the line under the chat's name, each saved as it is
/// picked; the rest a row away, in [onAll]. A worker that can't change
/// them goes straight to its settings, which say so.
Future<void> _quickSettings(
  BuildContext context,
  String id,
  VoidCallback onAll,
) {
  final agents = Agents.instance;
  final chat = agents.chat(id);
  final kind = agents
      .worker(chat?.workerId)
      ?.agents
      .where((a) => a.id == chat?.agent)
      .firstOrNull;
  if (chat == null || kind == null || !kind.settings) {
    onAll();
    return Future.value();
  }
  final say = ScaffoldMessenger.maybeOf(context);
  Future<void> save(Map<String, Object?> fields) async {
    try {
      await agents.change(id, fields);
    } catch (e) {
      say?.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  return showAppSheet<void>(
    context,
    child: ListenableBuilder(
      listenable: agents,
      builder: (context, _) {
        final s = S.of(context);
        final chat = agents.chat(id);
        if (chat == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ChatRowGroup(
            children: [
              SettingsRow.compact(
                icon: Icons.auto_awesome_outlined,
                title: s.chatModel,
                value: chatModelName(s, kind, chat.model),
                onTap: () => chooseChatModel(
                  context,
                  kind,
                  chat.model,
                  (m) => save({'model': m}),
                ),
              ),
              if (kind.efforts.isNotEmpty)
                SettingsRow.compact(
                  icon: Icons.speed_rounded,
                  title: s.chatEffort,
                  value: chat.effort ?? s.chatDefault,
                  onTap: () => chooseChatEffort(
                    context,
                    kind,
                    chat.effort,
                    (e) => save({'effort': e}),
                  ),
                ),
              if (kind.permissions.isNotEmpty)
                SettingsRow.compact(
                  icon: Icons.shield_outlined,
                  title: s.chatPermission,
                  value: chat.permission ?? s.chatDefault,
                  onTap: () => chooseChatPermission(
                    context,
                    kind,
                    chat.permission,
                    (m) => save({'permission': m}),
                  ),
                ),
              SettingsRow.compact(
                icon: Icons.tune_rounded,
                title: s.chatAllSettings,
                onTap: () {
                  Navigator.pop(context);
                  onAll();
                },
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Photos or files picked to go to a chat, each a copy on this device: a
/// phone's own picker, or on a desktop photos or files. Those over the
/// bucket's limit are let go and named in a snack bar.
Future<List<Attachment>> _pickForChat(BuildContext context) async {
  final s = S.of(context);
  final Picked? picked;
  if (onDesktop) {
    final from = await choose<AttachFrom>(
      context,
      title: s.chatAttachFiles,
      selected: null,
      options: [
        Option(AttachFrom.photos, s.attachPhoto, icon: Icons.photo_outlined),
        Option(AttachFrom.files, s.attachFile, icon: Icons.attach_file),
      ],
    );
    if (!context.mounted || from == null) return const [];
    picked = await Attachments.instance.pick(from);
  } else {
    picked = await showChatAttachmentPicker(context);
  }
  if (picked == null) return const [];
  if (!context.mounted) {
    picked.attached.forEach(Attachments.instance.discardChatCopy);
    return const [];
  }
  return _chatFiles(context, picked);
}

List<Attachment> _chatFiles(BuildContext context, Picked picked) {
  final fits = [
    for (final a in picked.attached)
      if (a.size <= Agents.largestFile) a,
  ];
  final tooBig = [
    ...picked.tooBig,
    for (final a in picked.attached)
      if (a.size > Agents.largestFile) a.name,
  ];
  for (final a in picked.attached) {
    if (a.size > Agents.largestFile) Attachments.instance.discardChatCopy(a);
  }
  final s = S.of(context);
  final notices = [
    if (tooBig.isNotEmpty) s.chatFileTooBig(tooBig.join(', ')),
    if (picked.unreadable > 0) s.attachmentReadFailed,
  ];
  if (notices.isNotEmpty) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(notices.join('\n'))));
  }
  return fits;
}

/// A chat not begun yet, shown as the task it was made as: its title,
/// what to do, and what it will run with. A tap edits it.
class _HeldTask extends StatelessWidget {
  final Chat chat;
  final VoidCallback onEdit;

  const _HeldTask({required this.chat, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final (title, todo) = _heldWords(chat);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.circular(16),
        colour: p.panel,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('heldTask'),
            onTap: onEdit,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    title.isEmpty ? s.chatTitle : title,
                    style: TextStyle(
                      color: title.isEmpty ? p.faint : p.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    todo.isEmpty ? s.chatWhatToDoHint : todo,
                    style: TextStyle(
                      color: todo.isEmpty ? p.faint : p.text,
                      fontSize: 14.5,
                      height: 1.4,
                    ),
                  ),
                  FutureBuilder(
                    future: Agents.instance.firstFiles(chat.id),
                    builder: (context, read) => switch (read.data) {
                      final files? when files.isNotEmpty => _FirstFiles(
                        files: [for (final f in files) _storedFile(f)],
                      ),
                      _ => const SizedBox.shrink(),
                    },
                  ),
                  const SizedBox(height: 14),
                  Text(
                    [
                      unnamedChatLabel(chat),
                      ?chatProjectName(chat),
                    ].join(' · '),
                    style: TextStyle(color: p.muted, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A file a held chat's row names, on the server only, as a chip shows it.
Attachment _storedFile(Map f) => Attachment(
  file: '${f['key'] ?? ''}',
  name: '${f['name'] ?? ''}',
  mime: '${f['mime'] ?? 'application/octet-stream'}',
  size: f['size'] is int ? f['size'] as int : 0,
);

// A held chat's server attachments may have no local copy.
ImageProvider? _attachmentImage(Attachment file) {
  final copy = file.isImage ? Attachments.instance.fileOf(file) : null;
  return copy != null && copy.existsSync() ? FileImage(copy) : null;
}

/// The photos and files said with a chat's first message, on its form and
/// its card: × leaves one out, Attach adds more.
class _FirstFiles extends StatelessWidget {
  final List<Attachment> files;
  final VoidCallback? onAttach;
  final ValueChanged<Attachment>? onRemove;

  const _FirstFiles({required this.files, this.onAttach, this.onRemove});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final attach = onAttach;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final a in files)
            ChatAttachmentChip(
              file: a,
              image: _attachmentImage(a),
              onRemove: onRemove == null ? null : () => onRemove!(a),
            ),
          if (attach != null)
            SurfaceBox(
              surface: Surface.chips,
              radius: BorderRadius.circular(12),
              colour: p.field,
              rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
              child: Material(
                color: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('firstFilesAttach'),
                  onTap: attach,
                  child: SizedBox(
                    height: ChatAttachmentChip.stripHeight(context) - 8,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.attach_file, size: 18, color: p.muted),
                          const SizedBox(width: 6),
                          Text(
                            s.chatAttachFiles,
                            style: TextStyle(color: p.text, fontSize: 14),
                          ),
                        ],
                      ),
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

/// A held chat's title and what it is to do. The first message can match
/// the title on a chat previously saved with that title alone.
(String, String) _heldWords(Chat chat) {
  final title = chat.title.trim();
  final todo = chat.firstMessageText.trim();
  final own = chat.preface == null && chat.taskUuid == null;
  return (title, own && todo == title ? '' : todo);
}

/// A held chat's title and what to do, edited as a task's are; its
/// settings are its own page.
class _HeldTaskScreen extends StatefulWidget {
  final String chat;

  const _HeldTaskScreen({required this.chat});

  @override
  State<_HeldTaskScreen> createState() => _HeldTaskScreenState();
}

class _HeldTaskScreenState extends State<_HeldTaskScreen> {
  final _agents = Agents.instance;
  final _title = TextEditingController();
  final _todo = TextEditingController();
  late final Chat? _was = _agents.chat(widget.chat);
  bool _saving = false;

  /// Its files as its row names them, of which [_kept] stay; and those
  /// [_added] here, copies on this device until saved. Null until read.
  List<Map>? _had;
  List<Map> _kept = const [];
  List<Attachment> _added = const [];

  @override
  void initState() {
    super.initState();
    if (_was case final chat?) {
      final (title, todo) = _heldWords(chat);
      _title.text = title;
      _todo.text = todo;
    }
    _agents.firstFiles(widget.chat).then((files) {
      if (mounted) setState(() => _had = _kept = files);
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _todo.dispose();
    _added.forEach(Attachments.instance.discardChatCopy);
    super.dispose();
  }

  /// Whether its worker takes files with a first message.
  bool get _canAttach {
    final chat = _agents.chat(widget.chat) ?? _was;
    final kind = _agents
        .worker(chat?.workerId)
        ?.agents
        .where((a) => a.id == chat?.agent)
        .firstOrNull;
    return _had != null && kind != null && kind.prompt != 'none' && kind.files;
  }

  Future<void> _attach() async {
    final fits = await _pickForChat(context);
    if (!mounted) return fits.forEach(Attachments.instance.discardChatCopy);
    setState(() => _added = [..._added, ...fits]);
  }

  Future<void> _save() async {
    final was = _agents.chat(widget.chat) ?? _was;
    if (was == null || _saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final title = _title.text.trim();
    final own = was.preface == null && was.taskUuid == null;
    final todo = _todo.text.trim();
    // Keep the title as a fallback opening when editing a held chat.
    final said = own && todo.isEmpty && was.agent != 'shell' ? title : todo;
    final filesChanged = _added.isNotEmpty || _kept.length != _had?.length;
    try {
      if (said != was.firstMessageText.trim() || filesChanged) {
        final saved = await _agents.editFirstMessage(
          was,
          said,
          kept: filesChanged ? _kept : null,
          added: _added,
        );
        if (!saved) {
          if (!mounted) return;
          setState(() => _saving = false);
          messenger.showSnackBar(
            SnackBar(content: Text(s.chatFirstMessageClosed)),
          );
          return;
        }
      }
      // Gone up with it: the copies here are no one's now.
      _added.forEach(Attachments.instance.discardChatCopy);
      _added = const [];
      if (title != was.title.trim()) {
        await _agents.change(was.id, {'title': title});
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _unattach(Attachment a) {
    if (_added.contains(a)) {
      setState(() => _added = [..._added]..remove(a));
      Attachments.instance.discardChatCopy(a);
      return;
    }
    setState(
      () => _kept = [
        for (final f in _kept)
          if (f['key'] != a.file) f,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return PopScope(
      canPop: !_saving,
      child: AppScaffold(
        backgroundColor: p.bg,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          maintainBottomViewPadding: true,
          child: Column(
            children: [
              DeskColumn(
                child: ScreenHeader(title: s.chatEditTask, showBack: true),
              ),
              Expanded(
                child: DeskGutter(
                  builder: (context, gutter) => ListView(
                    padding: EdgeInsets.fromLTRB(
                      16 + gutter,
                      0,
                      16 + gutter,
                      24,
                    ),
                    children: [
                      ChatPanelField(controller: _title, label: s.chatTitle),
                      ChatPanelField(
                        controller: _todo,
                        label: s.chatWhatToDo,
                        hint: s.chatWhatToDoHint,
                        lines: 10,
                      ),
                      if (_canAttach)
                        _FirstFiles(
                          files: [
                            for (final f in _kept) _storedFile(f),
                            ..._added,
                          ],
                          onAttach: _saving ? null : _attach,
                          onRemove: _saving ? null : _unattach,
                        ),
                      const KeyboardRoom(),
                    ],
                  ),
                ),
              ),
              FormActions(
                onCancel: _saving ? null : () => Navigator.of(context).pop(),
                onSave: _saving ? null : _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComposerLayout extends StatelessWidget {
  final Widget? expanded;
  final Animation<double> expansion;
  final VoidCallback onCollapse;
  final LayoutWidgetBuilder builder;

  const _ComposerLayout({
    required this.expanded,
    required this.expansion,
    required this.onCollapse,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: expanded == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && expanded != null) onCollapse();
    },
    child: Stack(
      fit: StackFit.expand,
      children: [
        // Keep the transcript at its usual size behind the growing editor.
        AnimatedBuilder(
          animation: expansion,
          builder: (context, child) => Offstage(
            offstage: expanded != null && expansion.value == 1,
            child: child,
          ),
          child: IgnorePointer(
            ignoring: expanded != null,
            child: FocusTraversalGroup(
              descendantsAreTraversable: expanded == null,
              child: LayoutBuilder(builder: builder),
            ),
          ),
        ),
        if (expanded != null)
          Column(
            children: [
              Expanded(child: expanded!),
              const KeyboardRoom(),
            ],
          ),
      ],
    ),
  );
}

class LaterList extends StatelessWidget {
  final List<LaterLine> lines;
  final ValueChanged<LaterLine> onTap;
  final ValueChanged<LaterLine> onDelete;
  final bool flush;

  const LaterList({
    super.key,
    required this.lines,
    required this.onTap,
    required this.onDelete,
    this.flush = false,
  });

  /// "17:30" today, else "Tomorrow 9:00", "Nov 26 9:00".
  static String whenOf(DateTime at, {required bool h24}) {
    final time = Dates.time(at, h24: h24);
    return DateUtils.isSameDay(at, DateTime.now())
        ? time
        : '${Dates.dayWord(at) ?? Dates.shortDay(at)} $time';
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    Widget row(LaterLine line) => Material(
      color: Colors.transparent,
      shape: flush
          ? null
          : RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: InkWell(
        customBorder: flush
            ? null
            : RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        onTap: () => onTap(line),
        child: SizedBox(
          height: 36,
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(Icons.schedule_rounded, size: 16, color: p.muted),
              const SizedBox(width: 6),
              // The words get the most of the row.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.4,
                ),
                child: Text(
                  whenOf(line.at, h24: h24),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.muted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  line.text.split('\n').first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.text, fontSize: 14),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: S.of(context).delete,
                onPressed: () => onDelete(line),
                icon: Icon(Icons.close_rounded, color: p.muted),
              ),
            ],
          ),
        ),
      ),
    );
    return ConstrainedBox(
      // Three show; more scroll.
      constraints: const BoxConstraints(maxHeight: 3 * 40 + 4),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: flush
                  ? row(line)
                  : SurfaceBox(
                      surface: Surface.chips,
                      radius: BorderRadius.circular(14),
                      colour: p.field,
                      rim: BorderSide(
                        color: BarRoom.rim(p),
                        width: BarRoom.rimWidth,
                      ),
                      child: row(line),
                    ),
            ),
        ],
      ),
    );
  }
}
