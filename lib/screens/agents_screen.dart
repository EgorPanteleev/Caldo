import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/models/task.dart' show Attachment;
import '../services/account.dart';
import '../services/agents.dart';
import '../services/chat_message_search.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/scroll_glass.dart';
import '../utils/platform.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/glass.dart';
import '../widgets/islands.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show BarFoot, BarRoom;
import '../widgets/screen_header.dart';
import '../widgets/selection.dart' show Selection;
import '../widgets/settings_panel.dart';
import 'agent_catalog_screens.dart';
import 'agent_chat_widgets.dart';
import 'agent_labels.dart';
import 'agent_manage_header.dart';
import 'agent_routes.dart';
import 'chat_message_results.dart';
import 'new_chat_screen.dart';
import 'worker_setup.dart';
import '../widgets/probe_rows.dart';

export 'agent_catalog_screens.dart';
export 'agent_labels.dart' show agentMark;
export 'agent_routes.dart'
    show chatsTakingFiles, openChat, sendToAgent, sendToAgents;
export 'chat_rows.dart' show fitPermission, permissionName;
export 'chat_screen.dart' show ChatProfileScreen, ChatScreen, LaterList;
export 'chat_terminal.dart' show TermCleaner, TermSwipe;
export 'chat_subscriptions.dart' show SubscriptionScreen;
export 'new_chat_screen.dart' show NewChatScreen;

enum _ChatAction { newChat, subchat, pin, mute, delete }

const agentsDividerKey = Key('agents-pane-divider');

/// Chats with agents — Claude, Codex, a model of the user's own, a shell —
/// each run in a terminal on one of the user's computers (a worker,
/// `caldo-mcp watch`) and watched and typed into here.
///
/// Asked for as "a separate tab, like chats": a list of chats, a form to
/// start one choosing the computer, the agent, its model, effort, folder,
/// plugins and skills, and the terminal itself to write in. A task handed
/// to a Claude model is done as one of these chats, and listed here too.
class AgentsScreen extends StatefulWidget {
  /// Whether this is the screen on show: the chats are read, and heard
  /// changing, only while it is.
  final ValueListenable<bool>? shown;

  /// The desktop shell's gap beside the sidebar, inside the chat list pane.
  final double sidebarGap;

  const AgentsScreen({super.key, this.shown, this.sidebarGap = 0});

  @override
  AgentsScreenState createState() => AgentsScreenState();
}

class AgentsScreenState extends State<AgentsScreen> {
  final _agents = Agents.instance;
  bool _watching = false;
  late final AppLifecycleListener _lifecycle;

  void _prepareShells() {
    final state = WidgetsBinding.instance.lifecycleState;
    final shown =
        _watching &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached;
    _agents.prepareShells(shown ? _visible?.shells ?? const [] : const []);
  }

  final _chatPane = GlobalKey<NavigatorState>();
  final _chatListScroll = ScrollController();
  late final _chatRoutes = _ChatPaneRoutes(_topChatRoute);
  String? _openedChat;

  // Keep the user's choice while the chat or the window size changes.
  double? _chatListWidth;
  static const _dividerWidth = 8.0;
  static const _minChatListWidth = 240.0;
  static const _minConversationWidth = 380.0;

  /// The chats picked out to be pinned, stopped or deleted together, in the
  /// order they were picked. A long press picks the first; while any are,
  /// a tap picks or puts back, and the head gives its place to what can be
  /// done with them.
  final _picked = <String>{};

  bool _picking() => _picked.isNotEmpty;

  /// The project whose chats alone are listed; null for every chat.
  String? _only;

  /// The tab bar's, whose plus starts a new chat here.
  BarFoot? _foot;

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searching = false;
  String _query = '';
  ChatMessageSearch? _messages;
  int _openRequest = 0;

  ChatMessageResults? _messageRows(String? project) {
    final previous = _messages;
    if (previous != null &&
        (previous.query != _query ||
            previous.project != project ||
            !_agents.ownsSearch(previous))) {
      previous.dispose();
      _messages = null;
    }
    if (_query.isEmpty) return null;
    final search = _messages ??= _agents.searchMessages(_query, project, () {
      if (mounted) setState(() {});
    });
    if (search == null || _picking()) return null;
    return ChatMessageResults(search, (hit) => _openMessage(search, hit));
  }

  Future<void> _openMessage(ChatMessageSearch search, MessageHit hit) async {
    final request = ++_openRequest;
    bool current() =>
        _agents.ownsSearch(search) && request == _openRequest && !_picking();
    try {
      final chat = await _agents.chatForMessage(search, hit.chat['id']);
      if (!mounted || !current()) return;
      if (chat == null ||
          !chat.talks ||
          (search.project != null && chat.projectId != search.project)) {
        _failed(S.of(context).chatOriginalUnavailable);
        return;
      }
      _searchFocus.unfocus();
      final pane = _chatPane.currentState;
      if (pane != null) {
        _showInPane(pane, chat.id, message: hit.item);
      } else {
        await Navigator.of(
          context,
        ).push(AgentChatRoute(chat.id, message: hit.item));
      }
    } catch (error) {
      if (mounted && current()) _failed(error);
    }
  }

