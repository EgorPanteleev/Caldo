import 'dart:async';

import 'package:caldo_chat/caldo_chat.dart'
    show CarryOn, ChatUsage, UsageLimit, Wire;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/strings.dart';
import '../mcp/agents.dart' show sizeWord;
import '../mcp/allows.dart';
import '../mcp/subscriptions.dart' show Subscription;
import '../models/chat_context.dart' show bigContext, roughTokens;
import '../models/task.dart';
import '../services/agents.dart';
import '../services/attachments.dart';
import '../services/chat_files.dart';
import '../services/push.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_attachment_picker.dart';
import '../widgets/chat_formatting.dart';
import '../widgets/chat_send_surface.dart';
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

part 'chat_settings.dart';

/// One chat: Claude's or Codex's as a chat ([TalkView]), and beside it its
/// terminal, where the agent's own screen runs; any other agent's terminal
/// alone. One program at a time has the session, so moving between the
/// two moves the chat — the side not holding it says so, with a button.
///
/// In the terminal, on the phone a line is written in the field under it
/// and sent whole (pasted, then Enter), with a row of the keys a phone's
/// keyboard lacks; tapping the terminal does not bring up the keyboard,
/// which would type a key at a time over the network. On a desktop the
/// terminal takes the keys itself as well.
class ChatScreen extends StatefulWidget {
  final String chat;

  /// Copies made elsewhere in the app, in the field to go with the next
  /// message ([sendToAgent]).
  final List<Attachment> files;

  const ChatScreen({super.key, required this.chat, this.files = const []});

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
    alignment: WrapAlignment.center,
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

class _ChatScreenState extends State<ChatScreen> {
  final _agents = Agents.instance;
  final _terminal = Terminal(maxLines: 10000);
  final _controller = TerminalController();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _inputKey = GlobalKey();
  final _undoInput = UndoHistoryController();
  final _composerKey = GlobalKey();
  ({String id, Offset origin})? _sentFrom;
  double? _compactComposerHeight;
  late final ValueNotifier<String> _draft;
  late final ValueNotifier<String?> _replyDraft;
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

  /// The message of the user's being edited in the field, and what the
  /// field held before, put back once it is saved or let be.
  ChatItem? _editing;
  String _draftBeforeEdit = '';

  Chat? get _chat => _agents.chat(widget.chat);

