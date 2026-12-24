part of 'agent_catalog_screens.dart';

class _Dot extends StatelessWidget {
  final Color colour;
  final double size;

  const _Dot({required this.colour, required this.size});

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
    ),
  );
}

/// The projects chats are begun in: what a chat is
/// about, told to its agent, and the folders it works on. Asked for in
/// place of choosing a chat's folder by hand, each chat working in a
/// folder of its own ([Workspace] on the worker).
class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({super.key});

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  final _agents = Agents.instance;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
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

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final projects = _agents.projects;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.agentProjects,
                showBack: true,
                actions: [
                  IconButton(
                    icon: Icon(Icons.add, color: p.muted),
                    tooltip: s.newProject,
                    onPressed: () => openProject(context),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: projects.isEmpty
                  ? EmptyState(
                      icon: Icons.workspaces_outlined,
                      title: s.noProjects,
                      message: s.noProjectsHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          16 + gutter,
                          4,
                          16 + gutter,
                          24,
                        ),
                        itemCount: projects.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) =>
                            _ProjectRow(project: projects[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> openProjects(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const ProjectsScreen()));

/// Project [project] to change, or a new one.
Future<void> openProject(BuildContext context, {AgentProject? project}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ProjectScreen(project: project)),
    );

/// A project's name, or a word for one without.
String _projectName(S s, AgentProject project) =>
    project.name.trim().isEmpty ? s.untitledProject : project.name.trim();

/// A project in the list, in its colour.
class _ProjectRow extends StatelessWidget {
  final AgentProject project;

  const _ProjectRow({required this.project});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final colour = agentProjectColour(project);
    final about = [project.instructions, project.context]
        .map((w) => w.trim())
        .firstWhere(
          (w) => w.isNotEmpty,
          orElse: () => project.sources.map(ProjectSources.label).join('  '),
        );
    // A panel, with the project's colour laid over whatever the panels
    // are set to.
    return SurfaceBox(
      surface: Surface.panel,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      child: Material(
        color: colour.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openProject(context, project: project),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: _Dot(colour: colour, size: 10),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _projectName(s, project),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (about.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          about,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted, fontSize: 13),
                        ),
                      ],
                      const SizedBox(height: 4),
                      _InfoSizeLine(
                        text: project.context,
                        onBrief: () => briefProject(context, project),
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

/// One project written or changed: its name, colour, context and folders.
class ProjectScreen extends StatefulWidget {
  /// Null for a new one.
  final AgentProject? project;

  const ProjectScreen({super.key, this.project});

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> {
  final _agents = Agents.instance;
  late final _name = TextEditingController(text: widget.project?.name);
  late final _context = TextEditingController(text: widget.project?.context);
  late final _instructions = TextEditingController(
    text: widget.project?.instructions,
  );
  late final _sources = TextEditingController(
    text: widget.project?.sources.map(ProjectSources.label).join('\n'),
  );

  String? _colour;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    _name.addListener(_changed);
    _sources.addListener(_changed);
    _colour = widget.project?.colour;
    if (widget.project == null) _colour = _freeColour();
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    _name.dispose();
    _context.dispose();
    _instructions.dispose();
    _sources.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The first colour of the palette no project wears yet, so projects are
  /// told apart without choosing.
  String _freeColour() {
    final worn = {
      for (final p in _agents.projects)
        if (p.colour != null) p.colour,
    };
    final free = ListStyle.presets.where((s) => !worn.contains(s.id));
    final pick = free.isNotEmpty
        ? free.first
        : ListStyle.presets[worn.length % ListStyle.presets.length];
    return pick.id;
  }

  /// The other projects naming one of the folders written here.
  List<String> get _sharing {
    final mine = {
      for (final l in _sourceLines)
        if (ProjectSources.legacy(l)) l.replaceAll(RegExp(r'/+$'), ''),
    };
    return [
      for (final other in _agents.projects)
        if (other.id != widget.project?.id &&
            other.sources.any(
              (s) => mine.contains(s.trim().replaceAll(RegExp(r'/+$'), '')),
            ))
          _projectName(S.of(context), other),
    ];
  }

  List<String>? get _parsed => ProjectSources.parse(
    _sources.text,
    previous: widget.project?.sources ?? const [],
  );

  List<String> get _sourceLines => _parsed ?? const [];

  String? _checking;

  Future<void> _folders(AgentWorker w) async {
    final draft = _sources.text;
    setState(() => _checking = w.id);
    await setupProjectFolders(
      context,
      w,
      widget.project!,
      onRemote: (old, remote) {
        if (!mounted || _sources.text != draft) return;
        _sources.text = [
          for (final line in draft.split('\n'))
            line.trim() == old ? remote : line,
        ].join('\n');
      },
    );
    if (mounted) setState(() => _checking = null);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved = await _agents.saveProject(
        id: widget.project?.id,
        name: _name.text.trim(),
        colour: _colour,
        context: _context.text.trim(),
        // Sent only if written, or a server from before refuses the save.
        instructions:
            _instructions.text.trim() ==
                (widget.project?.instructions.trim() ?? '')
            ? null
            : _instructions.text.trim(),
        sources: _sourceLines,
      );
      // Its chats read its info and instructions as they are at each
      // start: those running are started again with them.
      if (widget.project case final was?
          when was.context.trim() != saved.context ||
              was.instructions.trim() != saved.instructions) {
        await _agents.retuneProject(saved.id);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// Everything its chats are told, to read and change; its words changed
  /// there are taken in here, so saving here doesn't put them back.
  Future<void> _delete() async {
    final s = S.of(context);
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.deleteProjectQuestion),
        content: Text(s.deleteProjectHint),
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
    if (ok != true) return;
    await _agents.removeProject(widget.project!.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final project = widget.project;
    final lines = _sourceLines;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: project != null ? s.editProject : s.newProject,
                showBack: true,
                actions: [
                  if (project != null)
                    IconButton(
                      icon: Icon(Icons.delete_outline, color: p.muted),
                      tooltip: s.delete,
                      onPressed: _delete,
                    ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  padding: EdgeInsets.fromLTRB(
                    20 + gutter,
                    4,
                    20 + gutter,
                    24 + KeyboardGap.of(context),
                  ),
                  children: [
                    AgentFormSection(s.projectName),
                    AgentFormField(controller: _name),
                    AgentFormSection(s.projectColour),
                    ColourSelector(
                      value: _colour,
                      onChanged: (id) => setState(() => _colour = id),
                    ),
                    AgentFormSection(s.contextInstructions),
                    AgentFormField(
                      controller: _instructions,
                      hint: s.projectInstructionsHint,
                      lines: 8,
                    ),
                    AgentFormSection(s.contextProject),
                    AgentFormField(
                      controller: _context,
                      hint: s.projectContextHint,
                      lines: 14,
                    ),
                    ListenableBuilder(
                      listenable: _context,
                      builder: (context, _) => Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: _InfoSizeLine(
                          text: _context.text,
                          // Of what is saved: a chat told to brief it
                          // reads the saved info, not this form's.
                          onBrief:
                              widget.project != null &&
                                  _context.text == widget.project!.context
                              ? () => briefProject(context, widget.project!)
                              : null,
                        ),
                      ),
                    ),
                    AgentFormSection(s.projectSources),
                    _ProjectSourcesField(controller: _sources),
                    // A folder has one project's info as its file: the
                    // first's by name, as the worker links it.
                    for (final other in _sharing)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          s.projectFolderShared(other),
                          style: TextStyle(color: p.faint, fontSize: 12.5),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      _parsed == null ? s.invalidSource : s.projectSourcesHint,
                      style: TextStyle(
                        color: _parsed == null
                            ? Theme.of(context).colorScheme.error
                            : p.faint,
                        fontSize: 12.5,
                      ),
                    ),
                    if (project != null &&
                        lines.isNotEmpty &&
                        listEquals(lines, project.sources)) ...[
                      AgentFormSection(s.workerFolders),
                      for (final worker in _agents.workers)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            worker.configured(project)
                                ? Icons.check_circle_outline
                                : Icons.computer,
                          ),
                          title: Text(worker.name),
                          subtitle: worker.online ? null : Text(s.chatOffline),
                          trailing: _checking == worker.id
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.chevron_right),
                          onTap: !worker.online || _checking != null || _saving
                              ? null
                              : () => _folders(worker),
                        ),
                    ],
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed:
                            _saving ||
                                _checking != null ||
                                _parsed == null ||
                                _name.text.trim().isEmpty
                            ? null
                            : _save,
                        child: Text(s.save),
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

class _ProjectSourcesField extends StatelessWidget {
  final TextEditingController controller;

  const _ProjectSourcesField({required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(color: p.text, fontSize: 13.5, letterSpacing: 0);
    return SurfaceBox(
      surface: Surface.field,
      radius: BorderRadius.circular(12),
      colour: p.field,
      child: ScrollConfiguration(
        behavior: const _UnwrappedLines(),
        child: TextField(
          controller: controller,
          minLines: 2,
          maxLines: 4,
          style: style,
          decoration: InputDecoration(
            hint: Text(
              'https://github.com/team/app.git\ngit@gitlab.com:team/api.git\n${S.of(context).chatFolder}',
              softWrap: false,
              style: style.copyWith(color: p.faint),
            ),
            maintainHintSize: false,
            isDense: true,
            filled: false,
            contentPadding: const EdgeInsets.all(12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }
}

// Put the horizontal viewport inside the field's selection gestures.
// Outside, Android's text selection wins the drag before it can scroll.
class _UnwrappedLines extends MaterialScrollBehavior {
  const _UnwrappedLines();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (details.direction != AxisDirection.down) {
      return super.buildScrollbar(context, child, details);
    }
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: IntrinsicWidth(child: child),
        ),
      ),
    );
  }
}
