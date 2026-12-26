import 'dart:async';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:caldo_worker/utils/uuid.dart';

import 'local_connection.dart';

/// The live connection belongs to exactly one private channel.
class LocalChat {
  LocalChat({required this.active, required this.request, this.shell = false});

  final bool shell;

  final bool Function() active;
  final void Function(String nonce) request;
  final _output = <void Function(Map<String, dynamic>)>{};
  final _age = Stopwatch();
  LocalConnection? _peer;
  String? _nonce;
  Timer? _timer;
  bool _online = false;
  bool _closed = false;
  bool _queued = false;
  int _attempt = 0;

  void Function() listen(void Function(Map<String, dynamic>) output) {
    _output.add(output);
    return () => _output.remove(output);
  }

  // An early resize or key would invalidate the first offer, and every
  // following key would keep putting discovery off. Give the first join a
  // single window. Retries and subsequent inbox writes never renew it.
  Completer<void>? _opening;
  Timer? _deadline;

  void joining() {
    if (!shell || _closed || _peer?.alive == true || _opening != null) return;
    _opening = Completer<void>();
    _deadline = Timer(const Duration(milliseconds: 650), _opened);
  }

  void _opened() {
    _deadline?.cancel();
    _opening?.complete();
    _opening = null;
  }

  void subscribed(bool online) {
    if (_closed) return;
    _online = online;
    if (online) {
      _attempt = 0;
      _check();
    } else {
      _reset();
    }
  }

  /// A new chat can join its channel before the worker starts listening.
  /// Ask again when it starts instead of waiting for the discovery retry.
  void programStarted() {
    if (!_enabled || _peer?.alive == true) return;
    joining();
    _attempt = 0;
    _check();
  }

  bool get connected => _enabled && _peer?.alive == true;

  bool get _enabled => !_closed && _online && !_queued && active();

  void _again(Duration delay) {
    _timer?.cancel();
    if (!_closed && _online) _timer = Timer(delay, _check);
  }

  void _check() {
    if (!_enabled) {
      _reset();
      if (!_queued) _again(const Duration(seconds: 10));
      return;
    }
    final peer = _peer;
    if (peer != null && peer.alive) {
      peer.ping();
      if (_age.elapsed < const Duration(seconds: 75) || peer.busy) {
        _again(const Duration(seconds: 10));
        return;
      }
    }
    final nonce = _nonce = newUuid();
    request(nonce);
    _again(
      Duration(
        seconds: switch (_attempt++) {
          0 => 2,
          1 => 5,
          _ => 20,
        },
      ),
    );
  }

  Future<void> offer(Map offer) async {
    final nonce = _nonce;
    if (nonce == null || nonce != offer['nonce'] || !_enabled) return;
    _timer?.cancel();
    final peer = await LocalConnection.connect(
      offer,
      current: () => _nonce == nonce && _enabled,
    );
    if (_nonce != nonce || !_enabled) {
      peer?.close();
      return;
    }
    _nonce = null;
    _opened();
    if (peer == null || _peer?.busy == true) {
      peer?.close();
      _again(Duration(seconds: _attempt > 2 ? 60 : 10));
      return;
    }
    _peer?.close();
    _peer = peer;
    _age
      ..reset()
      ..start();
    _attempt = 0;
    peer.output = (piece) {
      if (_enabled && identical(_peer, peer)) {
        for (final output in _output.toList()) {
          output(piece);
        }
      }
    };
    _again(const Duration(seconds: 10));
  }

  /// Invalidate outstanding offers before a cloud write. The next offer
  /// requires a fresh check for earlier commands still in the inbox.
  Future<bool> deliver(ChatInput input, Future<void> Function() enqueue) async {
    final opening = _opening;
    if (opening != null &&
        input.files.isEmpty &&
        input.sender == null &&
        const {'keys', 'size', 'line'}.contains(input.kind)) {
      // Bound the extra wait even when no worker answers. The send queue
      // holds subsequent input in order and can combine the unsent keys.
      await opening.future.timeout(
        const Duration(milliseconds: 350),
        onTimeout: () {},
      );
    }
    final peer = _peer;
    if (_enabled && peer != null) {
      try {
        if (await peer.send(input)) return true;
      } on LocalDeliveryUnconfirmed {
        _reset();
        _again(const Duration(seconds: 2));
        rethrow;
      } finally {
        if (!identical(peer, _peer)) peer.close();
      }
    }
    _queued = true;
    _reset();
    try {
      await enqueue();
    } finally {
      _queued = false;
      _attempt = 0;
      _again(const Duration(milliseconds: 650));
    }
    return false;
  }

  void _reset() {
    _opened();
    _timer?.cancel();
    _nonce = null;
    final peer = _peer;
    _peer = null;
    // Keep an outstanding receipt readable even if the user goes Back.
    if (peer != null && !peer.busy) peer.close();
  }

  void close() {
    _closed = true;
    _output.clear();
    _reset();
  }
}
