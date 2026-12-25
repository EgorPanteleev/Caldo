import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/subscriptions.dart' show Subscription;
import '../models/project_sources.dart';
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show KeyboardGap;
import '../widgets/screen_header.dart';
import 'agent_form_controls.dart';

/// Subscriptions are saved independently of the chat settings.
class ChatSubscriptionsList extends StatelessWidget {
  final List<Subscription> subs;

  /// Whether the chat's worker watches them: else they are shown, to be
  /// put away, but none is made.
  final bool watched;
  final void Function(Subscription? sub) onOpen;

  const ChatSubscriptionsList({
    super.key,
    required this.subs,
    required this.watched,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AgentFormSection(s.chatSubscriptions),
        for (final sub in subs)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SurfaceBox(
              surface: Surface.panel,
              radius: BorderRadius.circular(12),
              colour: p.field,
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onOpen(sub),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                    child: Row(
                      children: [
                        Icon(Icons.call_merge, size: 18, color: p.muted),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                Agents.instance
                                        .keptSubscription(sub.fromRole ?? '')
                                        ?.name ??
                                    s.chatSubscription,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.text, fontSize: 14.5),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                sub.target ??
                                    (Agents.instance
                                                .chat(sub.chat)
                                                ?.projectId ==
                                            null
                                        ? s.chatSubThisRepo
                                        : s.chatSubAllRepos),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                              Text(
                                sub.error ??
                                    subscriptionEventsLine(s, sub.events),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: sub.error == null
                                      ? p.faint
                                      : AppColors.danger,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right, size: 20, color: p.faint),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (watched)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.add),
              label: Text(s.chatSubscribe),
              onPressed: () => onOpen(null),
            ),
          ),
      ],
    );
  }
}

String _eventName(S s, String event) => switch (event) {
  'pushed' => s.chatSubPushed,
  'closed' => s.chatSubClosed,
  _ => s.chatSubOpened,
};

String subscriptionEventsLine(S s, List<String> events) => [
  for (final e in Subscription.kinds)
    if (events.contains(e)) _eventName(s, e),
].join(' · ');

/// One subscription to the project or a specific repository. A chat's
/// own, or one kept for roles ([KeptSubscription], [SubscriptionScreen.kept]),
/// which has a name too and no chat.
class SubscriptionScreen extends StatefulWidget {
  final String? chat;
  final AgentProject? project;

  /// Null for a new one.
  final Subscription? sub;

  /// Whether it is one kept for roles; [kept] is it, null for a new one.
  final bool forRoles;
  final KeptSubscription? kept;

  const SubscriptionScreen({
    super.key,
    required String this.chat,
    this.project,
    this.sub,
  }) : forRoles = false,
       kept = null;