  bool _handlesBack() => _picking() || _searching;

  void searchChats() {
    if (!_agents.signedIn) return;
    setState(() {
      _picked.clear();
      _searching = true;
    });
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    _messages?.dispose();
    _messages = null;
    _searching = false;
    _query = '';
    _searchRows = null;
    _search.clear();
    _searchFocus.unfocus();
  }

  List<Chat>? _familyChats;
  String? _familyProject;
  String _familyQuery = '';
  List<(Chat, int)> _family = const [];
  AgentChatListRows? _visible;
  List<(Chat, String)>? _searchRows;

  AgentChatListRows _rowsOf(String? project) {
    final chats = _agents.chats;
    final changed =
        !identical(_familyChats, chats) || _familyProject != project;
    if (changed) _searchRows = null;
    if (changed || _familyQuery != _query) {
      _familyChats = chats;
      _familyProject = project;
      _familyQuery = _query;
      final scope = project == null
          ? chats
          : chats.where((c) => c.projectId == project);
      if (_query.isEmpty) {
        _family = Chat.families(scope);
      } else {
        // Search the whole project, including folded children. Keep matches
        // flat so no parent can hide a hit or join Select all by accident.
        final rows = _searchRows ??= [
          for (final chat in scope)
            (
              chat,
              [
                chat.name,
                unnamedChatLabel(chat),
                ?chatProjectName(chat),
              ].join('\n').toLowerCase(),
            ),
        ];
        _family = [
          for (final (chat, text) in rows)
            if (text.contains(_query) || chat.id.startsWith(_query)) (chat, 0),
        ];
      }
      _visible = null;
    }
    return _visible ??= AgentChatListRows(_family, _folded);
  }

  /// One project's chats listed, or all again, in either layout.
  void _pickProject(String? id) => setState(() {
    _only = id;
    _picked.clear();
  });

  /// The chats whose subchats are folded away under them, kept on the
  /// device.
  final _folded = <String>{};
  static const _foldedKey = 'agentsFolded';

  Future<void> _readFolds() async {
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getStringList(_foldedKey) ?? const [];
    if (mounted && kept.isNotEmpty) {
      setState(() {
        _folded.addAll(kept);
        _visible = null;
      });
    }
  }

