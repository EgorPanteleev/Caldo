part of 'agent_catalog_screens.dart';

/// What Claude may do in every chat without asking (`agent_allows`):
/// Claude Code's own allow rules, kept on the server and given to each
/// Claude chat as it starts (`lib/mcp/allows.dart`). Most come from the
/// Allow under a command its auto mode refused; here they are read,
/// added and taken back.
class AllowsScreen extends StatefulWidget {
  const AllowsScreen({super.key});

  @override
  State<AllowsScreen> createState() => _AllowsScreenState();
}

class _AllowsScreenState extends State<AllowsScreen> {
  final _agents = Agents.instance;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    unawaited(_agents.loadAllows());
  }

  @override
  void dispose() {
    _agents.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    final rule = await showAllowSheet(context, rule: 'Bash()');
    if (rule == null) return;
    await _guarded(() => _agents.allow(rule));
  }

  Future<void> _guarded(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final allows = _agents.allows;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: s.allowedCommands,
                showBack: true,
                actions: [
                  IconButton(
                    icon: Icon(Icons.add, color: p.muted),
                    tooltip: s.allowCommand,
                    onPressed: _add,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: allows.isEmpty
                  ? EmptyState(
                      icon: Icons.verified_user_outlined,
                      title: s.noAllows,
                      message: s.noAllowsHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) => ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          16 + gutter,
                          4,
                          16 + gutter,
                          24,
                        ),
                        itemCount: allows.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) => _AllowRow(
                          rule: allows[i],
                          onRemove: () =>
                              _guarded(() => _agents.disallow(allows[i])),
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

Future<void> openAllows(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const AllowsScreen()));

class _AllowRow extends StatelessWidget {
  final String rule;
  final VoidCallback onRemove;

  const _AllowRow({required this.rule, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return SurfaceBox(
      surface: Surface.panel,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(14)),
        child: Row(
          children: [
            Expanded(
              child: SelectableText(
                rule,
                style: TextStyle(
                  color: p.text,
                  fontFamily: MarkdownText.mono,
                  fontSize: 13,
                ),
              ),
            ),
            IconButton(
              icon: Icon(Icons.close_rounded, color: p.muted, size: 20),
              tooltip: S.of(context).delete,
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// The rule to allow, [rule] as offered, edited by the user; null if
/// they chose not to. [refused] is the command the chat was refused, shown
/// above it, and says the chat is told to try again.
Future<String?> showAllowSheet(
  BuildContext context, {
  required String rule,
  String? refused,
}) => showAppSheet<String>(
  context,
  child: _AllowSheet(rule: rule, refused: refused),
);

class _AllowSheet extends StatefulWidget {
  final String rule;
  final String? refused;

  const _AllowSheet({required this.rule, this.refused});

  @override
  State<_AllowSheet> createState() => _AllowSheetState();
}

class _AllowSheetState extends State<_AllowSheet> {
  late final _rule = TextEditingController(text: widget.rule);

  @override
  void initState() {
    super.initState();
    _rule.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _rule.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final refused = widget.refused?.trim() ?? '';
    final rule = _rule.text.trim();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.allowTitle,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (refused.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                refused,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.muted,
                  fontFamily: MarkdownText.mono,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 14),
            SurfaceBox(
              surface: Surface.field,
              radius: BorderRadius.circular(12),
              colour: p.field,
              child: TextField(
                controller: _rule,
                autofocus: refused.isEmpty,
                style: TextStyle(
                  color: p.text,
                  fontFamily: MarkdownText.mono,
                  fontSize: 14,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,

                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              refused.isEmpty ? s.allowHint : s.allowRefusedHint,
              style: TextStyle(color: p.muted, fontSize: 12.5, height: 1.35),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                SheetAction(
                  label: s.cancel,
                  onTap: () => Navigator.of(context).pop(),
                ),
                SheetAction(
                  label: s.allow,
                  onTap: () {
                    if (rule.isNotEmpty && rule != 'Bash()') {
                      Navigator.of(context).pop(rule);
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