  const SubscriptionScreen.kept({super.key, this.kept})
    : chat = null,
      project = null,
      sub = null,
      forRoles = true;

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends State<SubscriptionScreen> {
  static const _all = 'all';
  static const _other = 'other';
  late final _choices = widget.project == null
      ? const <String>[]
      : ProjectSources.githubRepositories(widget.project!);
  String? get _saved => widget.sub?.target ?? widget.kept?.target;
  late String _choice = _saved == null
      ? _all
      : _choices
                .where((name) => name.toLowerCase() == _saved!.toLowerCase())
                .firstOrNull ??
            _other;
  late final _repo = TextEditingController(
    text: _choice == _other ? _saved : null,
  );
  late final _note = TextEditingController(
    text: widget.sub?.note ?? widget.kept?.note,
  );
  late final _name = TextEditingController(text: widget.kept?.name)
    ..addListener(() => setState(() {}));
  late final Set<String> _events = {
    ...widget.sub?.events ?? widget.kept?.events ?? ['opened'],
  };

  /// It is there already, to be changed or deleted.
  bool get _made => widget.sub != null || widget.kept != null;
  final _scroll = ScrollController();
  bool _saving = false;
  bool _badRepo = false;

  @override
  void dispose() {
    _scroll.dispose();
    _repo.dispose();
    _note.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final repo = switch (_choice) {
      _all => null,
      _other => Subscription.repoOf(_repo.text),
      _ => _choice.toLowerCase() == _saved?.toLowerCase() ? _saved : _choice,
    };
    if (_choice == _other && repo == null) {
      setState(() => _badRepo = true);
      await _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
      return;
    }
    setState(() {
      _badRepo = false;
      _saving = true;
    });
    final events = [
      for (final e in Subscription.kinds)
        if (_events.contains(e)) e,
    ];
    try {
      if (widget.forRoles) {
        final saved = await Agents.instance.saveKeptSubscription(
          id: widget.kept?.id,
          name: _name.text,
          target: repo,
          events: events,
          note: _note.text,
        );
        if (mounted) Navigator.of(context).pop(saved.id);
        return;
      }
      await Agents.instance.subscribe(
        widget.chat!,
        id: widget.sub?.id,
        repo: repo,
        events: events,
        note: _note.text,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _delete() async {
    if (widget.forRoles) {
      final s = S.of(context);
      final ok = await showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.deleteKeptSubscriptionQuestion),
          content: Text(s.deleteKeptSubscriptionHint),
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
    }
    setState(() => _saving = true);
    try {
      if (widget.forRoles) {
        await Agents.instance.removeKeptSubscription(widget.kept!.id);
      } else {
        await Agents.instance.unsubscribe(widget.sub!.id);
      }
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
    final error = widget.sub?.error;
    return AppScaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(
                title: _made ? s.chatSubscription : s.chatSubscribe,
                showBack: true,
                actions: [
                  if (_made)
                    IconButton(
                      icon: Icon(Icons.delete_outline, color: p.muted),
                      tooltip: s.delete,
                      onPressed: _saving ? null : _delete,
                    ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: DeskGutter(
                builder: (context, gutter) => ListView(
                  controller: _scroll,
                  padding: EdgeInsets.fromLTRB(
                    20 + gutter,
                    4,
                    20 + gutter,
                    24 + KeyboardGap.of(context),
                  ),
                  children: [
                    Text(
                      widget.forRoles ? s.keptSubscriptionHint : s.chatSubHint,
                      style: TextStyle(color: p.muted, fontSize: 13.5),
                    ),
                    if (widget.forRoles) ...[
                      AgentFormSection(s.permissionSetName),
                      AgentFormField(controller: _name),
                    ],
                    AgentFormSection(s.chatSubRepo),
                    SurfaceBox(
                      surface: Surface.panel,
                      radius: BorderRadius.circular(12),
                      colour: p.field,
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        child: RadioGroup<String>(
                          groupValue: _choice,
                          onChanged: (value) {
                            if (value == null) return;
                            setState(() {
                              _choice = value;
                              _badRepo = false;
                            });
                          },
                          child: Column(
                            children: [
                              RadioListTile<String>(
                                value: _all,
                                enabled: !_saving,
                                title: Text(
                                  widget.forRoles || widget.project != null
                                      ? s.chatSubAllRepos
                                      : s.chatSubThisRepo,
                                ),
                              ),
                              for (final name in _choices)
                                RadioListTile<String>(
                                  value: name,
                                  enabled: !_saving,
                                  title: Text(name),
                                ),
                              RadioListTile<String>(
                                value: _other,
                                enabled: !_saving,
                                title: Text(s.chatSubOtherRepo),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_choice == _other) ...[
                      const SizedBox(height: 8),
                      AgentFormField(
                        controller: _repo,
                        hint: s.chatSubRepoHint,
                      ),
                    ],
                    if (_badRepo || error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, left: 4),
                        child: Text(
                          _badRepo ? s.chatSubBadRepo : error!,
                          style: TextStyle(
                            color: AppColors.danger,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    AgentFormSection(s.chatSubWhen),
                    SurfaceBox(
                      surface: Surface.panel,
                      radius: BorderRadius.circular(12),
                      colour: p.field,
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        child: Column(
                          children: [
                            for (final e in Subscription.kinds)
                              CheckboxListTile(
                                title: Text(_eventName(s, e)),
                                value: _events.contains(e),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                onChanged: _saving
                                    ? null
                                    : (selected) => setState(() {
                                        if (selected == true) {
                                          _events.add(e);
                                        } else {
                                          _events.remove(e);
                                        }
                                      }),
                              ),
                          ],
                        ),
                      ),
                    ),
                    AgentFormSection(s.chatSubNote),
                    AgentFormField(
                      controller: _note,
                      hint: s.chatSubNoteHint,
                      lines: 4,
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed:
                            _saving ||
                                _events.isEmpty ||
                                (widget.forRoles && _name.text.trim().isEmpty)
                            ? null
                            : _save,
                        child: Text(_made ? s.save : s.chatSubCreate),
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