  @override
  void initState() {
    super.initState();
    _draft = _agents.draftOf(widget.chat)..addListener(_restoreDraft);
    _replyDraft = _agents.replyDraftOf(widget.chat);
    _failedReplies = _agents.failedRepliesOf(widget.chat);
    _lastChat = _chat;
    _restoreDraft();
    _files = widget.files;
    _input.addListener(_saveDraft);
    _agents.addListener(_changed);
    _agents.watch();
    Push.looking(widget.chat);
    _terminal.onOutput = _typed;
    _terminal.onResize = (cols, rows, _, _) => _sized(cols, rows);
    unawaited(_readLater());
    TerminalFont.read().then((size) {
      if (mounted) setState(() => _font = size);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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

  void _saveDraft() => _draft.value = _input.text;

  void _restoreDraft() {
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
    _agents.unwatch();
    _feed?.close();
    _talk?.dispose();
    _finishEntrance();
    _sizing?.cancel();
    _flushing?.cancel();
    _laterCheck?.cancel();
    _requestFeedback?.cancel();
    _draft.removeListener(_restoreDraft);
    _input.dispose();
    _inputFocus.dispose();
    _undoInput.dispose();
    _controller.dispose();
    super.dispose();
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
      _agents.startQueued(widget.chat),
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
    if (chat?.live != true && !_held(chat)) _compactComposerHeight = null;
    final previous = _lastChat;
    _lastChat = chat;
    final stateChanged = chat?.state != previous?.state;
    final activityAdvanced =
        chat != null &&
        previous != null &&
        chat.updatedAt.isAfter(previous.updatedAt);
    // A refresh can skip a whole turn and return to the same state name.
    if (stateChanged || activityAdvanced) {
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

  /// Keys typed into the terminal itself, a few at a time: one row each
  /// would be a round trip a letter.
  final _keys = StringBuffer();
  Timer? _flushing;

  void _typed(String data) {
    if (_drawing) return;
    _keys.write(TermSwipe.wheelFixed(data));
    _flushing ??= Timer(const Duration(milliseconds: 30), () {
      _flushing = null;
      final keys = _keys.toString();
      _keys.clear();
      if (keys.isNotEmpty) unawaited(_agents.keys(widget.chat, keys));
    });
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
      _toldSize = (cols, rows);
      if (chat.cols == cols && chat.rows == rows) return;
      unawaited(_agents.resize(widget.chat, cols, rows));
    });
  }

  Future<void> _send() async {
    if (_editing case final item?) {
      final text = _input.text.trimRight();
      if (text.trim().isEmpty) return;
      _stopEditing();
      unawaited(_agents.edit(widget.chat, item, text, over: _talk));
      return;
    }
    if (_files.isNotEmpty) return _sendWithFiles();
    final text = _input.text;
    final chat = _chat;
    final held = _held(chat);
    if (text.trim().isEmpty && ((chat?.inChat ?? false) || held)) return;
    final over = chat != null && (chat.inChat || held) ? _talk : null;
    final onLocalMessage = _liftFromInput(over);
    final quote = over == null ? null : _replyDraft.value;
    if (quote != null) _replyDraft.value = null;
    _input.clear();
    _closeComposerAfterSend();
    // As in Claude's own: in its terminal the program reads it itself.
    if (quote == null &&
        text.trim() == '/clear' &&
        chat != null &&
        chat.inChat &&
        _canClear) {
      unawaited(_agents.clear(widget.chat));
      return;
    }
    if (quote == null &&
        text.trim() == '/compact' &&
        chat != null &&
        chat.inChat &&
        _canCompact) {
      unawaited(_agents.compact(widget.chat));
      return;
    }
    // A held chat's, in its terminal or not, wait under its first message.
    final sent = await _sendLine(
      text,
      quote: quote,
      over: over,
      onLocalMessage: onLocalMessage,
    );
    if (!sent) _restoreFailedLine(text, quote);
  }

  /// Send the excerpt as ordinary Markdown so it follows the message through
  /// history and gives the agent the same context that the user can see.
  static String _withQuote(String text, String? quote) {
    if (quote == null) return text;
    final block = quote.split('\n').map((line) => '> $line').join('\n');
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

  /// [text] sent: while the chat's computer is away it waits on the server
  /// for its worker, and the user is told whether it was queued.
  Future<bool> _sendLine(
    String text, {
    String? quote,
    TalkFeed? over,
    ValueChanged<String>? onLocalMessage,
  }) async {
    final chat = _chat;
    final away = chat == null ? null : _agents.away(chat);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final s = S.of(context);
    try {
      await _agents.line(
        widget.chat,
        _withQuote(text.trimRight(), quote),
        over: over,
        onLocalMessage: onLocalMessage,
      );
    } catch (_) {
      if (messenger?.mounted ?? false) {
        messenger!.showSnackBar(SnackBar(content: Text(s.chatSendFailed)));
      }
      return false;
    }
    if (away != null && (messenger?.mounted ?? false)) {
      messenger!.showSnackBar(
        SnackBar(content: Text(s.chatAwaySent(away.name))),
      );
    }
    return true;
  }

  void _restoreFailedLine(String text, String? quote, {DateTime? at}) {
    final since = _draft.value;
    if (_editing != null ||
        _sending ||
        _replyDraft.value != null ||
        (quote != null && (since.isNotEmpty || _files.isNotEmpty))) {
      // A quote applies to everything in its composer. Keep the failed
      // message and its own quote together when there is another draft.
      _failedReplies.value = [
        ..._failedReplies.value,
        (text: text, quote: quote, at: at),
      ];
      return;
    }
    if (quote != null) _replyDraft.value = quote;
    if (since != text && !since.startsWith('$text\n')) {
      _draft.value = since.isEmpty ? text : '$text\n$since';
    }
  }

  Future<void> _retryFailedReply(List<FailedChatReply> displayed) async {
    if (!identical(_failedReplies.value, displayed)) return;
    final reply = displayed.first;
    _failedReplies.value = displayed.sublist(1);
    final at = reply.at;
    final sent = at == null
        ? await _sendLine(reply.text, quote: reply.quote, over: _talk)
        : await _saveLater(_withQuote(reply.text.trim(), reply.quote), at);
    if (!sent) _failedReplies.value = [reply, ..._failedReplies.value];
  }

  Widget _failedReplyBar(S s) => ValueListenableBuilder(
    valueListenable: _failedReplies,
    builder: (context, replies, _) {
      if (replies.isEmpty) return const SizedBox.shrink();
      final reply = replies.first;
      return _MessageContextBar(
        text: reply.text,
        label: s.chatFailed,
        icon: Icons.error_outline_rounded,
        details: _withQuote(reply.text, reply.quote),
        action: IconButton(
          tooltip: s.chatRetrySend,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          onPressed: () => _retryFailedReply(replies),
        ),
        onCancel: () {
          if (identical(_failedReplies.value, replies)) {
            _failedReplies.value = replies.sublist(1);
          }
        },
      );
    },
  );

  String _replyExcerpt(ChatItem item) {
    var text = item.text.trim();
    final files = item.body['files'];
    if (text.isEmpty && files is List) {
      text = files
          .whereType<Map>()
          .map((file) => file['name'])
          .whereType<String>()
          .where((name) => name.isNotEmpty)
          .join(', ');
    }
    final excerpt = text.characters.take(600).toString();
    return excerpt == text ? excerpt : '${excerpt.trimRight()}…';
  }

  void _replyTo(String excerpt) {
    if (_sending) return;
    _stopEditing();
    _replyDraft.value = excerpt;
    _inputFocus.requestFocus();
  }

  Future<void> _messageTapped(
    ChatItem item,
    BuildContext bubble, {
    required TalkFeed talk,
    required bool read,
    required bool canEdit,
    required bool canReply,
  }) async {
    final s = S.of(context);
    final at = item.at;
    final outgoing = item.kind == 'user' && item.body['sender'] is! Map;
    final reactions = talk.canReact(item);
    final excerpt = canReply ? _replyExcerpt(item) : '';
    final canCopy = item.text.trim().isNotEmpty;
    if (!reactions &&
        !canCopy &&
        excerpt.isEmpty &&
        !(outgoing && at != null)) {
      return;
    }
    final what = await showMessageMenu<String>(
      bubble: bubble,
      alignRight: outgoing,
      items: [
        if (reactions) _ReactionChoices(selected: item.reaction?.emoji),
        if (reactions && (outgoing || canCopy || excerpt.isNotEmpty))
          const PopupMenuDivider(),
        if (outgoing && at != null) ...[
          PopupMenuItem<String>(
            enabled: false,
            child: Row(
              children: [
                Icon(
                  TalkFeed.pending(item)
                      ? Icons.schedule_rounded
                      : read
                      ? Icons.done_all_rounded
                      : Icons.done_rounded,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    Dates.time(
                      at,
                      h24: MediaQuery.alwaysUse24HourFormatOf(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (canCopy || excerpt.isNotEmpty) const PopupMenuDivider(),
        ],
        if (excerpt.isNotEmpty)
          PopupMenuItem(
            value: 'reply',
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.reply_rounded),
              title: Text(s.chatReply),
            ),
          ),
        if (canCopy)
          PopupMenuItem(
            value: 'copy',
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.copy_outlined),
              title: Text(s.chatCopy),
            ),
          ),
        if (outgoing && canEdit)
          PopupMenuItem(
            value: 'edit',
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.edit_outlined),
              title: Text(s.chatEdit),
            ),
          ),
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
      _replyTo(excerpt);
      return;
    }
    if (what == 'copy') {
      await Clipboard.setData(ClipboardData(text: item.text));
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(s.chatCopied)));
      return;
    }
    if (_sending) return;
    setState(() {
      if (_editing == null) _draftBeforeEdit = _input.text;
      _editing = item;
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
    final draft = _draftBeforeEdit;
    setState(() => _editing = null);
    _draftBeforeEdit = '';
    _input.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
  }

  void _expandComposer() {
    setState(
      () => _compactComposerHeight = _composerKey.currentContext!.size!.height,
    );
    _inputFocus.requestFocus();
  }

  void _collapseComposer() => setState(() => _compactComposerHeight = null);

  void _closeComposerAfterSend() {
    if (_compactComposerHeight == null ||
        _input.text.isNotEmpty ||
        _files.isNotEmpty) {
      return;
    }
    _inputFocus.unfocus();
    _collapseComposer();
  }

  /// Photos and files to go with the next message, copies on this device.
  List<Attachment> _files = const [];

  /// While they go up: the message goes once they are there.
  bool _sending = false;

  /// Whether the chat's worker takes files: one not reinstalled since
  /// would say the words and leave the files on the server.
  bool get _canAttach => _kindOf(_chat)?.files ?? false;

  /// Whether the chat's worker clears its context when asked.
  bool get _canClear => _kindOf(_chat)?.clears ?? false;

  /// Whether the chat's worker compacts its context when asked.
  bool get _canCompact => _kindOf(_chat)?.compacts ?? false;

  /// Whether the chat's computer begins subchats, with any of its agents.
  bool get _canSubchat =>
      _agents.worker(_chat?.workerId)?.agents.any((a) => a.subchats) ?? false;

  void _subchat(BuildContext island) =>
      _openFromIsland(island, NewChatScreen(parent: widget.chat));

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
      if (!mounted || _talk != talk) return;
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
  Timer? _requestFeedback;

  String _requestLabel(S s) => _request!.startsChat
      ? (_requestQueued ? s.chatStartRequested : s.chatAsked)
      : (_requestQueued ? s.chatStopRequested : s.chatStopping);

  bool _canRequest(_ChatRequest request) {
    final chat = _chat;
    if (chat == null) return false;
    return switch (request) {
      _ChatRequest.start => chat.state == ChatState.waiting,
      _ChatRequest.restart => !chat.live && chat.state != ChatState.asked,
      _ChatRequest.interrupt => _turnActive(
        _talk?.state.value ?? chat.state.name,
      ),
      _ChatRequest.stop => chat.live,
    };
  }

  void _clearRequest() {
    _requestFeedback?.cancel();
    setState(() {
      _request = null;
      _requestQueued = false;
    });
  }

  void _requestProgress() {
    if (_requestQueued && !_canRequest(_request!)) _clearRequest();
  }

  Future<void> _requestChat(_ChatRequest request) async {
    if (_request != null || !_canRequest(request)) return;
    final messenger = ScaffoldMessenger.of(context);
    final s = S.of(context);
    setState(() => _request = request);
    HapticFeedback.selectionClick();
    var queued = true;
    try {
      switch (request) {
        case _ChatRequest.start:
          queued = await _agents.startNow(widget.chat);
        case _ChatRequest.restart:
          await _agents.again(widget.chat);
        case _ChatRequest.interrupt:
          await _agents.interrupt(widget.chat);
        case _ChatRequest.stop:
          await _agents.stop(widget.chat);
      }
    } catch (_) {
      queued = false;
    }
    if (!mounted) return;
    final canRetry = _canRequest(request);
    if (queued && !request.startsChat) {
      messenger.showSnackBar(SnackBar(content: Text(s.chatStopRequested)));
    } else if (!queued && (canRetry || request != _ChatRequest.start)) {
      final failed = request.startsChat
          ? s.chatStartRequestFailed
          : s.chatStopRequestFailed;
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    }
    // A held Start is kept on the chat row until claimed. Its queued
    // status comes from that row, including when the chat is reopened.
    if (queued && canRetry && request != _ChatRequest.start) {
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
    setState(() => _files = [..._files, ...fits]);
  }

  void _unattach(Attachment a) {
    setState(() => _files = [..._files]..remove(a));
    Attachments.instance.discardChatCopy(a);
  }

  /// The message and its files: the files up first, the words and files
  /// kept where they are until they have gone.
  Future<void> _sendWithFiles() async {
    if (_sending) return;
    final files = _files;
    final draft = _input.text;
    final chat = _chat;
    final over = chat != null && (chat.inChat || _held(chat)) ? _talk : null;
    final draftQuote = _replyDraft.value;
    final quote = over == null ? null : draftQuote;
    final onLocalMessage = _liftFromInput(over);
    final expanded = _compactComposerHeight != null;
    String? localMessage;
    setState(() => _sending = true);
    try {
      await _agents.line(
        widget.chat,
        _withQuote(draft.trimRight(), quote),
        over: over,
        files: files,
        onLocalMessage: expanded ? (id) => localMessage = id : onLocalMessage,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _sending = false);
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(S.of(context).chatFilesFailed)));
      }
      return;
    }
    files.forEach(Attachments.instance.discardChatCopy);
    if (mounted && chat != null) {
      if (_agents.away(chat) case final away?) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(S.of(context).chatAwaySent(away.name))),
        );
      }
    }
    // The caption and its quote describe the same draft. If either has
    // changed, leave both in the composer.
    if (_draft.value == draft && _replyDraft.value == draftQuote) {
      _draft.value = '';
      if (quote != null) _replyDraft.value = null;
    }
    if (!mounted) return;
    setState(() {
      _sending = false;
      _files = [
        for (final a in _files)
          if (!files.contains(a)) a,
      ];
    });
    final wasExpanded = _compactComposerHeight != null;
    _closeComposerAfterSend();
    // The expanded editor hides the transcript while its files upload.
    // Start the lift when that editor gives way to the chat.
    if (wasExpanded && _compactComposerHeight == null) {
      if (localMessage case final id?) onLocalMessage?.call(id);
    }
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
      setState(() => _later = later);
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
    if (await _saveLater(_withQuote(text, quote), at)) {
      if (mounted) _closeComposerAfterSend();
    } else {
      _restoreFailedLine(draft, quote, at: at);
    }
  }

