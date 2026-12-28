import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase/supabase.dart' show AuthException;

import '../l10n/strings.dart';
import '../services/account.dart';
import '../services/worker_pairing.dart';
import '../theme/app_theme.dart';
import '../utils/platform.dart';
import '../widgets/background_surface.dart';
import '../widgets/desk.dart';
import '../widgets/screen_header.dart';

void openWorkerSetup(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const WorkerSetup()));

const _bluetooth = MethodChannel('caldo/workerBluetooth');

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
  bool _paired = false;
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
    _paired = false;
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
                        const _Command('~/.local/bin/caldo-worker setup'),
                        if (!onDesktop && !_paired) ...[
                          detail(s.workerBluetoothHint),
                          if (_invitation == null)
                            TextButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => _bluetooth
                                        .invokeMethod<void>('settings')
                                        .ignore(),
                              icon: const Icon(Icons.bluetooth),
                              label: Text('Bluetooth · ${s.settings}'),
                            ),
                        ],
                        if (account.email.value case final email?)
                          Text(
                            '${Account.nameIn(email)}  ·  ${account.server.value}',
                          ),
                        const SizedBox(height: 12),
                        if (_paired)
                          Text(s.workerPaired, textAlign: TextAlign.center)
                        else if (_invitation case final invitation?) ...[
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
                          if (!onDesktop)
                            _BluetoothSend(
                              invitation: invitation,
                              paired: () {
                                if (identical(_invitation, invitation)) {
                                  _timer?.cancel();
                                  setState(() {
                                    _invitation = null;
                                    _paired = true;
                                  });
                                }
                              },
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
                        const _Command('~/.local/bin/caldo-worker status'),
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

class _BluetoothSend extends StatefulWidget {
  const _BluetoothSend({required this.invitation, required this.paired});

  final WorkerPairing invitation;
  final VoidCallback paired;

  @override
  State<_BluetoothSend> createState() => _BluetoothSendState();
}

class _BluetoothSendState extends State<_BluetoothSend> {
  Map<String, String> _computers = const {};
  String? _selected;
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    if (_busy) _bluetooth.invokeMethod<void>('cancel').ignore();
    super.dispose();
  }

  Future<void> _connect() async {
    final address = _selected;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (address == null) {
        final devices = await _bluetooth.invokeMapMethod<String, String>(
          'devices',
        );
        _computers = devices ?? const {};
        _failed = _computers.isEmpty;
      } else {
        final paired = await _bluetooth.invokeMethod<bool>('send', {
          'address': address,
          'code': widget.invitation.code,
        });
        if (mounted && paired == true) {
          widget.paired();
        } else {
          _failed = true;
        }
      }
    } on PlatformException {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_computers.isNotEmpty) ...[
          Text(s.workerChooseComputer),
          for (final device in _computers.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                device.value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(device.key),
              selected: device.key == _selected,
              trailing: Icon(
                device.key == _selected
                    ? Icons.check_circle
                    : Icons.circle_outlined,
              ),
              onTap: _busy
                  ? null
                  : () => setState(() {
                      _selected = device.key;
                      _failed = false;
                    }),
            ),
        ],
        if (_failed) Text(s.workerBluetoothFailed),
        FilledButton.icon(
          onPressed: _busy || (_computers.isNotEmpty && _selected == null)
              ? null
              : _connect,
          icon: const Icon(Icons.bluetooth),
          label: Text(
            _selected == null
                ? s.workerBluetooth
                : _busy
                ? s.chatSending
                : s.workerSendCode,
          ),
        ),
        if (_failed || _computers.isNotEmpty)
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    setState(() {
                      _computers = const {};
                      _selected = null;
                      _failed = false;
                    });
                    _bluetooth.invokeMethod<void>('settings').ignore();
                  },
            child: Text('Bluetooth · ${s.settings}'),
          ),
      ],
    );
  }
}