  void _fold(Chat chat) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_folded.remove(chat.id)) _folded.add(chat.id);
      _visible = null;
    });
    // Older families can still be on a page the user hasn't loaded.
    SharedPreferences.getInstance().then(
      (prefs) => prefs.setStringList(_foldedKey, _folded.toList()),
    );
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _prepareShells());
    widget.shown?.addListener(_follow);
    Account.instance.email.addListener(_signedInOrOut);
    _agents.addListener(_changed);
    _agents.taskDrafts.addListener(_draftsChanged);
    Account.instance.server.addListener(_readDrafts);
    _readDrafts();
    Selection.elsewhere.add(_handlesBack);
    _follow();
    _readFolds();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _agents.prepareShells(const []);
    widget.shown?.removeListener(_follow);
    Account.instance.email.removeListener(_signedInOrOut);
    _agents.removeListener(_changed);
    _agents.taskDrafts.removeListener(_draftsChanged);
    Account.instance.server.removeListener(_readDrafts);
    Selection.elsewhere.remove(_handlesBack);
    _messages?.dispose();
    _searchFocus.dispose();
    _search.dispose();
    _foot?.detach(this);
    if (_watching) _agents.unwatch();
    _chatListScroll.dispose();
    super.dispose();
  }

  (List<Chat>, List<AgentProject>, bool, bool, bool, bool, bool)? _lastList;
  List<(String, String, bool)> _lastWorkers = const [];
  List<(String, String, String)> _lastLabels = const [];

  void _changed() {
    if (!mounted) return;
    if (_rememberList()) return;
    setState(() {
      if (_picked.isEmpty) return;
      if (_query.isEmpty) {
        _picked.removeWhere((id) => _agents.chat(id) == null);
      } else {
        // A live rename can remove a selected chat from the results.
        final matches = _rowsOf(_agents.project(_only)?.id);
        _picked.removeWhere((id) => !matches.indices.containsKey(id));
      }
    });
  }

  /// Keep settings and resource samples from invalidating the list.
  bool _rememberList() {
    final list = (
      _agents.chats,
      _agents.projects,
      _agents.loaded,
      _agents.signedIn,
      _agents.loadingOlderChats,
      _agents.recheckingWorkers,
      _agents.hasOlderChats(project: _agents.project(_only)?.id),
    );
    final workers = [for (final w in _agents.workers) (w.id, w.name, w.online)];
    final labels = [
      for (final w in _agents.workers)
        for (final a in w.agents) (w.id, a.id, a.label),
    ];
    final sameLabels =
        listEquals(_lastWorkers, workers) && listEquals(_lastLabels, labels);
    final same = _lastList == list && sameLabels;
    if (_searchRows != null && (_lastList?.$2 != list.$2 || !sameLabels)) {
      _familyChats = null;
    }
    _lastList = list;
    _lastWorkers = workers;
    _lastLabels = labels;
    return same;
  }

  void _follow() {
    final shown = widget.shown?.value ?? true;
    if (shown == _watching) return;
    _watching = shown;
    // Off the tab, what was picked is put down, as tasks' are.
    setState(() {
      if (!shown) {
        _picked.clear();
        _closeSearch();
      }
    });
    shown ? _agents.watch() : _agents.unwatch();
    if (!shown) _agents.prepareShells(const []);
  }

  void _pick(Chat chat) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_picked.remove(chat.id)) _picked.add(chat.id);
    });
  }

  void _drop() => setState(_picked.clear);

  List<Chat> get _pickedChats => _picked.isEmpty
      ? const []
      : [
          for (final c in _agents.chats)
            if (_picked.contains(c.id)) c,
        ];

  /// Something the server refused, said rather than lost: a server
  /// without the pins' column, say, or no connection.
  void _failed(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text('$e')));
  }

  /// Pinned all, unless all are already, which lets them go.
  Future<void> _pin(List<Chat> chats) async {
    final pinned = !chats.every((c) => c.pinned);
    _drop();
    try {
      await _agents.pin([for (final c in chats) c.id], pinned: pinned);
    } catch (e) {
      _failed(e);
    }
  }

  /// Muted all, unless all are already, which lets them be heard again.
  Future<void> _mute(List<Chat> chats) async {
    final muted = !chats.every((c) => c.muted);
    _drop();
    try {
      await _agents.mute([for (final c in chats) c.id], muted: muted);
    } catch (e) {
      _failed(e);
    }
  }

  Future<void> _stopPicked() async {
    final ids = [..._picked];
    _drop();
    try {
      await _agents.stopAll(ids);
    } catch (e) {
      _failed(e);
    }
  }

  Future<void> _delete(List<Chat> chats) async {
    final ok = await confirmChatDeletion(
      context,
      count: chats.length,
      target: onDesktop && chats.length == 1 ? chats.single : null,
    );
    if (ok != true || !mounted) return;
    final ids = [for (final chat in chats) chat.id];
    // Close any affected conversation in the local pane.
    final gone = {
      ...ids,
      for (final id in ids) ..._agents.subchatsOf(id).map((c) => c.id),
    };
    _drop();
    try {
      await _agents.removeAll(ids);
      if (mounted && gone.contains(_openedChat)) {
        _chatPane.currentState?.popUntil(
          (route) => route is! AgentChatRoute || !gone.contains(route.chat),
        );
      }
    } catch (e) {
      _failed(e);
    }
  }

  void _draftsChanged() => setState(() {});

  void _readDrafts() {
    unawaited(
      _agents.taskDrafts.load().catchError((Object _) {
        if (mounted) _failed(S.of(context).offlineTaskError);
      }),
    );
  }

  void _signedInOrOut() {
    if (_searching) setState(_closeSearch);
    _readDrafts();
    if (_openedChat != null) {
      _chatPane.currentState?.popUntil((route) => route.isFirst);
      setState(() => _openedChat = null);
    }
    if (!_watching) setState(() {});
  }

  /// Opens a chat in the wide Agents tab, including one from a notification
  /// that also brings the tab into view.
  void openInPane(String chat) {
    final navigator = _chatPane.currentState;
    if (navigator == null) {
      setState(() => _openedChat = chat);
    } else if (_openedChat == chat) {
      navigator.popUntil(
        (route) =>
            route.isFirst || route is AgentChatRoute && route.chat == chat,
      );
    } else {
      _showInPane(navigator, chat);
    }
  }

  void _showInPane(
    NavigatorState navigator,
    String chat, {
    List<Attachment> files = const [],
    ChatItem? message,
  }) => unawaited(
    navigator.pushAndRemoveUntil(
      AgentChatRoute(chat, files: files, paneRoot: true, message: message),
      (route) => route.isFirst,
    ),
  );

  void _topChatRoute(Route<dynamic> route) {
    if (route is! AgentChatRoute && !route.isFirst) return;
    final chat = route is AgentChatRoute ? route.chat : null;
    if (chat != _openedChat) setState(() => _openedChat = chat);
  }

  Route<void> _emptyChatPane() =>
      MaterialPageRoute<void>(builder: (_) => const SizedBox.expand());

  Widget _detail() => NavigatorPopHandler<void>(
    onPopWithResult: (_) {
      if (!_handlesBack() && !TaskPanel.instance.isOpen) {
        _chatPane.currentState?.maybePop();
      }
    },
    child: LayoutBuilder(
      builder: (context, box) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: box.biggest),
        child: Navigator(
          key: _chatPane,
          observers: [_chatRoutes],
          onGenerateRoute: (_) => _emptyChatPane(),
          onGenerateInitialRoutes: (_, _) => [
            _emptyChatPane(),
            if (_openedChat case final chat?)
              AgentChatRoute(chat, paneRoot: true),
          ],
        ),
      ),
    ),
  );

  bool get _canStart =>
      _agents.signedIn && (_agents.workers.isNotEmpty || _agents.canDraftTask);

  void _new({String? parent, AgentTaskDraft? draft}) {
    if (!_canStart) return;
    // Keep newly saved, unassigned tasks visible from a filtered list.
    final before = _agents.taskDrafts.rows;
    openNewChat(
      context,
      NewChatScreen(
        parent: parent,
        offlineTask: draft,
        showCreatedChat: _showCreatedChat,
      ),
    ).then((_) {
      if (!mounted || _only == null || parent != null) return;
      final latest = _agents.taskDrafts.rows.firstOrNull;
      if (latest != null && !before.contains(latest)) _pickProject(null);
    });
  }

  Future<void> _chatMenu(Chat chat, Offset at) async {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    PopupMenuItem<_ChatAction> item(
      _ChatAction action,
      IconData icon,
      String label, {
      bool enabled = true,
    }) {
      final colour = action == _ChatAction.delete ? AppColors.danger : null;
      return PopupMenuItem(
        value: action,
        enabled: enabled,
        height: 36,
        child: Row(
          children: [
            Icon(icon, size: 17, color: enabled ? colour ?? p.muted : p.faint),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  color: enabled ? colour ?? p.text : p.faint,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final chosen = await showAppMenu<_ChatAction>(
      context: context,
      position: RelativeRect.fromRect(
        overlay.globalToLocal(at) & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        item(
          _ChatAction.newChat,
          Icons.add_rounded,
          s.newChat,
          enabled: _canStart,
        ),
        item(
          _ChatAction.subchat,
          Icons.subdirectory_arrow_right_rounded,
          s.newSubchat,
          enabled: _agents.canStartSubchat(chat),
        ),
        const PopupMenuDivider(height: 9),
        item(
          _ChatAction.pin,
          chat.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          chat.pinned ? s.chatUnpin : s.chatPin,
        ),
        item(
          _ChatAction.mute,
          chat.muted
              ? Icons.notifications_active_outlined
              : Icons.notifications_off_outlined,
          chat.muted ? s.chatUnmute : s.chatMute,
        ),
        item(_ChatAction.delete, Icons.delete_outline_rounded, s.delete),
      ],
    );
    if (!mounted || chosen == null) return;
    final current = _agents.chat(chat.id);
    if (current == null) return;
    switch (chosen) {
      case _ChatAction.newChat:
        _new();
      case _ChatAction.subchat:
        if (_agents.canStartSubchat(current)) _new(parent: current.id);
      case _ChatAction.pin:
        await _pin([chat]);
      case _ChatAction.mute:
        await _mute([chat]);
      case _ChatAction.delete:
        await _delete([current]);
    }
  }

  bool _showCreatedChat(String chat, List<Attachment> files) {
    if (!mounted || !_watching) return false;
    final navigator = _chatPane.currentState;
    // The window can have crossed the breakpoint while the form held the
    // wide layout. In that case the new chat opens full-page with Back to
    // the narrow list.
    if (navigator == null ||
        MediaQuery.sizeOf(context).width < Desk.breakpoint) {
      return false;
    }
    _showInPane(navigator, chat, files: files);
    return true;
  }

  /// The plus floating above the tab bar starts a new chat, as it brings
  /// up the field on Schedule and the calendar; asked for in its place of
  /// the plus at the head's end. It goes while chats are picked out, as it
  /// does while tasks are, and where no chat can be started. Wide, there is
  /// no tab bar, and the head keeps its plus.
  void _lendPlus({required bool lend}) {
    final foot = BarRoom.footOf(context);
    if (foot != _foot) _foot?.detach(this);
    _foot = foot;
    // Both only tell the bar after the frame, so this is safe in build.
    if (lend) {
      foot?.attach(this, open: _new, form: _new, undo: null, selection: null);
    } else {
      foot?.detach(this);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    _rememberList();
    final wide = Desk.wideOf(context);
    final projectRail = wide && _agents.signedIn;
    final listInset = wide
        ? EdgeInsetsDirectional.only(
            start: widget.sidebarGap,
            end: _dividerWidth,
          )
        : EdgeInsetsDirectional.zero;
    _lendPlus(lend: _canStart && !wide && !_handlesBack());
    final only = _agents.project(_only);
    final rows = _rowsOf(only?.id);
    final messages = _messageRows(only?.id);
    final messageCount = messages?.count ?? 0;
    final drafts = only == null && _query.isEmpty
        ? _agents.taskDrafts.rows
        : const <AgentTaskDraft>[];
    if (_watching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _watching) _prepareShells();
      });
    }
    final hasOlder = _agents.hasOlderChats(project: only?.id);
    final Widget body;
    if (!_agents.signedIn) {
      body = _empty(
        Icons.cloud_off_outlined,
        s.agentsSignIn,
        s.agentsSignInHint,
      );
    } else if (!_agents.loaded && drafts.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (drafts.isEmpty &&
        _agents.workers.isEmpty &&
        _agents.chats.isEmpty) {
      body = _empty(
        AgentIcons.workers,
        s.agentsNoWorker,
        s.agentsNoWorkerHint,
        setup: true,
      );
    } else if (drafts.isEmpty &&
        rows.items.isEmpty &&
        !hasOlder &&
        messageCount == 0) {
      body = _query.isNotEmpty
          ? _empty(Icons.search, s.nothingFound, '')
          : only != null
          ? _empty(AgentIcons.projects, s.noChats, s.chatOwnFolderHint)
          : _empty(Icons.terminal_rounded, s.noChats, s.noChatsHint);
    } else {
      final list = ProbeRows.enabled ? ProbeList.builder : GlassList.builder;
      final chats = DeskGutter(
        maxWidth: Desk.column + listInset.horizontal,
        builder: (context, gutter) => list(
          key: _query.isEmpty
              ? const PageStorageKey('agents-list')
              : ValueKey(_query),
          controller: wide ? _chatListScroll : null,
          cacheExtent: ProbeRows.enabled ? 720 : GlassSliver.extentOf(context),
          padding: EdgeInsets.only(
            top: HeadRoom.of(context),
            bottom: BarRoom.of(context) + 16,
          ),
          itemCount:
              drafts.length +
              rows.items.length +
              (hasOlder ? 1 : 0) +
              messageCount,
          findChildIndexCallback: (key) {
            final id = (key as ValueKey<String>).value;
            if (id.startsWith('draft:')) {
              final index = drafts.indexWhere((d) => 'draft:${d.id}' == id);
              return index < 0 ? null : index;
            }
            final index = rows.indices[id];
            return index == null ? null : drafts.length + index;
          },
          itemBuilder: (context, index) {
            if (index < drafts.length) {
              final draft = drafts[index];
              return KeyedSubtree(
                key: ValueKey('draft:${draft.id}'),
                child: GlassRow(
                  replay: true,
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: gutter + listInset.start,
                      end: gutter + listInset.end,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: SettingsRow.compact(
                        icon: Icons.cloud_off_outlined,
                        title: s.offlineTask,
                        value: draft.message,
                        onTap: _picking() ? null : () => _new(draft: draft),
                      ),
                    ),
                  ),
                ),
              );
            }
            final i = index - drafts.length;
            final messageIndex = i - rows.items.length - (hasOlder ? 1 : 0);
            if (messageIndex >= 0) {
              return GlassRow(
                replay: true,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: gutter + listInset.start,
                    end: gutter + listInset.end,
                  ),
                  child: messages!.row(context, messageIndex),
                ),
              );
            }
            if (i == rows.items.length) {
              final loading = _agents.loadingOlderChats;
              return Padding(
                padding: listInset,
                child: Center(
                  child: TextButton.icon(
                    onPressed: loading
                        ? null
                        : () async {
                            try {
                              await _agents.loadOlderChats(project: only?.id);
                            } catch (error) {
                              _failed(error);
                            }
                          },
                    icon: loading
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.expand_more),
                    label: Text(s.loadOlderChats),
                  ),
                ),
              );
            }
            final item = rows.items[i];
            final chat = item.chat;
            final lines = item.lines;
            final inset = EdgeInsetsDirectional.only(
              start: gutter + listInset.start,
              end: gutter + listInset.end,
            );
            final row = ChatListRow(
              chat: chat,
              open: wide && _openedChat == chat.id,
              inset: inset,
              onOpen: wide
                  ? () => openInPane(chat.id)
                  : () => openChat(context, chat.id),
              depth: lines.depth,
              fold: item.descendants == 0
                  ? null
                  : ChatFamilyFold(
                      folded: !lines.opens,
                      count: item.descendants,
                      colour: lines.opens ? null : item.foldColour,
                      onTap: () => _fold(chat),
                    ),
              picking: _picked.isNotEmpty,
              picked: _picked.contains(chat.id),
              onPick: () => _pick(chat),
              onMenu: onDesktop && _picked.isEmpty
                  ? (at) => _chatMenu(chat, at)
                  : null,
            );
            return KeyedSubtree(
              key: ValueKey(chat.id),
              child: GlassRow(
                replay: true,
                child: !lines.draws
                    ? row
                    : Stack(
                        children: [
                          row,
                          PositionedDirectional(
                            start: inset.start + ChatRowShape.side,
                            end: inset.end + ChatRowShape.side,
                            top: 0,
                            bottom: 0,
                            child: IgnorePointer(child: lines),
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      );
      body = wide
          ? _ChatListScrollbar(
              controller: _chatListScroll,
              rightInset: listInset.resolve(Directionality.of(context)).right,
              child: chats,
            )
          : ScrollConfiguration(
              behavior: PhoneScrolling.of(context),
              child: chats,
            );
    }
    final picked = _pickedChats;
    final pickedActions = picked.isEmpty
        ? const <Widget>[]
        : <Widget>[
            if (picked.length < _family.length)
              IconButton(
                icon: Icon(Icons.select_all_rounded, color: p.muted),
                tooltip: s.chatSelectAll,
                onPressed: () => setState(
                  () => _picked.addAll(_family.map((entry) => entry.$1.id)),
                ),
              ),
            if (picked.every((c) => c.pinned))
              IconButton(
                icon: Icon(Icons.push_pin, color: p.muted),
                tooltip: s.chatUnpin,
                onPressed: () => _pin(picked),
              )
            else
              IconButton(
                icon: Icon(Icons.push_pin_outlined, color: p.muted),
                tooltip: s.chatPin,
                onPressed: () => _pin(picked),
              ),
            if (picked.every((c) => c.muted))
              IconButton(
                icon: Icon(Icons.notifications_active_outlined, color: p.muted),
                tooltip: s.chatUnmute,
                onPressed: () => _mute(picked),
              )
            else
              IconButton(
                icon: Icon(Icons.notifications_off_outlined, color: p.muted),
                tooltip: s.chatMute,
                onPressed: () => _mute(picked),
              ),
            if (picked.any((c) => c.live))
              IconButton(
                icon: Icon(Icons.stop_circle_outlined, color: p.muted),
                tooltip: s.chatStop,
                onPressed: _stopPicked,
              ),
            IconButton(
              icon: Icon(Icons.delete_outline_rounded, color: p.muted),
              tooltip: s.delete,
              onPressed: () => _delete(picked),
            ),
            const SizedBox(width: 6),
          ];
    final Widget head;
    if (picked.isNotEmpty) {
      final selection = ScreenHeader(
        title: s.selectedCount(picked.length),
        // Its back arrow is Back's, which puts the picks down.
        showBack: true,
        actions: wide ? const [] : pickedActions,
      );
      head = wide
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                selection,
                Wrap(alignment: WrapAlignment.end, children: pickedActions),
              ],
            )
          : selection;
    } else if (!_agents.signedIn) {
      head = ScreenHeader(title: s.agents, menu: true);
    } else if (_searching) {
      head = ChatSearchHeader(
        controller: _search,
        focus: _searchFocus,
        onChanged: (value) =>
            setState(() => _query = value.trim().toLowerCase()),
        onClose: () => setState(_closeSearch),
      );
    } else {
      head = AgentManageHeader(
        title: s.agents,
        menu: !projectRail,
        add: _canStart && wide ? (label: s.newChat, onTap: _new) : null,
        actions: [
          (Icons.search, s.searchChats, searchChats),
          if (_agents.workers.isNotEmpty)
            (
              AgentIcons.accounts,
              s.agentAccounts,
              () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const WorkersScreen()),
              ),
            ),
        ],
        items: [
          (AgentIcons.projects, s.agentProjects, () => openProjects(context)),
          (AgentIcons.roles, s.agentRoles, () => openRoles(context)),
          if (_agents.signedIn)
            (Icons.add_to_queue, s.workerSetup, () => openWorkerSetup(context)),
        ],
      );
    }
    final list = AppScaffold(
      body: GlassTop(
        fade: 0,
        head: Padding(
          padding: listInset,
          child: DeskColumn(child: head),
        ),
        below: !wide && _agents.signedIn && _agents.projects.isNotEmpty
            ? Padding(
                padding: listInset,
                child: DeskColumn(
                  child: _ProjectTabs(only: only?.id, onPick: _pickProject),
                ),
              )
            : null,
        body: GlassBody(child: Builder(builder: (context) => body)),
      ),
    );
    return PopScope(
      canPop: !_handlesBack(),
      onPopInvokedWithResult: (didPop, _) {
        // Put down a moment later: the shell hears this Back too, and
        // must still see something picked, or it goes to the start screen.
        if (!didPop && picked.isNotEmpty) {
          scheduleMicrotask(() => mounted ? _drop() : null);
        } else if (!didPop && _searching) {
          scheduleMicrotask(() {
            if (mounted) setState(_closeSearch);
          });
        }
      },
      child: wide
          ? LayoutBuilder(
              builder: (context, box) {
                final paneWidth =
                    box.maxWidth - (projectRail ? Desk.sidebar : 0);
                final contentWidth = paneWidth - listInset.start;
                final available = math.max(0.0, contentWidth - _dividerWidth);
                final minList = math.min(_minChatListWidth, available * 0.4);
                final maxList = math.max(
                  minList,
                  available - _minConversationWidth,
                );
                // Size the visible pane, including the two gutters. Leave
                // the extra room on very wide screens to the conversation.
                final defaultWidth =
                    (paneWidth * 0.38).clamp(348.0, 544.0) -
                    listInset.horizontal;
                final listWidth = (_chatListWidth ?? defaultWidth).clamp(
                  minList,
                  maxList,
                );
                final direction = Directionality.of(context);
                final canResize = minList < maxList;
                final divider = MouseRegion(
                  cursor: canResize
                      ? SystemMouseCursors.resizeColumn
                      : MouseCursor.defer,
                  child: GestureDetector(
                    key: agentsDividerKey,
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: canResize
                        ? (event) {
                            final delta = direction == TextDirection.ltr
                                ? event.delta.dx
                                : -event.delta.dx;
                            setState(() {
                              final width = (_chatListWidth ?? defaultWidth)
                                  .clamp(minList, maxList);
                              _chatListWidth = (width + delta).clamp(
                                minList,
                                maxList,
                              );
                            });
                          }
                        : null,
                  ),
                );
                return Row(
                  children: [
                    if (projectRail)
                      _ProjectRail(only: only?.id, onPick: _pickProject),
                    SizedBox(
                      width: listWidth + listInset.horizontal,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          list,
                          // Keep the grab area over the list's trailing edge,
                          // so an open row can reach the conversation pane.
                          PositionedDirectional(
                            end: 0,
                            top: 0,
                            bottom: 0,
                            width: _dividerWidth,
                            child: divider,
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: _watching && _agents.signedIn
                          ? _detail()
                          : const SizedBox.expand(),
                    ),
                  ],
                );
              },
            )
          : list,
    );
  }

  Widget _empty(
    IconData icon,
    String title,
    String message, {
    bool setup = false,
  }) => Builder(
    builder: (context) => Padding(
      padding: EdgeInsets.only(
        top: HeadRoom.of(context),
        bottom: BarRoom.of(context),
      ),
      child: EmptyState(
        icon: icon,
        title: title,
        message: message,
        action: setup
            ? FilledButton.icon(
                onPressed: () => openWorkerSetup(context),
                icon: const Icon(Icons.add),
                label: Text(S.of(context).workerSetup),
              )
            : null,
      ),
    ),
  );
}

class _ChatPaneRoutes extends NavigatorObserver {
  final ValueChanged<Route<dynamic>> onTop;

  _ChatPaneRoutes(this.onTop);

  @override
  void didChangeTop(
    Route<dynamic> topRoute,
    Route<dynamic>? previousTopRoute,
  ) => onTop(topRoute);
}

class _ChatListScrollbar extends StatefulWidget {
  final ScrollController controller;
  final double rightInset;
  final Widget child;

  const _ChatListScrollbar({
    required this.controller,
    required this.rightInset,
    required this.child,
  });

  @override
  State<_ChatListScrollbar> createState() => _ChatListScrollbarState();
}

class _ChatListScrollbarState extends State<_ChatListScrollbar>
    with WidgetsBindingObserver {
  bool _hovered = false;
  bool _focused = false;
  int? _pressedPointer;
  bool _windowActive = true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    _windowActive = state == null || state == AppLifecycleState.resumed;
    binding.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _windowActive = state == AppLifecycleState.resumed);
  }

  void _release(PointerEvent event) {
    if (_pressedPointer == event.pointer) {
      setState(() => _pressedPointer = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final show =
        _windowActive && (_hovered || _focused || _pressedPointer != null);
    final brightGround =
        SurfaceBox.groundColourOf(context).computeLuminance() > 0.179;
    final thumb = brightGround ? Colors.black : Colors.white;
    final theme = ScrollbarTheme.of(context);
    bool usingThumb(Set<WidgetState> states) =>
        states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.dragged);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: Listener(
          // A thumb drag can carry the pointer outside the list before release.
          onPointerDown: (event) =>
              setState(() => _pressedPointer = event.pointer),
          onPointerUp: _release,
          onPointerCancel: _release,
          child: ScrollbarTheme(
            data: theme.copyWith(
              crossAxisMargin: widget.rightInset + (theme.crossAxisMargin ?? 2),
              radius: const Radius.circular(3),
              thickness: WidgetStateProperty.resolveWith(
                (states) => usingThumb(states) ? 6.0 : 4.0,
              ),
              thumbColor: WidgetStateProperty.resolveWith(
                (states) => show
                    ? thumb.withValues(alpha: usingThumb(states) ? 0.72 : 0.62)
                    : Colors.transparent,
              ),
            ),
            child: Scrollbar(
              controller: widget.controller,
              // Keep its metrics ready so hover and focus can show it at once.
              thumbVisibility: true,
              trackVisibility: false,
              interactive: show,
              scrollbarOrientation: ScrollbarOrientation.right,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The wide layout gives the filters their own scrollable column. Keep
/// Edit available even before the first project has been created.
class _ProjectRail extends StatelessWidget {
  final String? only;
  final ValueChanged<String?> onPick;

  const _ProjectRail({required this.only, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final projects = Agents.instance.projects;
    return SizedBox(
      width: Desk.sidebar,
      child: SurfaceBox(
        surface: Surface.sidebar,
        child: Column(
          children: [
            if (DeskMenu.buttonOf(context) case final menu?)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 8),
                child: menu,
              ),
            Expanded(
              child: ListView.builder(
                primary: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: Desk.sidebarInset,
                  vertical: 8,
                ),
                itemCount: projects.length + 2,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return _ProjectButton(
                      icon: AgentIcons.projects,
                      label: s.allGroups,
                      tooltip: s.allProjects,
                      selected: only == null,
                      onTap: () => onPick(null),
                    );
                  }
                  if (index == projects.length + 1) {
                    return _ProjectButton(
                      icon: Icons.edit_outlined,
                      label: s.chatEdit,
                      tooltip: s.editProjects,
                      onTap: () => openProjects(context),
                    );
                  }
                  final project = projects[index - 1];
                  final name = project.name.trim();
                  final selected = only == project.id;
                  return _ProjectButton(
                    icon: selected
                        ? Icons.folder_rounded
                        : Icons.folder_outlined,
                    color: project.colour == null
                        ? p.text
                        : agentProjectColour(project),
                    label: name.isEmpty ? s.untitledProject : name,
                    selected: selected,
                    onTap: () => onPick(project.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectButton extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final String label;
  final String? tooltip;
  final bool? selected;
  final VoidCallback onTap;

  const _ProjectButton({
    required this.icon,
    this.color,
    required this.label,
    this.tooltip,
    this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final active = selected == true;
    final ink = active ? p.text : p.muted;
    const radius = Desk.sidebarRadius;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Stack(
        children: [
          if (active)
            Positioned.fill(
              child: SurfaceBox(
                surface: Surface.islandSelection,
                radius: radius,
                child: const SizedBox.expand(),
              ),
            ),
          Semantics(
            button: true,
            selected: selected,
            child: Tooltip(
              message: tooltip ?? label,
              excludeFromSemantics: true,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: radius,
                  onTap: onTap,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 10,
                    ),
                    child: Column(
                      children: [
                        Icon(icon, size: 23, color: color ?? ink),
                        const SizedBox(height: 4),
                        Text(
                          label,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ink,
                            fontSize: 12,
                            fontWeight: active
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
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

/// The projects as folders under the list's title, as a messenger's are
/// (asked 2026-12-01; in a track as the groups are, 2026-12-09): All, then
/// each project, after a dot in its colour, across the whole track. It
/// floats over the chats off the head's glass ([GlassTop.below]), whole, or
/// frosting them where the track is a glass ([Island.onGround]).
/// Manage opens the project editor separately from filtering.
class _ProjectTabs extends StatelessWidget {
  final String? only;
  final ValueChanged<String?> onPick;

  const _ProjectTabs({required this.only, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    const inset = EdgeInsets.only(top: 2, bottom: 8);
    final tabs = Padding(
      padding: inset,
      child: Island(
        onGround: true,
        child: IslandRow(
          children: [
            IslandTab(
              label: s.allProjects,
              selected: only == null,
              onTap: () => onPick(null),
            ),
            for (final project in Agents.instance.projects)
              IslandTab(
                label: project.name.trim(),
                color: agentProjectColour(project),
                selected: only == project.id,
                onTap: () => onPick(project.id),
              ),
          ],
        ),
      ),
    );

    // GlassTop gives us the space below the title. Only share its copy
    // when the track clears both the navigation pill and the plus.
    return LayoutBuilder(
      builder: (context, box) {
        final space = box.maxHeight - Island.heightOf(context) - inset.vertical;
        final foot = BarRoom.of(context) + BarRoom.plus + BarRoom.plusGap;
        return BackdropGroup(
          backdropKey: space >= foot ? ShellCopy.of(context) : null,
          child: tabs,
        );
      },
    );
  }
}