  Future<bool> _saveLater(String text, DateTime at) async {
    try {
      final line = await _agents.later(widget.chat, text, at);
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

  void _key(TerminalKey key, {bool shift = false, bool ctrl = false}) {
    HapticFeedback.selectionClick();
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
    if (_backSwipeRoute == null &&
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
    _finishBackSwipe(commit: travel.dx >= 64 && travel.dx > travel.dy.abs());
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

  void _settings(BuildContext island) => _openFromIsland(
    island,
    ChatProfileScreen(chat: widget.chat, feed: _talk),
  );

  void _openFromIsland(BuildContext island, Widget page) {
    if (!island.mounted) return;
    final navigator = Navigator.of(context);
    final anchor = _IslandAnchor(island, navigator);
    final openedAt = anchor.bounds();
    if (openedAt == null) return;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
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
            Curves.easeOutCubic.transform(animation.value),
            closingBounds: animation.status == AnimationStatus.reverse
                ? anchor.bounds
                : null,
          ),
          child: child,
        ),
      ),
    );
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
    final s = S.of(context);
    final subchats = _agents.subchatsOf(widget.chat).length;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.deleteChatQuestion),
        content: Text(
          subchats == 0
              ? s.cannotBeUndone
              : '${s.deleteChatSubchats(subchats)} ${s.cannotBeUndone}',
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
    if (ok != true || !mounted) return;
    await _agents.remove(widget.chat);
    if (mounted) Navigator.of(context).pop();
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
    final statusChanges = Listenable.merge([_agents.sendChanges, talk?.state]);
    final waits = chat?.state == ChatState.waiting;
    final startQueued = chat != null && _agents.startQueued(chat.id);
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
    // Let messages pass behind the glass when the composer meets the list.
    // Standalone notices and attachment previews need their own space.
    final composerFloats =
        (heldTalk || asChat && chat.inChat && live) &&
        later.isEmpty &&
        away == null &&
        _files.isEmpty &&
        _editing == null;
    final gestureInset = MediaQuery.viewPaddingOf(context).bottom;
    final again =
        chat != null &&
            !live &&
            chat.state != ChatState.asked &&
            _agents.canStartAgain(widget.chat)
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton.tonal(
                onPressed: _request == null
                    ? () => _requestChat(
                        waits ? _ChatRequest.start : _ChatRequest.restart,
                      )
                    : null,
                child: Text(
                  _request != null
                      ? _requestLabel(s)
                      : (waits ? s.chatStartNow : s.chatAgain),
                ),
              ),
            ),
          )
        : null;
    final canCompose =
        heldTalk ||
        live &&
            (asChat ? chat.inChat && talk != null : !(talks && chat.inChat));
    final expanded = canCompose && _compactComposerHeight != null;
    final canReply = canCompose && !_sending;
    Widget composer() => ListenableBuilder(
      listenable: statusChanges,
      builder: (context, _) {
        final state = asChat && talk != null
            ? talk.state.value ?? chat.state.name
            : null;
        final send = chat != null && !_turnActive(state)
            ? _agents.sendStatus(chat)
            : null;
        return _InputRow(
          key: _composerKey,
          inputKey: _inputKey,
          controller: _input,
          focus: _inputFocus,
          undo: _undoInput,
          contextBar: asChat || heldTalk
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _failedReplyBar(s),
                    if (_editing case final item?)
                      _MessageContextBar(
                        text: item.text,
                        label: s.chatEditing,
                        icon: Icons.edit_outlined,
                        onCancel: _stopEditing,
                      )
                    else
                      ValueListenableBuilder(
                        valueListenable: _replyDraft,
                        builder: (context, quote, _) => quote == null
                            ? const SizedBox.shrink()
                            : _MessageContextBar(
                                text: quote,
                                label: s.chatReply,
                                icon: Icons.reply_rounded,
                                onCancel: _sending
                                    ? null
                                    : () {
                                        if (!_sending) _replyDraft.value = null;
                                      },
                              ),
                      ),
                  ],
                )
              : null,
          richText: asChat || heldTalk,
          onExpand: _expandComposer,
          onCollapse: expanded ? _collapseComposer : null,
          onSend: _send,
          // Its files could not be put back to edit it. Nothing is said
          // later to a chat not begun.
          onLater: _canLater && _files.isEmpty && _editing == null && !heldTalk
              ? _sendLater
              : null,
          // A saved Start waits for the worker while the composer takes drafts.
          onStart: heldTalk && waits
              ? () => _requestChat(_ChatRequest.start)
              : null,
          requestLabel: _request != null
              ? _requestLabel(s)
              : (startQueued
                    ? s.chatStartRequested
                    : (send == null ? null : chatSendLabel(s, send))),
          requestQueued:
              _requestQueued ||
              (_request == null &&
                  (startQueued || send == ChatSendStatus.queued)),
          // A worker that is away hears no Stop: the button stays Send, for
          // what waits for it to run again.
          onStop: away == null && _turnActive(state)
              ? () => _requestChat(_ChatRequest.interrupt)
              : null,
          onAttach: _canAttach && _editing == null ? _attach : null,
          files: _files,
          sending: _sending,
          onUnattach: _unattach,
        );
      },
    );

    Widget compactComposer() {
      if (expanded) return SizedBox(height: _compactComposerHeight);
      final input = composer();
      if (!composerFloats) return input;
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

    final body = SafeArea(
      top: false,
      // The gesture bar's strip stays reserved under the keys, as it
      // does in the shell; `KeyboardGap` takes the lift from there.
      maintainBottomViewPadding: true,
      child: _ComposerLayout(
        expanded: expanded ? composer() : null,
        onCollapse: _collapseComposer,
        builder: (context, layout) => Column(
          children: [
            // The talk scrolls under the islands and keeps them clear at
            // rest. The fade reaches the status icons above them.
            Expanded(
              child: LayoutBuilder(
                builder: (context, pane) {
                  // The pane includes the header in both layouts, so the
                  // difference is only the room reserved below the pane.
                  final bottomOverlap = composerFloats
                      ? layout.maxHeight - pane.maxHeight + gestureInset
                      : 0.0;
                  return GlassTop(
                    underlay: (asChat || heldTalk) && talk != null
                        ? const EdgeFade(surface: Surface.islands, atTop: true)
                        : null,
                    below: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListenableBuilder(
                          listenable: statusChanges,
                          builder: (context, _) => _Head(
                            chat: chat,
                            heard: ChatState.values
                                .where(
                                  (state) => state.name == talk?.state.value,
                                )
                                .firstOrNull,
                            status: startQueued
                                ? s.chatStartRequested
                                : (_request == _ChatRequest.stop
                                      ? _requestLabel(s)
                                      : null),
                            onSettings: _settings,
                            onActions: (button) =>
                                _actions(button, talks, asChat),
                          ),
                        ),
                        // On either side, and once it has stopped: what a chat spent
                        // is still worth reading in its terminal, or after it ended.
                        if (chat != null) _usage(chat, talk),
                        if (chat != null)
                          ChatFamilyStrip(
                            parent: _agents.chat(chat.parentId ?? ''),
                            children: Chat.listOrder(
                              _agents.childrenOf(chat.id),
                            ),
                            onOpen: (id) => openChat(context, id),
                            onSubchat: _canSubchat ? _subchat : null,
                          ),
                        if (chat?.taskUuid case final task?)
                          ChatTaskBar(uuid: task),
                      ],
                    ),
                    body: Builder(
                      builder: (context) {
                        final room = HeadRoom.of(context);
                        final talking =
                            !(chat == null &&
                                _agents.signedIn &&
                                !_agents.loaded) &&
                            !(canEditFirst && talk == null) &&
                            (asChat || heldTalk) &&
                            talk != null;
                        return Padding(
                          padding: EdgeInsets.only(top: talking ? 0 : room),
                          child:
                              chat == null &&
                                  _agents.signedIn &&
                                  !_agents.loaded
                              ? const Center(child: CircularProgressIndicator())
                              // Not begun, and no feed to show it in: the task it was
                              // made as.
                              : canEditFirst && talk == null
                              ? _HeldTask(
                                  chat: chat,
                                  onEdit: () => _editHeld(chat),
                                )
                              : (asChat || heldTalk) && talk != null
                              ? ValueListenableBuilder(
                                  valueListenable: talk.state,
                                  builder: (context, heard, _) => TalkView(
                                    feed: talk,
                                    sentFrom: _sentFrom,
                                    wrapScroll: _withBackSwipe,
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
                                    bottomOverlap: bottomOverlap,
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
                                    // A held chat's first message is edited as the task
                                    // it was made as. Later messages wait for
                                    // its worker before they can be edited.
                                    replyAction: canReply
                                        ? (item) {
                                            if (heldTalk &&
                                                item.id ==
                                                    'u${Wire.openingKey}') {
                                              return null;
                                            }
                                            final excerpt = _replyExcerpt(item);
                                            return excerpt.isEmpty
                                                ? null
                                                : () => _replyTo(excerpt);
                                          }
                                        : null,
                                    onMessage: (item, bubble, read) =>
                                        heldTalk &&
                                            item.id == 'u${Wire.openingKey}'
                                        ? _editHeld(chat)
                                        : _messageTapped(
                                            item,
                                            bubble,
                                            talk: talk,
                                            read: read,
                                            canReply: canReply,
                                            canEdit:
                                                canCompose &&
                                                !_sending &&
                                                !heldTalk &&
                                                item.text.trim().isNotEmpty,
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
                              : _terminalView(chat, live, p),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
            // Carrying on after the limit is the switch on its card, not
            // a message of the user's left for later.
            if (later.isNotEmpty)
              LaterList(lines: later, onTap: _laterTapped, onDelete: _takeBack),
            if (away != null) _Away(worker: away),
            // Started from the field's own button.
            if (heldTalk)
              compactComposer()
            // A tap on the card above edits it until the worker claims it.
            else if (canEditFirst) ...[
              if (waits)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Center(
                    child: FilledButton.icon(
                      onPressed: _request == null
                          ? () => _requestChat(_ChatRequest.start)
                          : null,
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.fromLTRB(18, 0, 24, 0),
                      ),
                      icon: _request == null
                          ? const Icon(Icons.play_arrow_rounded, size: 22)
                          : _RequestMark(queued: _requestQueued),
                      label: Text(
                        _request == null ? s.chatStartNow : _requestLabel(s),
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
              if (canCompose) ...[
                _KeyRow(onKey: _key),
                compactComposer(),
              ] else
                ?again,
            ],
            const KeyboardRoom(),
          ],
        ),
      ),
    );
    return AppScaffold(
      backgroundColor: p.bg,
      resizeToAvoidBottomInset: false,
      body: _withBackSwipe(body),
    );
  }

  /// What is done to the chat, in a menu growing out of the top right
  /// corner of the ⋮'s island (asked 2026-12-09), not a sheet from below:
  /// which side is on show, for a chat with both, then the rest.
  Future<void> _actions(BuildContext island, bool talks, bool asChat) async {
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
      items: [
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
        if (_request != null)
          item(Icons.schedule_rounded, _requestLabel(s), null)
        else if (chat != null && chat.live)
          item(
            Icons.stop_rounded,
            s.chatStop,
            () => _requestChat(_ChatRequest.stop),
          )
        else if (chat != null &&
            chat.state != ChatState.asked &&
            chat.state != ChatState.waiting &&
            _agents.canStartAgain(widget.chat))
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
  Widget _usage(Chat chat, TalkFeed? talk) {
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

    // On an island of its own under the head's (asked 2026-12-09).
    Widget strip(ChatUsage? usage) => usage == null || usage.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Builder(
              builder: (island) => Island.around(
                onGround: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: ChatUsageStrip(
                    usage: usage,
                    start: start(),
                    big: bigContext,
                    onTap: () {
                      final anchor = _IslandAnchor(
                        island,
                        Navigator.of(island),
                      ).bounds();
                      if (anchor == null) return;
                      showChatUsage(
                        island,
                        anchor: anchor,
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
                ),
              ),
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

  Widget _terminalView(Chat? chat, bool live, AppPalette p) => LayoutBuilder(
    builder: (context, box) => TermSwipe(
      terminal: _terminal,
      lineHeight: _font * 1.2,
      cellWidth: _font * 0.6,
      padding: const Offset(TerminalFont.side, 4),
      enabled: live,
      child: TerminalView(
        _terminal,
        controller: _controller,
        theme: _theme(p),
        backgroundOpacity: 0,
        // An ended chat's text is made small enough for the width it was
        // written at to fit; the view's size is only told to a live one.
        textStyle: TerminalFont.style(
          live || chat == null
              ? _font
              : _fitted(box.maxWidth - 2 * TerminalFont.side, chat.cols),
        ),
        padding: const EdgeInsets.fromLTRB(
          TerminalFont.side,
          4,
          TerminalFont.side,
          4,
        ),
        // A key a time over the network is no way to type on a phone; the
        // field below is. A desktop's keys go straight in.
        readOnly: !onDesktop || !live,
        hardwareKeyboardOnly: onDesktop,
        autofocus: onDesktop,
        keyboardAppearance: Brightness.dark,
      ),
    ),
  );
}

/// The side of a chat not holding it: what is going on, and a button to
/// bring the chat here.
class _Elsewhere extends StatelessWidget {
  final String text;
  final String? action;
  final VoidCallback onTap;

  const _Elsewhere({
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
            Icon(Icons.terminal_rounded, size: 36, color: p.faint),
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

/// The chat's head as three islands, as Telegram's (asked 2026-12-09):
/// back; its logo and name, which open its settings, with what it runs
/// with under them; its settings and a ⋮, whose menu drops from the top
/// right.
class _Head extends StatelessWidget {
  final Chat? chat;
  final String? status;
  final ChatState? heard;
  final ValueChanged<BuildContext> onSettings;

  /// What is done to it, in a menu from its ⋮ (the context of the island
  /// it stands on, whose top right corner the menu grows out of).
  final ValueChanged<BuildContext> onActions;

  const _Head({
    required this.chat,
    this.status,
    this.heard,
    required this.onSettings,
    required this.onActions,
  });

  /// The islands' height, the back button's a circle of it.
  static const height = 48.0;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = this.chat;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      // As tall as the name and the line under it, at a larger text size.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: height,
              child: Island.around(
                onGround: true,
                child: IconButton(
                  icon: Icon(Icons.arrow_back, color: p.text),
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
            const SizedBox(width: 6),
            if (chat != null)
              Expanded(
                child: _HeadName(
                  chat: chat,
                  status: status,
                  heard: heard,
                  onSettings: onSettings,
                ),
              )
            else
              const Spacer(),
            const SizedBox(width: 6),
            Builder(
              builder: (island) => ConstrainedBox(
                constraints: const BoxConstraints(minHeight: height),
                child: Island.around(
                  onGround: true,
                  child: Padding(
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
                              child: SettingsGlyph(
                                selected: false,
                                color: p.text,
                              ),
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
                  ),
                ),
              ),
            ),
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

  const _HeadName({
    required this.chat,
    this.status,
    this.heard,
    required this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _Head.height),
      child: Island.around(
        onGround: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => onSettings(context),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(6, 4, 16, 4),
              child: Row(
                children: [
                  ChatLogo(
                    chat: chat,
                    size: 36,
                    heard: heard,
                    ground: Island.colourOver(context, p.bg),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          chat.name.isEmpty
                              ? unnamedChatLabel(chat)
                              : chat.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _quickSettings(
                            context,
                            chat.id,
                            () => onSettings(context),
                          ),
                          child: Row(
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
                      ],
                    ),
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
  if (!context.mounted) {
    fits.forEach(Attachments.instance.discardChatCopy);
    return const [];
  }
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
            _FileChip(
              file: a,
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
                    height: _FileChip.stripHeight(context) - 8,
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

/// Chat or terminal: two icons in a pill, the one on show lit.
/// The keys a phone's keyboard has not got, that an agent's terminal
/// wants: Escape to interrupt Claude, Shift+Tab to change its mode, the
/// arrows for its menus, Ctrl+C. All in one row the width of the screen,
/// none scrolled out of reach.
class _KeyRow extends StatelessWidget {
  final void Function(TerminalKey key, {bool shift, bool ctrl}) onKey;

  const _KeyRow({required this.onKey});

  @override
  Widget build(BuildContext context) {
    final keys = <(String?, IconData?, VoidCallback)>[
      ('esc', null, () => onKey(TerminalKey.escape)),
      ('tab', null, () => onKey(TerminalKey.tab)),
      ('⇧tab', null, () => onKey(TerminalKey.tab, shift: true)),
      (null, Icons.keyboard_arrow_up_rounded, () => onKey(TerminalKey.arrowUp)),
      (
        null,
        Icons.keyboard_arrow_down_rounded,
        () => onKey(TerminalKey.arrowDown),
      ),
      (
        null,
        Icons.keyboard_arrow_left_rounded,
        () => onKey(TerminalKey.arrowLeft),
      ),
      (
        null,
        Icons.keyboard_arrow_right_rounded,
        () => onKey(TerminalKey.arrowRight),
      ),
      ('^C', null, () => onKey(TerminalKey.keyC, ctrl: true)),
      (null, Icons.keyboard_return_rounded, () => onKey(TerminalKey.enter)),
    ];
    return Align(
      alignment: Alignment.centerLeft,
      // On a desk the row would stretch into slabs.
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
          child: SizedBox(
            height: 34,
            child: Row(
              children: [
                for (final (i, (label, icon, tap)) in keys.indexed) ...[
                  if (i > 0) const SizedBox(width: 5),
                  Expanded(
                    child: _TermKey(label: label, icon: icon, onTap: tap),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TermKey extends StatelessWidget {
  final String? label;
  final IconData? icon;
  final VoidCallback onTap;

  const _TermKey({required this.onTap, this.label, this.icon});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SurfaceBox(
      surface: Surface.actionBars,
      radius: BorderRadius.circular(9),
      colour: p.panel,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: Center(
            child: icon != null
                ? Icon(icon, size: 20, color: p.muted)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label!,
                      maxLines: 1,
                      style: TextStyle(
                        color: p.muted,
                        fontSize: 12.5,
                        fontFamily: 'JetBrains Mono',
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _ComposerLayout extends StatelessWidget {
  final Widget? expanded;
  final VoidCallback onCollapse;
  final LayoutWidgetBuilder builder;

  const _ComposerLayout({
    required this.expanded,
    required this.onCollapse,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: expanded == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && expanded != null) onCollapse();
    },
    child: ControlSlide(
      selection: expanded == null ? 0 : 1,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Keep the transcript mounted and laid out at its usual size.
          Offstage(
            offstage: expanded != null,
            child: FocusTraversalGroup(
              descendantsAreTraversable: expanded == null,
              child: LayoutBuilder(builder: builder),
            ),
          ),
          if (expanded != null)
            Column(
              children: [
                Expanded(child: SafeArea(bottom: false, child: expanded!)),
                const KeyboardRoom(),
              ],
            ),
        ],
      ),
    ),
  );
}

class _InputRow extends StatelessWidget {
  final Key inputKey;
  final TextEditingController controller;
  final FocusNode focus;
  final UndoHistoryController undo;
  final Widget? contextBar;
  final bool richText;
  final VoidCallback onExpand;
  final VoidCallback? onCollapse;
  final VoidCallback onSend;

  /// While a turn is under way: the button, with nothing written, stops it.
  final VoidCallback? onStop;

  /// The button held (or right-clicked) with something written: it is
  /// left to be said later.
  final VoidCallback? onLater;

  final VoidCallback? onAttach;

  /// A chat not begun yet: Send is a play button that starts it while
  /// nothing is written.
  final VoidCallback? onStart;
  final String? requestLabel;
  final bool requestQueued;

  /// What goes with the next message, over the field; [sending] while it
  /// goes up.
  final List<Attachment> files;
  final bool sending;
  final ValueChanged<Attachment>? onUnattach;

  const _InputRow({
    super.key,
    required this.inputKey,
    required this.controller,
    required this.focus,
    required this.undo,
    this.contextBar,
    required this.richText,
    required this.onExpand,
    required this.onCollapse,
    required this.onSend,
    this.onStop,
    this.onLater,
    this.onAttach,
    this.onStart,
    this.requestLabel,
    this.requestQueued = false,
    this.files = const [],
    this.sending = false,
    this.onUnattach,
  });

  static const _buttonSize = 48.0;
  static const _inset = 3.0;
  static const _top = 2.0;
  static const _textPadding = EdgeInsets.fromLTRB(16, 14, 6, 14);

  bool _canExpand(BuildContext context, TextStyle style, double fieldWidth) {
    if (controller.text.isEmpty) return false;
    final painter = TextPainter(
      text: TextSpan(text: controller.text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 3,
    );
    // The editable keeps a 2pt cursor and a 1pt gap at the end of a line.
    painter.layout(
      maxWidth: (fieldWidth - _textPadding.horizontal - 3).clamp(
        0.0,
        double.infinity,
      ),
    );
    final threeLines = painter.computeLineMetrics().length == 3;
    painter.dispose();
    return threeLines;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final theme = Theme.of(context);
    final style =
        (theme.useMaterial3
                ? theme.textTheme.bodyLarge!
                : theme.textTheme.titleMedium!)
            .copyWith(color: p.text, fontSize: 15);
    final expanded = onCollapse != null;
    final field = CallbackShortcuts(
      // Enter sends on a desktop; Shift+Enter is a new line.
      bindings: {
        if (onDesktop) const SingleActivator(LogicalKeyboardKey.enter): onSend,
        if (richText)
          for (final format in ChatFormat.values)
            if (format.key case final key?) ...{
              SingleActivator(key, control: true): () =>
                  format.apply(controller),
              SingleActivator(key, meta: true): () => format.apply(controller),
            },
      },
      child: TextField(
        key: inputKey,
        controller: controller,
        focusNode: focus,
        undoController: undo,
        contextMenuBuilder: (context, field) {
          if (!richText ||
              !controller.selection.isValid ||
              controller.selection.isCollapsed) {
            return SystemContextMenu.isSupportedByField(field)
                ? SystemContextMenu.editableText(editableTextState: field)
                : AdaptiveTextSelectionToolbar.editableText(
                    editableTextState: field,
                  );
          }
          return AdaptiveTextSelectionToolbar.buttonItems(
            anchors: field.contextMenuAnchors,
            buttonItems: [
              ...field.contextMenuButtonItems,
              for (final format in ChatFormat.values)
                ContextMenuButtonItem(
                  label: format.label(s),
                  onPressed: () {
                    field.hideToolbar();
                    format.apply(controller);
                  },
                ),
            ],
          );
        },
        expands: expanded,
        minLines: expanded ? null : 1,
        maxLines: expanded ? null : 5,
        textAlignVertical: TextAlignVertical.top,
        textInputAction: TextInputAction.newline,
        keyboardAppearance: Brightness.dark,
        style: style,
        decoration: InputDecoration(
          hintText: s.chatMessage,
          hintStyle: TextStyle(color: p.muted),
          isDense: true,
          filled: false,
          constraints: const BoxConstraints(minHeight: _buttonSize),
          contentPadding: expanded
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
              : _textPadding,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    );
    final attach = onAttach == null
        ? null
        : IconButton(
            icon: const Icon(Icons.attach_file_rounded),
            color: p.muted,
            tooltip: s.chatAttachFiles,
            onPressed: sending
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onAttach!();
                  },
          );
    final send = ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final written = controller.text.trim().isNotEmpty;
        final ready = written || files.isNotEmpty;
        if (requestLabel case final label? when !ready) {
          return ChatSendSurface(
            child: Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: Semantics(
                label: label,
                liveRegion: true,
                child: SizedBox.square(
                  dimension: _buttonSize,
                  child: Center(child: _RequestMark(queued: requestQueued)),
                ),
              ),
            ),
          );
        }
        // A chat not begun has one button: Start while the field is
        // empty, Send once something is in it.
        if (onStart case final onStart? when !ready) {
          return ChatSendSurface(
            child: InkWell(
              key: const ValueKey('heldStart'),
              customBorder: const CircleBorder(),
              onTap: sending ? null : onStart,
              child: Tooltip(
                message: s.chatStartNow,
                child: const SizedBox.square(
                  dimension: _buttonSize,
                  child: Icon(Icons.play_arrow_rounded),
                ),
              ),
            ),
          );
        }
        final stop = onStop != null && !ready;
        final emphasized = ready && !sending;
        final later = onLater != null && written && !sending
            ? () {
                HapticFeedback.mediumImpact();
                onLater!();
              }
            : null;
        return ChatSendSurface(
          ready: emphasized,
          quiet: !emphasized && !stop,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: sending
                ? null
                : stop
                ? onStop
                : () {
                    HapticFeedback.selectionClick();
                    onSend();
                  },
            onLongPress: later,
            onSecondaryTap: later,
            child: Tooltip(
              message: stop ? s.chatInterrupt : s.chatSendNow,
              // Leave the long press to the scheduling action.
              triggerMode: later == null
                  ? TooltipTriggerMode.longPress
                  : TooltipTriggerMode.manual,
              child: SizedBox.square(
                dimension: _buttonSize,
                child: sending
                    ? const Center(child: _RequestMark(queued: false))
                    : Icon(
                        stop ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                      ),
              ),
            ),
          ),
        );
      },
    );
    final previews = ControlReveal(
      open: files.isNotEmpty,
      child: SizedBox(
        height: _FileChip.stripHeight(context),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
          children: [
            for (final a in files)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _FileChip(
                  file: a,
                  onRemove: sending || onUnattach == null
                      ? null
                      : () => onUnattach!(a),
                ),
              ),
          ],
        ),
      ),
    );

    if (expanded) {
      return TextFieldTapRegion(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton.filledTonal(
                    onPressed: onCollapse,
                    tooltip: s.chatCollapseComposer,
                    icon: const BackButtonIcon(),
                  ),
                  ValueListenableBuilder(
                    valueListenable: undo,
                    builder: (context, history, _) => Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.undo_rounded),
                          tooltip: s.chatUndo,
                          onPressed: history.canUndo ? undo.undo : null,
                        ),
                        IconButton(
                          icon: const Icon(Icons.redo_rounded),
                          tooltip: s.chatRedo,
                          onPressed: history.canRedo ? undo.redo : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ?contextBar,
            Expanded(child: field),
            previews,
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
              child: Row(children: [?attach, const Spacer(), send]),
            ),
          ],
        ),
      );
    }

    final compact = LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: field),
              if (attach != null)
                SizedBox.square(dimension: _buttonSize, child: attach),
              send,
            ],
          ),
          Positioned(
            top: 0,
            right: 0,
            bottom: _buttonSize,
            width: _buttonSize,
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final buttons = 1 + (attach == null ? 0 : 1);
                final fieldWidth = box.maxWidth - buttons * _buttonSize;
                if (!_canExpand(context, style, fieldWidth)) {
                  return const SizedBox.shrink();
                }
                return Align(
                  alignment: Alignment.topCenter,
                  child: IconButton(
                    icon: const Icon(Icons.open_in_full_rounded, size: 18),
                    color: p.muted,
                    tooltip: s.chatExpandComposer,
                    onPressed: onExpand,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
    final radius = BorderRadius.circular(28);
    return TextFieldTapRegion(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?contextBar,
          previews,
          Padding(
            padding: const EdgeInsets.fromLTRB(10, _top, 10, 8),
            child: SurfaceBox(
              surface: Surface.messageBar,
              radius: radius,
              child: Material(
                color: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: radius,
                  side: BorderSide(
                    color: BarRoom.rim(p),
                    width: BarRoom.rimWidth,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(_inset),
                  child: compact,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RequestMark extends StatelessWidget {
  final bool queued;

  const _RequestMark({required this.queued});

  @override
  Widget build(BuildContext context) => queued
      ? const Icon(Icons.schedule_rounded, size: 20)
      : SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppTheme.of(context).muted,
          ),
        );
}

/// A photo or file waiting to go with the message: a photo's own picture,
/// else an icon; tap the photo to open it or × to leave the file out.
class _FileChip extends StatelessWidget {
  final Attachment file;
  final VoidCallback? onRemove;

  const _FileChip({required this.file, this.onRemove});

  static const _nameSize = 13.0;
  static const _detailSize = 11.0;
  static const _lineHeight = 1.2;

  static double stripHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final name = (scale.scale(_nameSize) * _lineHeight).ceilToDouble();
    final size = (scale.scale(_detailSize) * _lineHeight).ceilToDouble();
    // Padding inside and around the chip, plus its thumbnail or two lines.
    return 16 + (name + size).clamp(32.0, double.infinity);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    // One already on the server, a held chat's, has no copy here.
    final copy = file.isImage && Attachments.instance.has(file)
        ? Attachments.instance.fileOf(file)
        : null;
    final image = copy == null ? null : FileImage(copy);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final preview = image == null
        ? null
        : ResizeImage(image, width: (32 * dpr).round());
    return SurfaceBox(
      surface: Surface.chips,
      radius: BorderRadius.circular(12),
      colour: p.field,
      rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: image == null
                  ? null
                  : () => showPhotoViewer(
                      context,
                      image: () => image,
                      preview: preview,
                      previewSide: 96,
                      name: file.name,
                    ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox.square(
                        dimension: 32,
                        child: preview == null
                            ? _icon(p)
                            : Image(
                                // Decode only the thumbnail until it is opened.
                                image: preview,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => _icon(p),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.text,
                              fontSize: _nameSize,
                              height: _lineHeight,
                            ),
                          ),
                          Text(
                            sizeWord(file.size),
                            maxLines: 1,
                            style: TextStyle(
                              color: p.muted,
                              fontSize: _detailSize,
                              height: _lineHeight,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox.square(
              dimension: 32,
              child: onRemove == null
                  ? null
                  : IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: S.of(context).delete,
                      onPressed: onRemove,
                      icon: Icon(Icons.close_rounded, color: p.muted),
                    ),
            ),
            const SizedBox(width: 2),
          ],
        ),
      ),
    );
  }

  Widget _icon(AppPalette p) => ColoredBox(
    color: p.panelHi,
    child: Icon(
      file.isImage ? Icons.image_outlined : Icons.insert_drive_file_outlined,
      size: 18,
      color: p.muted,
    ),
  );
}

/// The source message above the composer while replying or editing.
class _MessageContextBar extends StatelessWidget {
  final String text;
  final String label;
  final IconData icon;
  final String? details;
  final Widget? action;
  final VoidCallback? onCancel;

  const _MessageContextBar({
    required this.text,
    required this.label,
    required this.icon,
    required this.onCancel,
    this.details,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final preview = Text(
      text.trim().split('\n').first,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: p.text, fontSize: 14),
    );
    final details = this.details;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: SurfaceBox(
        surface: Surface.actionBars,
        radius: BorderRadius.circular(14),
        colour: p.field,
        rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
        child: Container(
          height: 40,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14)),
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(icon, size: 16, color: p.muted),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: details == null
                    ? preview
                    : Tooltip(message: details, child: preview),
              ),
              ?action,
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
                onPressed: onCancel,
                icon: Icon(Icons.close_rounded, color: p.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class LaterList extends StatelessWidget {
  final List<LaterLine> lines;
  final ValueChanged<LaterLine> onTap;
  final ValueChanged<LaterLine> onDelete;

  const LaterList({
    super.key,
    required this.lines,
    required this.onTap,
    required this.onDelete,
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
              child: SurfaceBox(
                surface: Surface.chips,
                radius: BorderRadius.circular(14),
                colour: p.field,
                rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
                child: Material(
                  color: Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: InkWell(
                    customBorder: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    onTap: () => onTap(line),
                    child: SizedBox(
                      height: 36,
                      child: Row(
                        children: [
                          const SizedBox(width: 12),
                          Icon(
                            Icons.schedule_rounded,
                            size: 16,
                            color: p.muted,
                          ),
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
                ),
              ),
            ),
        ],
      ),
    );
  }
}
