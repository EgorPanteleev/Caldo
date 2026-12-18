import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../services/caldo_server.dart';
import 'transcript_writer.dart';

final _tokenShape = RegExp(r'^[0-9a-f]{64}$');
final workerIdShape = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

class ScopedWorkerFailure implements TranscriptWriteFailure {
  final String message;
  @override
  final bool permanent;

  const ScopedWorkerFailure(this.message, {this.permanent = false});

  @override
  String toString() => message;
}

/// Separate from worker.json and the account session: never sent to the
/// agent, printed by the CLI, or exported by a Caldo tool.
class WorkerCredentialFile {
  final Directory directory;

  WorkerCredentialFile(String config)
    : directory = Directory('$config/worker-access');

  File get _file => File('${directory.path}/credential.json');

  WorkerCredential? read() {
    try {
      final type = FileSystemEntity.typeSync(_file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return null;
      if (type != FileSystemEntityType.file ||
          _file.statSync().mode & 0x3f != 0 ||
          FileSystemEntity.typeSync(directory.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          directory.statSync().mode & 0x3f != 0) {
        throw const FormatException();
      }
      final data = jsonDecode(_file.readAsStringSync()) as Map;
      return WorkerCredential(
        server: data['server'] as String,
        account: data['account'] as String,
        worker: data['worker'] as String,
        token: data['token'] as String?,
      );
    } catch (_) {
      // Parsing and file errors can contain the file's contents.
      throw const ScopedWorkerFailure(
        'The private worker credential cannot be read. Enroll the worker again.',
        permanent: true,
      );
    }
  }

  void write(WorkerCredential credential) {
    try {
      directory.createSync(recursive: true);
      if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      _mode(directory.path, '700');
      // Write the secret only after setting the mode, then publish it whole.
      final stage = directory.createTempSync('.credential-');
      final next = File('${stage.path}/credential.json');
      try {
        next.createSync();
        _mode(next.path, '600');
        next.writeAsStringSync(
          jsonEncode({
            'server': credential.server,
            'account': credential.account,
            'worker': credential.worker,
            'token': credential._token,
          }),
          flush: true,
        );
        next.renameSync(_file.path);
      } finally {
        if (next.existsSync()) next.deleteSync();
        stage.deleteSync();
      }
    } catch (_) {
      throw const ScopedWorkerFailure(
        'The private worker credential could not be saved.',
        permanent: true,
      );
    }
  }

  static void _mode(String path, String mode) {
    final result = Process.runSync('chmod', [mode, '--', path]);
    if (result.exitCode != 0) throw const FormatException();
  }
}

class WorkerCredential {
  final String server;
  final String account;
  final String worker;
  final String? _token;

  WorkerCredential({
    required this.server,
    required this.account,
    required this.worker,
    required String? token,
  }) : _token = token {
    final url = Uri.tryParse(server);
    final loopback =
        url?.scheme == 'http' &&
        const {'localhost', '127.0.0.1', '::1'}.contains(url?.host);
    if (url == null ||
        (url.scheme != 'https' && !loopback) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      throw const ScopedWorkerFailure(
        'Scoped worker access requires HTTPS or a loopback server.',
        permanent: true,
      );
    }
    if (!workerIdShape.hasMatch(account) ||
        !workerIdShape.hasMatch(worker) ||
        (token != null && !_tokenShape.hasMatch(token))) {
      throw const ScopedWorkerFailure(
        'Invalid scoped worker configuration.',
        permanent: true,
      );
    }
  }

  WorkerCredential revoked() => WorkerCredential(
    server: server,
    account: account,
    worker: worker,
    token: null,
  );

  void check({
    required String server,
    required String? account,
    required String worker,
  }) {
    if (this.server != server ||
        this.account != account ||
        this.worker != worker) {
      throw const ScopedWorkerFailure(
        'The worker credential belongs to a different server, account, or worker.',
        permanent: true,
      );
    }
  }
}

typedef ScopedChatStatus = ({String id, String mode, String state});

/// Anonymous PostgREST client for the narrowly scoped Worker RPCs. The user
/// session is never attached, even if it is available on the same machine.
class ScopedWorker {
  final WorkerCredential credential;
  final http.Client _http;
  bool _revoked = false;

  ScopedWorker(this.credential, {http.Client? client})
    : _http = client ?? http.Client();

  bool get revoked => _revoked || credential._token == null;

  Future<void> heartbeat() async {
    final reply = await _call('heartbeat', const {});
    if (reply != credential.worker) {
      _revoked = true;
      throw const ScopedWorkerFailure(
        'The credential identifies a different worker.',
        permanent: true,
      );
    }
  }

  Future<ScopedChatStatus> status(String chat) async {
    final reply = await _call('chat', {'p_chat': chat});
    if (reply case [
      {
        'id': final String id,
        'mode': final String mode,
        'state': final String state,
      },
    ] when id == chat) {
      return (id: id, mode: mode, state: state);
    }
    throw _invalidReply;
  }

  /// The ID and sequence already used by the live transcript are reused on
  /// every retry. The legacy writer never saves the same supported reply.
  Future<int> saveReply(TranscriptRow row) async {
    final reply = await _call('save_reply', {
      'p_chat': row['chat_id'],
      'p_item': row['id'],
      'p_seq': row['seq'],
      'p_text': (row['body'] as Map)['text'],
    });
    if (reply is int && reply >= 0) return reply;
    throw _invalidReply;
  }

  static bool supports(TranscriptRow row) {
    if (row['kind'] != 'text' || row['body'] is! Map) return false;
    final body = row['body'] as Map;
    final text = body['text'];
    return body.length == 1 &&
        text is String &&
        utf8.encode(text).length <= 262144 &&
        row['id'] is String &&
        (row['id'] as String).isNotEmpty &&
        !(row['id'] as String).startsWith('scoped:') &&
        !(row['id'] as String).startsWith('u') &&
        utf8.encode(row['id'] as String).length <= 512;
  }

  static const _invalidReply = ScopedWorkerFailure(
    'The server returned an invalid scoped worker reply.',
  );

  Future<Object?> _call(String name, Map<String, Object?> args) async {
    if (revoked) throw _credentialEnded;
    final key = CaldoServer.keyFor(credential.server);
    final request =
        http.Request(
            'POST',
            Uri.parse('${credential.server}/rest/v1/rpc/scoped_worker_$name'),
          )
          // Never pass a replayable credential through a redirect.
          ..followRedirects = false
          ..headers.addAll({
            'apikey': key,
            'Authorization': 'Bearer $key',
            'Content-Type': 'application/json',
          })
          ..body = jsonEncode({'p_token': credential._token, ...args});
    try {
      return await (() async {
        final response = await http.Response.fromStream(
          await _http.send(request),
        );
        if (response.statusCode >= 200 && response.statusCode < 300) {
          return jsonDecode(response.body);
        }
        // PostgREST often includes the body or request when it describes
        // failures. Only known error codes are allowed out of this boundary.
        final Object? body;
        try {
          body = jsonDecode(response.body);
        } on FormatException {
          throw _requestFailed(response.statusCode);
        }
        if (body is Map && body['code'] == '28000') {
          _revoked = true;
          throw _credentialEnded;
        }
        throw _requestFailed(response.statusCode);
      })().timeout(const Duration(seconds: 15));
    } on ScopedWorkerFailure {
      rethrow;
    } catch (_) {
      throw const ScopedWorkerFailure(
        'The scoped worker request could not finish.',
      );
    }
  }

  static const _credentialEnded = ScopedWorkerFailure(
    'Scoped worker access was revoked. Enroll the worker again.',
    permanent: true,
  );

  static ScopedWorkerFailure _requestFailed(int status) => ScopedWorkerFailure(
    'The server refused a scoped worker request (HTTP $status).',
    permanent: status >= 300 && status < 500 && status != 408 && status != 429,
  );

  void close() => _http.close();
}
