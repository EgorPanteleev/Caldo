part of 'agents_screen.dart';

Future<void> openChatContext(BuildContext context, Chat chat) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => ChatContextScreen(chat: chat)));

/// A new chat in [project], its first message asking its agent to brief
/// the project's info, the form left to look over before it starts.
Future<void> briefProject(BuildContext context, AgentProject project) {
  final now = Agents.instance.project(project.id) ?? project;
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NewChatScreen(project: now.id, prompt: briefMessage(now)),
    ),
  );
}

/// How big a project's info is, in lines and tokens; past [InfoSize.long]
/// a word that every chat reads it whole, and [onBrief] to have it
/// briefed, where given.
class _InfoSizeLine extends StatelessWidget {
  final String text;
  final VoidCallback? onBrief;

  const _InfoSizeLine({required this.text, this.onBrief});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final size = InfoSize.of(text);
    if (size.isEmpty) return const SizedBox.shrink();
    final long = size.long;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.infoSize(
              '${size.lines}',
              NumberFormat.compact().format(size.tokens),
            ),
            style: TextStyle(
              color: long ? p.text : p.faint,
              fontSize: 12.5,
              fontWeight: long ? FontWeight.w600 : null,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (long) ...[
            const SizedBox(height: 2),
            Text(s.infoLong, style: TextStyle(color: p.muted, fontSize: 12.5)),
            if (onBrief case final onBrief?)
              TextButton.icon(
                onPressed: onBrief,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.compress, size: 18),
                label: Text(s.infoBrief),
              ),
          ],
        ],
      ),
    );
  }
}

/// What a chat is told it knows, from the chat itself (asked for
/// 2026-11-26: "make ability to watch content from chats, not projects
/// tab"): the context of the chats it is part of, read only — changed in
/// that chat, a tap away — then its project's and its own, each to change
/// in place. Two of each (asked 2026-11-27): the user's instructions, and
/// what agents keep — the project's info, the chat's notes. Nothing else:
/// its agent reads no CLAUDE.md or memory files (`quietEnv`), so no files
/// are shown.
class ChatContextScreen extends StatefulWidget {
  final Chat chat;

  const ChatContextScreen({super.key, required this.chat});

  @override
  State<ChatContextScreen> createState() => _ChatContextScreenState();
}

class _ChatContextScreenState extends State<ChatContextScreen> {
  final _agents = Agents.instance;
  bool _importing = false;

  /// The chat as it is now: changed on this page, or from another.
  Chat get _chat => _agents.chat(widget.chat.id) ?? widget.chat;

  /// The chats it is part of, outermost first.
  List<Chat> get _parents {
    final out = <Chat>[];
    final seen = {_chat.id};
    var up = _agents.chat(_chat.parentId ?? '');
    while (up != null && seen.add(up.id)) {
      out.insert(0, up);
      up = _agents.chat(up.parentId ?? '');
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    // Its file may have been edited on a computer since: read as it is.
    unawaited(_agents.loadProjects());
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _edit({
    required String title,
    required String where,
    required String text,
    required Future<void> Function(String text) save,
    bool measured = false,
  }) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _ContextEditor(
        title: title,
        where: where,
        text: text,
        save: save,
        measured: measured,
      ),
    ),
  );

  Future<void> _editProject(AgentProject project, {String? text}) async {
    final s = S.of(context);
    // Begun from the latest words, an agent's edit of a moment ago too.
    await _agents.loadProjects();
    if (!mounted) return;
    final now = _agents.project(project.id) ?? project;
    await _edit(
      title: s.contextProject,
      where: s.contextProjectHint(_projectName(s, now)),
      text: text ?? now.context,
      save: (text) => _agents.setProjectInfo(now, text),
      measured: true,
    );
  }

