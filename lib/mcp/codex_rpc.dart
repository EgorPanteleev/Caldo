import 'dart:async';
import 'dart:convert';

class CodexRpcError implements Exception {
  final String message;
  const CodexRpcError(this.message);

  @override
  String toString() => message;
}

class CodexRpcClosed implements Exception {
  const CodexRpcClosed();

  @override
  String toString() => 'Codex app server disconnected.';
}

/// JSON-RPC over line-delimited JSON. The caller owns the process and its
/// timeout policy, whether it is a one-shot probe or a recoverable chat.
class CodexRpc {
  CodexRpc(this._write, {this.onMessage, int firstId = 1}) : _next = firstId;

  final void Function(String) _write;
  final void Function(String method, Object? id, Map params)? onMessage;
  final _pending = <int, Completer<Object?>>{};
  int _next;
  bool _closed = false;

  int takeId() => _next++;

  void advanceTo(int id) {
    if (_next < id) _next = id;
  }

  /// Short-lived quota probes have always pipelined the handshake, even
  /// with servers that only answer the quota request.
  Future<void> initialize({
    Map<String, Object?> extra = const {},
    Duration? timeout,
    bool waitForReply = true,
  }) async {
    final params = {
      'clientInfo': {'name': 'caldo', 'title': 'Caldo', 'version': '1'},
      ...extra,
    };
    if (waitForReply) {
      await request('initialize', params: params, timeout: timeout);
    } else {
      _send(_request(takeId(), 'initialize', params));
    }
    _send({'method': 'initialized'});
  }

  void _send(Map<String, Object?> message) => _write(jsonEncode(message));

  static Map<String, Object?> _request(
    int id,
    String method,
    Map<String, Object?>? params,
  ) => {'id': id, 'method': method, 'params': ?params};

  Future<Object?> request(
    String method, {
    Map<String, Object?>? params,
    Duration? timeout,
  }) {
    if (_closed) return Future.error(const CodexRpcClosed());
    final id = takeId();
    final pending = _pending[id] = Completer<Object?>();
    final reply = timeout == null
        ? pending.future
        : pending.future.timeout(
            timeout,
            onTimeout: () =>
                throw TimeoutException('Codex did not answer $method', timeout),
          );
    try {
      _send(_request(id, method, params));
    } catch (error, stack) {
      pending.completeError(error, stack);
    }
    return reply.whenComplete(() => _pending.remove(id));
  }

  StreamSubscription<String> listen(Stream<List<int>> output) => output
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(takeLine, onError: (Object _) => close(), onDone: close);

  void takeLine(String line) {
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (message is Map) take(message);
  }

  void take(Map message) {
    final id = message['id'];
    final method = message['method'];
    if (method != null) {
      if (method is String) {
        final params = message['params'];
        onMessage?.call(method, id, params is Map ? params : const {});
      }
      return;
    }
    final pending = _pending.remove(id);
    if (pending == null) return;
    if (message['error'] case final Map error) {
      pending.completeError(CodexRpcError('${error['message']}'));
    } else {
      pending.complete(message['result']);
    }
  }

  void close() {
    _closed = true;
    for (final pending in _pending.values) {
      pending.completeError(const CodexRpcClosed());
    }
    _pending.clear();
  }
}
