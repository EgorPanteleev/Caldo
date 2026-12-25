import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo_worker/caldo_chat.dart' show ChatInput;

/// After writing to the socket, silence is ambiguous. Never retry that
/// command through the inbox, even if the local connection has gone away.
class LocalDeliveryUnconfirmed implements Exception {
  const LocalDeliveryUnconfirmed();
}

class LocalConnection {
  LocalConnection._(this._socket, this._resize) {
    unawaited(_socket.done.catchError((_) {}));
    _socket.setOption(SocketOption.tcpNoDelay, true);
    _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _receive,
          onDone: close,
          onError: (Object _) => close(),
          cancelOnError: true,
        );
  }

  final SecureSocket _socket;
  final bool _resize;
  final _ready = Completer<bool>();
  final _lastHeard = Stopwatch()..start();
  bool _closed = false;
  int _seq = 0;
  Completer<bool>? _reply;
  void Function(Map<String, dynamic>)? output;
  bool get busy => _reply != null;
  bool get alive =>
      !_closed && _lastHeard.elapsed < const Duration(seconds: 25);

  /// Discovery is accepted only from the private chat channel. Try the
  /// loopback address first and only dial literal private IPv4 addresses.
  static Future<LocalConnection?> connect(
    Map offer, {
    required bool Function() current,
  }) async {
    final pin = offer['certificate'];
    final ticket = offer['ticket'];
    final endpoints = offer['endpoints'];
    if (pin is! String ||
        pin.isEmpty ||
        pin.length > 4096 ||
        ticket is! String ||
        !RegExp(r'^[0-9a-f-]{36}$').hasMatch(ticket) ||
        endpoints is! List) {
      return null;
    }
    const timeout = Duration(milliseconds: 650);
    for (final endpoint in endpoints.take(6)) {
      if (!current()) return null;
      if (endpoint is! Map) continue;
      final ip = endpoint['ip'], port = endpoint['port'];
      if (ip is! String || port is! int || port < 1024 || port > 65535) {
        continue;
      }
      final address = InternetAddress.tryParse(ip);
      if (address == null || !_local(address)) continue;
      SecureSocket? socket;
      LocalConnection? peer;
      try {
        bool pinned(X509Certificate certificate) =>
            base64Encode(certificate.der) == pin;
        final task = await SecureSocket.startConnect(
          address,
          port,
          context: SecurityContext(withTrustedRoots: false),
          onBadCertificate: pinned,
        );
        // Bound both TCP and TLS, even if a different device has the
        // offered address and accepts TCP without answering the handshake.
        socket = await task.socket.timeout(
          timeout,
          onTimeout: () {
            task.cancel();
            unawaited(
              task.socket.then(
                (socket) => socket.destroy(),
                onError: (Object _) {},
              ),
            );
            throw TimeoutException('Local connection');
          },
        );
        final certificate = socket.peerCertificate;
        if (certificate != null && pinned(certificate) && current()) {
          peer = LocalConnection._(socket, offer['resize'] == true);
          socket.writeln(ticket);
          if (await peer._ready.future.timeout(timeout)) return peer;
        }
      } catch (_) {
        // A different interface may still be reachable.
      }
      peer?.close();
      socket?.destroy();
    }
    return null;
  }

  static bool _local(InternetAddress address) {
    if (address.type != InternetAddressType.IPv4) return false;
    final b = address.rawAddress;
    return address.address == '127.0.0.1' ||
        b[0] == 10 ||
        b[0] == 172 && b[1] >= 16 && b[1] < 32 ||
        b[0] == 192 && b[1] == 168;
  }

  void _receive(String frame) {
    if (_closed) return;
    _lastHeard.reset();
    if (!_ready.isCompleted) {
      _ready.complete(frame == 'ready');
      return;
    }
    if (frame == 'pong') return;
    try {
      final message = jsonDecode(frame) as Map;
      if (message['out'] case final Map<String, dynamic> piece) {
        output?.call(piece);
        return;
      }
      final accepted = message['accepted'];
      final reply = _reply;
      if (message['seq'] == _seq &&
          accepted is bool &&
          reply != null &&
          !reply.isCompleted) {
        reply.complete(accepted);
        return;
      }
    } catch (_) {
      // An unreadable reply cannot establish whether a command ran.
    }
    close();
  }

  void ping() {
    try {
      if (alive) _socket.writeln('ping');
    } catch (_) {
      close();
    }
  }

  /// ChatSendQueue serializes writes, including the transition to the
  /// cloud inbox. Only an explicit refusal can fall back after this write.
  Future<bool> send(ChatInput input) async {
    if (!alive ||
        input.files.isNotEmpty ||
        input.sender != null ||
        !RegExp(r'^[a-z0-9]{12}$').hasMatch(input.key)) {
      return false;
    }
    final ChatInput(:kind, :data, :cols, :rows) = input;
    if (kind == 'size') {
      // Older workers close on unknown frames, leaving delivery uncertain.
      if (!_resize ||
          data != null ||
          cols == null ||
          cols < 10 ||
          cols > 500 ||
          rows == null ||
          rows < 5 ||
          rows > 300) {
        return false;
      }
    } else if ((kind != 'keys' && kind != 'line') ||
        data == null ||
        data.isEmpty ||
        data.length > 16384 ||
        data.contains('\u0000')) {
      return false;
    }
    if (busy) throw StateError('A previous command is still in flight.');
    final reply = _reply = Completer<bool>();
    try {
      _socket.writeln(
        jsonEncode({
          'seq': ++_seq,
          'key': input.key,
          'kind': kind,
          if (kind == 'size') ...{'cols': cols, 'rows': rows} else 'data': data,
        }),
      );
      return await reply.future.timeout(
        Duration(seconds: kind == 'line' ? 45 : 3),
      );
    } catch (_) {
      _reply = null;
      close();
      throw const LocalDeliveryUnconfirmed();
    } finally {
      _reply = null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(false);
    final reply = _reply;
    if (reply != null && !reply.isCompleted) {
      reply.completeError(const LocalDeliveryUnconfirmed());
    }
    _socket.destroy();
  }
}