  /// The project's info begun from the `CLAUDE.md` of each of its folders,
  /// as the chat's computer has them, after what is written already: put
  /// in the editor to look over before it is saved.
  Future<void> _import(AgentProject project) async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _importing = true);
    try {
      final files = await _agents.readContext(_chat.workerId!, project);
      final taken = [
        for (final f in files)
          if (f.kind == 'folder' &&
              f.source != null &&
              f.path.startsWith('${f.source}/') &&
              (f.body?.trim().isNotEmpty ?? false) &&
              // Caldo's own copy of the info, not words to take in.
              !ProjectSync.written(f.body))
            f.body!.trim(),
      ];
      if (!mounted) return;
      if (taken.isEmpty) {
        messenger.showSnackBar(SnackBar(content: Text(s.contextImportNone)));
        return;
      }
      final text = [
        if (project.context.trim().isNotEmpty) project.context.trim(),
        ...taken,
      ].join('\n\n');
      await _editProject(project, text: text);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(e is TimeoutException ? s.contextNoAnswer : '$e'),
        ),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// [_chat]'s agent asked to shorten what it keeps of its start context
  /// — the project's info and its own notes; the instructions are the
  /// user's, never its to change. Said to it in English, as the rest of
  /// what it is told.
  Future<void> _shorten(int tokens, {required bool inProject}) async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final kept = inProject ? 'the project info and your notes' : 'your notes';
    try {
      await _agents.line(
        _chat.id,
        'The context you are told at every start is about $tokens tokens, '
        'which is a lot: every turn reads it whole, and the more there is, '
        'the less of it you heed. Shorten $kept: keep each decision and what '
        'every chat must know, in a line each; drop the story of how it came '
        'to be, what was tried and dropped, and what the code or git '
        'already says. Leave the instructions as they are: they are mine.',
      );
      messenger.showSnackBar(SnackBar(content: Text(s.contextShortenAsked)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final chat = _chat;
    final parents = _parents;
    final project = _agents.project(chat.projectId);
    final online = _agents.worker(chat.workerId)?.online == true;
    final told = _agents.startContextOf(chat);
    final tokens = told == null ? 0 : roughTokens(told);
    int? sizeOf(String words) =>
        words.trim().isEmpty ? null : roughTokens(words);
    Widget hint(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: TextStyle(color: p.faint, fontSize: 12.5)),
    );
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(title: s.chatContext, showBack: true),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.fromLTRB(20 + gutter, 4, 20 + gutter, 24),
                  children: [
                    Text(
                      s.chatContextHint,
                      style: TextStyle(color: p.faint, fontSize: 12.5),
                    ),
                    if (tokens > 0)
                      _StartSize(
                        tokens: tokens,
                        onShorten: chat.workerId == null
                            ? null
                            : () =>
                                  _shorten(tokens, inProject: project != null),
                      ),
                    if (parents.isNotEmpty) ...[
                      _Section(s.contextParents),
                      hint(s.contextParentHint),
                      for (final parent in parents)
                        _ContextTile(
                          title: parent.name.isEmpty
                              ? _lineOf(parent)
                              : parent.name,
                          icon: Icons.subdirectory_arrow_right,
                          trailing: Icons.chevron_right,
                          body: [
                            for (final words in [parent.context, parent.notes])
                              if (words.trim().isNotEmpty) words.trim(),
                          ].join('\n\n'),
                          tokens: sizeOf('${parent.context}${parent.notes}'),
                          empty: s.contextNothing,
                          onTap: () => openChatContext(context, parent),
                        ),
                    ],
                    _Section(s.chatProject),
                    if (project == null)
                      hint(s.contextNoProject)
                    else ...[
                      hint(s.contextInstructionsHint(_projectName(s, project))),
                      _ContextTile(
                        title: s.contextInstructions,
                        icon: Icons.person_outline,
                        body: project.instructions,
                        tokens: sizeOf(project.instructions),
                        empty: s.contextNothing,
                        onTap: () => _edit(
                          title: s.contextInstructions,
                          where: s.contextInstructionsHint(
                            _projectName(s, project),
                          ),
                          text: project.instructions,
                          save: (text) =>
                              _agents.setProjectInstructions(project, text),
                        ),
                      ),
                      const SizedBox(height: 6),
                      hint(s.contextInfoHint(_projectName(s, project))),
                      _ContextTile(
                        title:
                            '${s.contextProject} · '
                            '${_projectName(s, project)}',
                        dot: _projectColour(project),
                        body: project.context,
                        tokens: sizeOf(project.context),
                        empty: s.contextNothing,
                        onTap: () => _editProject(project),
                      ),
                      Wrap(
                        children: [
                          TextButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    ProjectHistoryScreen(project: project),
                              ),
                            ),
                            icon: const Icon(Icons.history, size: 18),
                            label: Text(s.contextHistory),
                          ),
                          if (online && project.sources.isNotEmpty)
                            TextButton.icon(
                              onPressed: _importing
                                  ? null
                                  : () => _import(project),
                              icon: _importing
                                  ? const SizedBox.square(
                                      dimension: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.download_outlined,
                                      size: 18,
                                    ),
                              label: Text(s.contextImport),
                            ),
                        ],
                      ),
                    ],
                    _Section(s.contextOwn),
                    hint(s.contextOwnHint),
                    _ContextTile(
                      title: s.contextInstructions,
                      icon: Icons.person_outline,
                      body: chat.context,
                      tokens: sizeOf(chat.context),
                      empty: s.contextNothing,
                      onTap: () => _edit(
                        title: s.contextInstructions,
                        where: s.contextOwnHint,
                        text: chat.context,
                        save: (text) => _agents.setContext(chat, text),
                      ),
                    ),
                    const SizedBox(height: 6),
                    hint(s.contextNotesHint),
                    _ContextTile(
                      title: s.contextNotes,
                      icon: Icons.edit_note,
                      body: chat.notes,
                      tokens: sizeOf(chat.notes),
                      empty: s.contextNothing,
                      onTap: () => _edit(
                        title: s.contextNotes,
                        where: s.contextNotesHint,
                        text: chat.notes,
                        save: (text) => _agents.setNotes(chat, text),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A project's info as it was, its last versions the latest first (asked
/// 2026-11-26, with its file made two-way: "include history/restore, but
/// make history a bit smaller" — the server keeps 20): who made each, and
/// a tap to read one whole and restore it.
class ProjectHistoryScreen extends StatefulWidget {
  final AgentProject project;

  /// Given in tests, in place of the server's.
  final List<ProjectVersion>? versions;

  const ProjectHistoryScreen({
    super.key,
    required this.project,
    @visibleForTesting this.versions,
  });

  @override
  State<ProjectHistoryScreen> createState() => _ProjectHistoryScreenState();
}

class _ProjectHistoryScreenState extends State<ProjectHistoryScreen> {
  final _agents = Agents.instance;
  List<ProjectVersion>? _versions;
  Object? _failed;

  AgentProject get _project =>
      _agents.project(widget.project.id) ?? widget.project;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    if (widget.versions case final given?) {
      return setState(() => _versions = given);
    }
    try {
      final versions = await _agents.projectVersions(widget.project.id);
      if (mounted) setState(() => _versions = versions);
    } catch (e) {
      if (mounted) setState(() => _failed = e);
    }
  }

  /// The version that is the info now: the latest saved, not an edit kept
  /// aside.
  int? get _current => _versions?.where((v) => !v.unmerged).firstOrNull?.id;

  Future<void> _open(ProjectVersion version) async {
    final restored = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _VersionScreen(
          project: _project,
          version: version,
          current: version.id == _current,
        ),
      ),
    );
    if (restored != true || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(S.of(context).historyRestoredDone(version.version)),
      ),
    );
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final versions = _versions;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(title: s.contextHistory, showBack: true),
            ),
            Expanded(
              child: versions == null
                  ? Center(
                      child: _failed != null
                          ? Text(
                              '$_failed',
                              style: TextStyle(color: p.muted, fontSize: 13),
                            )
                          : const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : versions.isEmpty
                  ? Center(
                      child: Text(
                        s.historyEmpty,
                        style: TextStyle(color: p.faint, fontSize: 13.5),
                      ),
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView(
                        padding: EdgeInsets.fromLTRB(
                          20 + gutter,
                          4,
                          20 + gutter,
                          24,
                        ),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _projectName(s, _project),
                              style: TextStyle(color: p.faint, fontSize: 12.5),
                            ),
                          ),
                          for (final v in versions)
                            _ContextTile(
                              title: '${v.version} · ${_versionBy(s, v)}',
                              icon: v.unmerged
                                  ? Icons.call_split
                                  : Icons.history,
                              trailing: Icons.chevron_right,
                              body: [
                                [
                                  '${Dates.shortDay(v.at)} ${Dates.time(v.at)}',
                                  if (v.id == _current) s.historyNow,
                                  if (v.unmerged) s.historyUnmerged,
                                ].join(' · '),
                                v.context,
                              ].join('\n'),
                              empty: s.contextNothing,
                              onTap: () => _open(v),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Who made [v], as the history names them.
String _versionBy(S s, ProjectVersion v) {
  final by = v.by;
  if (by.startsWith('computer:')) {
    return s.historyByComputer(by.substring('computer:'.length));
  }
  if (by.startsWith('chat:')) {
    final id = by.substring('chat:'.length);
    final chat = Agents.instance.chat(id);
    final name = chat == null
        ? id.substring(0, id.length < 8 ? id.length : 8)
        : chat.name.isEmpty
        ? _lineOf(chat)
        : chat.name;
    return s.historyByChat(name);
  }
  return switch (by) {
    'restore' => s.historyRestored,
    'assistant' => s.historyByAssistant,
    _ => s.historyByApp,
  };
}

/// One version of a project's info, whole, with Restore unless it is the
/// info now. Pops true once restored.
class _VersionScreen extends StatefulWidget {
  final AgentProject project;
  final ProjectVersion version;
  final bool current;

  const _VersionScreen({
    required this.project,
    required this.version,
    required this.current,
  });

  @override
  State<_VersionScreen> createState() => _VersionScreenState();
}

class _VersionScreenState extends State<_VersionScreen> {
  bool _restoring = false;

  Future<void> _restore() async {
    setState(() => _restoring = true);
    try {
      await Agents.instance.restoreProject(widget.project, widget.version);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _restoring = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final v = widget.version;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: '${s.contextHistory} · ${v.version}',
                showBack: true,
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => Padding(
                  padding: EdgeInsets.fromLTRB(20 + gutter, 0, 20 + gutter, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        [
                          _versionBy(s, v),
                          '${Dates.shortDay(v.at)} ${Dates.time(v.at)}',
                          if (widget.current) s.historyNow,
                          if (v.unmerged) s.historyUnmerged,
                        ].join(' · '),
                        style: TextStyle(color: p.faint, fontSize: 12.5),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: SurfaceBox(
                          surface: Surface.field,
                          radius: BorderRadius.circular(12),
                          colour: p.field,
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(14),
                              child: SelectableText(
                                v.context.isEmpty
                                    ? s.contextNothing
                                    : v.context,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 14,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!widget.current) ...[
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 48,
                          child: FilledButton(
                            onPressed: _restoring ? null : _restore,
                            child: Text(s.historyRestore),
                          ),
                        ),
                      ],
                    ],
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

/// A part of a chat's context: whose it is, the start of its words, and a
/// tap to change them, or to go where they are changed.
class _ContextTile extends StatelessWidget {
  final String title;
  final String? body;

  /// Shown in place of the words when there are none.
  final String empty;
  final IconData? icon;
  final Color? dot;
  final IconData trailing;
  final VoidCallback onTap;

  /// About how many tokens its words cost each start, if it has any.
  final int? tokens;

  const _ContextTile({
    required this.title,
    required this.body,
    required this.empty,
    required this.onTap,
    this.tokens,
    this.icon,
    this.dot,
    this.trailing = Icons.edit_outlined,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final words = body?.trim() ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.circular(12),
        colour: p.panel,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (dot case final colour?) ...[
                        _Dot(colour: colour, size: 8),
                        const SizedBox(width: 8),
                      ] else if (icon case final icon?) ...[
                        Icon(icon, size: 15, color: p.muted),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (tokens case final n?) ...[
                        const SizedBox(width: 8),
                        Text(
                          '≈${_tokenCount(n)}',
                          style: TextStyle(
                            color: p.faint,
                            fontSize: 12,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Icon(trailing, size: 15, color: p.faint),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    words.isEmpty ? empty : words,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: words.isEmpty ? p.faint : p.muted,
                      fontSize: 13,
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

/// One part of a chat's context written whole; pops once saved.
class _ContextEditor extends StatefulWidget {
  final String title;

  /// What the words are, and who is told them.
  final String where;
  final String text;
  final Future<void> Function(String text) save;

  /// Whether its size is shown as it is written: a project's info, which
  /// every chat in it reads whole.
  final bool measured;

  const _ContextEditor({
    required this.title,
    required this.where,
    required this.text,
    required this.save,
    this.measured = false,
  });

  @override
  State<_ContextEditor> createState() => _ContextEditorState();
}

class _ContextEditorState extends State<_ContextEditor> {
  late final _text = TextEditingController(text: widget.text);
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(_changed);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.save(_text.text);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return AppScaffold(
      backgroundColor: p.bg,
      // The field ends above the keys by [KeyboardGap] alone.
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(title: widget.title, showBack: true),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => Padding(
                  padding: EdgeInsets.fromLTRB(
                    20 + gutter,
                    0,
                    20 + gutter,
                    16 + KeyboardGap.of(context),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        widget.where,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.faint, fontSize: 12.5),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: SurfaceBox(
                          surface: Surface.field,
                          radius: BorderRadius.circular(12),
                          colour: p.field,
                          child: TextField(
                            controller: _text,
                            expands: true,
                            maxLines: null,
                            textAlignVertical: TextAlignVertical.top,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 14,
                              height: 1.4,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: false,

                              contentPadding: const EdgeInsets.all(14),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.measured) ...[
                        const SizedBox(height: 8),
                        _InfoSizeLine(text: _text.text),
                      ],
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: _saving || _text.text == widget.text
                              ? null
                              : _save,
                          child: Text(s.save),
                        ),
                      ),
                    ],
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

/// "6.2K": tokens as the usage strip tells them.
String _tokenCount(int n) => NumberFormat.compact().format(n);

/// How much a chat is told at every start, all of it together (asked
/// 2026-11-29: "I need to know how big the start context is, to know when
/// I should brief it"); past [bigContext], why that is too much and a way
/// to have it shortened: its own agent, which keeps the info and notes,
/// asked to.
class _StartSize extends StatelessWidget {
  final int tokens;

  /// Null for a chat no computer runs.
  final VoidCallback? onShorten;

  const _StartSize({required this.tokens, this.onShorten});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final big = tokens > bigContext;
    final size = Text(
      s.contextSize('≈${_tokenCount(tokens)}'),
      style: TextStyle(
        color: big ? p.text : p.muted,
        fontSize: 13.5,
        fontWeight: big ? FontWeight.w600 : null,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    if (!big) {
      return Padding(padding: const EdgeInsets.only(top: 10), child: size);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.circular(12),
        colour: p.panel,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.muted.withValues(alpha: 0.5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: p.text),
                  const SizedBox(width: 8),
                  Expanded(child: size),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                s.contextBig,
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
              if (onShorten case final shorten?)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    onPressed: shorten,
                    icon: const Icon(Icons.compress, size: 18),
                    label: Text(s.contextShorten),
                  ),
                ),
              if (onShorten == null) const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
