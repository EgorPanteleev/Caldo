import 'dart:async';

import 'package:caldo_worker/services/caldo_server.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase/supabase.dart' show AuthException;

import '../l10n/strings.dart';
import '../services/account.dart';
import '../services/worker_pairing.dart';
import '../theme/app_theme.dart';
import '../utils/platform.dart';
import '../widgets/popups.dart';
import '../widgets/surface_places.dart';

void openWorkerSetup(BuildContext context) =>
    showAppDialog<void>(context: context, builder: (_) => const WorkerSetup());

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
    final p = AppTheme.of(context);
    final account = Account.instance;
    final email = account.email.value;
    final name = email == null ? null : Account.nameIn(email);
    return asPopup(
      context,
      Dialog(
        insetPadding: const EdgeInsets.all(16),
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_paired) ...[
                const SizedBox(height: 12),
                Icon(Icons.check_circle_outline, size: 36, color: p.text),
                const SizedBox(height: 12),
                Text(s.workerPaired, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(s.done),
                ),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _invitation == null ? s.workerSetup : s.workerPair,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    CloseButton(color: p.muted),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _invitation == null ? s.workerTrust : s.workerCodeHint,
                  style: TextStyle(color: p.muted, height: 1.4, fontSize: 14),
                ),
                if (_invitation != null && name != null) ...[
                  const SizedBox(height: 12),
                  Text('${s.syncName} · $name'),
                ],
                if (account.server.value case final server?
                    when server != CaldoServer.url) ...[
                  const SizedBox(height: 8),
                  Text(server, style: TextStyle(color: p.muted)),
                ],
                const SizedBox(height: 16),
                if (_invitation case final invitation?)
                  ..._code(s, p, invitation)
                else ...[
                  FieldSurface(
                    child: TextField(
                      controller: _password,
                      autofocus: true,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      enabled: !_busy,
                      scrollPadding: const EdgeInsets.only(bottom: 80),
                      onSubmitted: (_) => _pair(),
                      decoration: InputDecoration(
                        labelText: name == null
                            ? s.syncPassword
                            : s.workerPassword(name),
                        errorText: _error,
                        errorMaxLines: 5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton(
                    onPressed: _busy ? null : _pair,
                    child: Text(_busy ? s.accountSigningIn : s.workerCode),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _code(S s, AppPalette p, WorkerPairing invitation) {
    final left = _seconds.clamp(0, 180);
    final clock = '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}';
    final narrow = MediaQuery.sizeOf(context).width < 360;
    return [
      Semantics(
        liveRegion: true,
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: narrow ? 7 : 10,
          runSpacing: 4,
          children: [
            for (int i = 0; i < invitation.code.length; i += 4)
              Text(
                invitation.code.substring(i, i + 4),
                style: TextStyle(
                  color: p.text,
                  fontSize: narrow ? 18 : 20,
                  letterSpacing: 0,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'JetBrains Mono',
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Text(
        s.workerExpires(clock),
        textAlign: TextAlign.center,
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
      if (!onDesktop) ...[
        const SizedBox(height: 12),
        _BluetoothSend(
          invitation: invitation,
          paired: () {
            if (!identical(_invitation, invitation)) return;
            _timer?.cancel();
            setState(() {
              _invitation = null;
              _paired = true;
            });
          },
        ),
      ],
    ];
  }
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
          Text(s.workerBluetoothHint),
          const SizedBox(height: 12),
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
        if (_computers.isEmpty)
          TextButton.icon(
            onPressed: _busy ? null : _connect,
            icon: const Icon(Icons.bluetooth),
            label: Text(s.workerBluetooth),
          )
        else
          FilledButton(
            onPressed: _busy || _selected == null ? null : _connect,
            child: Text(_busy ? s.chatSending : s.workerSendCode),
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
