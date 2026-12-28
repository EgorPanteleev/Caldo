import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase/supabase.dart' show AuthException;

import '../l10n/strings.dart';
import '../services/account.dart';
import '../services/worker_pairing.dart';
import '../theme/app_theme.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/screen_header.dart';

void openWorkerSetup(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const WorkerSetup()));

class WorkerSetup extends StatefulWidget {
  const WorkerSetup({super.key, this.offer = WorkerPairing.offer});
  final Future<WorkerPairing> Function(String) offer;

  @override
  State<WorkerSetup> createState() => _WorkerSetupState();
}

class _WorkerSetupState extends State<WorkerSetup> {
  final _password = TextEditingController();
  Timer? _timer;
  WorkerPairing? _invitation;
  bool _busy = false;
  String? _error;
  DateTime? _expires;

  @override
  void initState() {
    super.initState();
    Account.instance.email.addListener(_reset);
  }

  @override
  void dispose() {
    Account.instance.email.removeListener(_reset);
    _discard();
    _password.dispose();
    super.dispose();
  }

  void _discard() {
    _timer?.cancel();
    _invitation?.cancel().ignore();
    _invitation = null;
    _password.clear();
  }

  void _reset() => setState(_discard);

  Future<void> _pair() async {
    if (_busy || _password.text.isEmpty) return;
    final s = S.of(context);
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final result = widget.offer(_password.text);
      _password.clear();
      final invitation = await result;
      if (!mounted) {
        invitation.cancel().ignore();
        return;
      }
      _invitation = invitation;
      _expires = DateTime.now().add(const Duration(minutes: 3));
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (timer.tick >= 180 || _seconds <= 0) {
          _reset();
        } else {
          setState(() {});
        }
      });
    } on AuthException catch (error) {
      _error = error.code == 'invalid_credentials'
          ? s.syncBadLogin
          : s.workerPairFailed;
    } catch (_) {
      _error = s.workerPairFailed;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int get _seconds =>
      (_expires!.difference(DateTime.now()).inMilliseconds / 1000).ceil();

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final account = Account.instance;
    final colour = AppTheme.of(context);
    final left = _invitation == null ? 0 : _seconds.clamp(0, 180);
    final clock = '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}';
    Widget step(int number, String title) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10),
      child: Text(
        '$number   $title',
        style: TextStyle(
          color: colour.text,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    Widget detail(String text) => Text(
      text,
      style: TextStyle(color: colour.muted, height: 1.4, fontSize: 14),
    );
    return AppScaffold(
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Column(
          children: [
            DeskColumn(
              child: ScreenHeader(title: s.workerSetup, showBack: true),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        step(1, s.workerInstall),
                        detail(
                          'Git · Dart 3.10.7+ · Python 3 · tmux · systemd · Bubblewrap',
                        ),
                        detail(s.workerRequirements),
                        const _Command(
                          'git clone https://github.com/EgorPanteleev/Caldo-Worker.git\n'
                          'cd Caldo-Worker\ndart pub get --enforce-lockfile\ntool/mcp/install.sh',
                        ),
                        step(2, s.workerPair),
                        detail(s.workerTrust),
                        const _Command('~/.local/bin/caldo-worker pair'),
                        if (account.email.value case final email?)
                          Text(
                            '${Account.nameIn(email)}  ·  ${account.server.value}',
                          ),
                        const SizedBox(height: 12),
                        if (_invitation case final invitation?) ...[
                          Semantics(
                            liveRegion: true,
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                for (int i = 0; i < 20; i += 4)
                                  Text(
                                    invitation.code.substring(i, i + 4),
                                    style: TextStyle(
                                      color: colour.text,
                                      fontSize: 23,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: _reset,
                            child: Text('${s.cancel}  ·  $clock'),
                          ),
                        ] else ...[
                          TextField(
                            controller: _password,
                            obscureText: true,
                            enableSuggestions: false,
                            autocorrect: false,
                            enabled: !_busy,
                            onSubmitted: (_) => _pair(),
                            decoration: InputDecoration(
                              labelText: s.syncPassword,
                              errorText: _error,
                              errorMaxLines: 5,
                            ),
                          ),
                          const SizedBox(height: 10),
                          FilledButton(
                            onPressed: _busy ? null : _pair,
                            child: Text(
                              _busy ? s.accountSigningIn : s.workerCode,
                            ),
                          ),
                        ],
                        step(3, s.workerStart),
                        detail(s.workerCheck),
                        const _Command(
                          '~/.local/bin/caldo-worker start\n~/.local/bin/caldo-worker status',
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

class _Command extends StatelessWidget {
  const _Command(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(vertical: 10),
    decoration: BoxDecoration(
      color: AppTheme.of(context).field,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        const SizedBox(width: 14),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: SelectableText(
              text,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
        ),
        IconButton(
          tooltip: S.of(context).syncCopy,
          icon: const Icon(Icons.copy_rounded, size: 19),
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
        ),
      ],
    ),
  );
}
