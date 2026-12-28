part of 'agent_catalog_screens.dart';

class WorkersScreen extends StatefulWidget {
  const WorkersScreen({super.key, this.accountId});

  /// A newly added account whose sign-in should be brought into view.
  final String? accountId;

  @override
  State<WorkersScreen> createState() => _WorkersScreenState();
}

class _WorkersScreenState extends State<WorkersScreen> {
  final _agents = Agents.instance;
  final _accountAnchors = <String, GlobalKey>{};
  static const _hiddenKey = 'hiddenAgentAccounts';
  Set<String>? _hidden;
  bool _showWorkers = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_changed);
    _agents.watch();
    _readHidden();
    // An account limit can reset without a new reading.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => _changed());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _agents.removeListener(_changed);
    _agents.unwatch();
    super.dispose();
  }

  void _changed() => setState(() {});

  // Keep the worker's default login and all chat choices intact.
  Future<void> _readHidden() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _hidden = {...?prefs.getStringList(_hiddenKey)});
    if (widget.accountId case final id?) _revealAccount(id);
  }

  Future<void> _setHidden(String id, bool hide) async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final ids = {...?prefs.getStringList(_hiddenKey)};
    if (hide) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    setState(() => _hidden = ids);
    if (!hide) _revealAccount(id);
    await prefs.setStringList(_hiddenKey, ids.toList());
  }

  Future<void> _addAccount() async {
    final id = await openNewAccount(context);
    if (mounted && id != null) setState(() => _revealAccount(id));
  }

  void _revealAccount(String id) {
    final anchor = _accountAnchors.putIfAbsent(id, GlobalKey.new);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (anchor.currentContext case final target?) {
        Scrollable.ensureVisible(target);
      }
    });
  }

  Widget _hiddenAccounts(S s, List<AgentAccount> accounts) => ExpansionTile(
    leading: const Icon(Icons.visibility_off_outlined),
    title: Text(s.hiddenAccounts),
    children: [
      for (final account in accounts)
        ListTile(
          title: Text(
            accountTitle(account),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: accountTitle(account) == _agentLabel(account.agent)
              ? null
              : Text(_agentLabel(account.agent)),
          trailing: IconButton(
            tooltip: s.restore,
            icon: const Icon(Icons.visibility_outlined),
            onPressed: () => _setHidden(account.id, false),
          ),
        ),
    ],
  );

  Widget _accounts(S s, bool canAdd, EdgeInsets padding) {
    final hidden = _hidden;
    if (hidden == null) return const SizedBox.shrink();
    final accountsByWorker = <String, List<AgentAccount>>{};
    final hiddenByWorker = <String, List<AgentAccount>>{};
    for (final account in _agents.accounts) {
      final byWorker = hidden.contains(account.id)
          ? hiddenByWorker
          : accountsByWorker;
      (byWorker[account.workerId] ??= []).add(account);
    }
    final groups = [
      for (final worker in _agents.workers)
        if (accountsByWorker.containsKey(worker.id) ||
            hiddenByWorker.containsKey(worker.id))
          worker,
    ];
    if (groups.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: padding,
          child: canAdd
              ? TextButton.icon(
                  onPressed: _addAccount,
                  icon: const Icon(Icons.add),
                  label: Text(s.addAccount),
                )
              : Text(s.accountsReinstall, textAlign: TextAlign.center),
        ),
      );
    }
    return SingleChildScrollView(
      primary: false,
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final worker in groups)
            Padding(
              key: ValueKey(worker.id),
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _WorkerName(worker),
                  for (final account
                      in accountsByWorker[worker.id] ?? const <AgentAccount>[])
                    Padding(
                      key: _accountAnchors[account.id] ?? ValueKey(account.id),
                      padding: const EdgeInsets.only(top: 6),
                      child: _AccountCard(
                        account: account,
                        worker: worker,
                        onHide: () => _setHidden(account.id, true),
                      ),
                    ),
                  if (hiddenByWorker[worker.id] case final hidden?)
                    _hiddenAccounts(s, hidden),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final canAdd = _accountWorkers(_agents).isNotEmpty;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: _showWorkers ? s.agentWorkers : s.agentAccounts,
                showBack: true,
                actions: [
                  if (_showWorkers || _agents.workers.isEmpty)
                    IconButton(
                      icon: Icon(Icons.add_to_queue, color: p.muted),
                      tooltip: s.workerSetup,
                      onPressed: () => openWorkerSetup(context),
                    ),
                  if (!_showWorkers && canAdd)
                    IconButton(
                      icon: Icon(Icons.add, color: p.muted),
                      tooltip: s.addAccount,
                      onPressed: _addAccount,
                    ),
                ],
              ),
            ),
            DeskColumn(
              child: Island(
                child: IslandRow(
                  children: [
                    IslandTab(
                      icon: AgentIcons.accounts,
                      label: s.agentAccounts,
                      selected: !_showWorkers,
                      onTap: () => setState(() => _showWorkers = false),
                    ),
                    IslandTab(
                      icon: AgentIcons.workers,
                      label: s.agentWorkers,
                      selected: _showWorkers,
                      onTap: () => setState(() => _showWorkers = true),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _agents.workers.isEmpty
                  ? EmptyState(
                      icon: AgentIcons.workers,
                      title: s.agentsNoWorker,
                      message: s.agentsNoWorkerHint,
                    )
                  : DeskGutter(
                      builder: (context, gutter) {
                        final padding = EdgeInsets.fromLTRB(
                          16 + gutter,
                          16,
                          16 + gutter,
                          8,
                        );
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            // Preserve a partly entered sign-in code across tabs.
                            Visibility(
                              visible: !_showWorkers,
                              maintainState: true,
                              child: _accounts(s, canAdd, padding),
                            ),
                            if (_showWorkers)
                              ListView.separated(
                                key: const PageStorageKey('workers'),
                                padding: padding,
                                itemCount: _agents.workers.length,
                                itemBuilder: (_, i) =>
                                    _WorkerCard(worker: _agents.workers[i]),
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                              ),
                          ],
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

class _WorkerName extends StatelessWidget {
  const _WorkerName(this.worker);

  final AgentWorker worker;

  @override
  Widget build(BuildContext context) => Text(
    worker.online
        ? worker.name
        : '${worker.name} · ${S.of(context).chatOffline}',
    style: TextStyle(
      color: AppTheme.of(context).text,
      fontSize: 15,
      fontWeight: FontWeight.w600,
    ),
  );
}

class _WorkerCard extends StatelessWidget {
  const _WorkerCard({required this.worker});

  final AgentWorker worker;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final reading = worker.resources;
    final percent = NumberFormat.percentPattern(s.code);
    String usage(int? value) =>
        value == null ? '—' : percent.format(value / 100);
    final gib = NumberFormat.decimalPatternDigits(
      locale: s.code,
      decimalDigits: 1,
    );
    const bytesPerGib = 1024 * 1024 * 1024;
    final used = reading?.ramUsedBytes;
    final total = reading?.ramTotalBytes;
    final ram = used == null || total == null
        ? '—'
        : '${gib.format(used / bytesPerGib)} / '
              '${gib.format(total / bytesPerGib)} GiB';

    return SurfaceBox(
      surface: Surface.panel,
      radius: BorderRadius.circular(14),
      colour: p.panel,
      rim: BorderSide(color: p.border),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _WorkerName(worker),
            const SizedBox(height: 10),
            Wrap(
              spacing: 24,
              runSpacing: 8,
              children: [
                _ResourceValue(label: 'CPU', value: usage(reading?.cpuPercent)),
                _ResourceValue(label: 'RAM', value: ram),
                _ResourceValue(label: 'GPU', value: usage(reading?.gpuPercent)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ResourceValue extends StatelessWidget {
  const _ResourceValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: p.muted, fontSize: 12)),
        Text(value, style: TextStyle(color: p.text, fontSize: 14)),
      ],
    );
  }
}
