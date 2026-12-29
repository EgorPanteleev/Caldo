import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/account.dart';
import 'package:caldo/services/caldo_server.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Use the loopback fixture in place of the widget binding's HTTP stub.
class _LocalHttp extends HttpOverrides {}

Map<String, Object> _session({required bool expired}) {
  final expiry = DateTime.now().add(Duration(hours: expired ? -1 : 1));
  final claims = base64Url
      .encode(
        utf8.encode(jsonEncode({'exp': expiry.millisecondsSinceEpoch ~/ 1000})),
      )
      .replaceAll('=', '');
  return {
    'access_token': 'eyJhbGciOiJub25lIn0.$claims.signature',
    'refresh_token': expired ? 'old' : 'fresh',
    'token_type': 'bearer',
    'user': {
      'id': 'me',
      'aud': 'authenticated',
      'email': 'user@caldo.invalid',
      'created_at': '2026-01-01T00:00:00Z',
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('caldo/sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final account = Account.instance;

  Future<Object?> fromWorker(String method) async {
    Object? result;
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method)),
      (reply) => result = channel.codec.decodeEnvelope(reply!),
    );
    return result;
  }

  test('the built-in login server is configured', () {
    expect(Uri.parse(CaldoServer.url).host, isNotEmpty);
    expect(CaldoServer.keyFor(CaldoServer.url), isNotEmpty);
  });

  test(
    'restore, sign out and sign in use Auth only, even with queued jobs',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final address = 'http://127.0.0.1:${server.port}';
      final requests = <String>[];
      server.listen((request) async {
        final grant = request.uri.queryParameters['grant_type'];
        requests.add(request.uri.path + (grant == null ? '' : ' $grant'));
        final body = await utf8.decoder.bind(request).join();
        final response = request.response;
        response.headers.contentType = ContentType.json;
        if (request.uri.path == '/auth/v1/token') {
          final data = jsonDecode(body) as Map;
          if (grant == 'refresh_token') {
            expect(data['refresh_token'], 'old');
          } else {
            expect(data['email'], 'user@caldo.invalid');
            expect(data['password'], 'password');
          }
          response.write(jsonEncode(_session(expired: false)));
        } else if (request.uri.path == '/auth/v1/logout') {
          response.statusCode = HttpStatus.noContent;
        } else {
          response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      SharedPreferences.setMockInitialValues({
        'sync_server': address,
        'sync_session': jsonEncode(_session(expired: true)),
      });
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'foregroundReady' ? true : null;
      });
      addTearDown(() async {
        await fromWorker('retire');
        messenger.setMockMethodCallHandler(channel, null);
        channel.setMethodCallHandler(null);
      });

      // WorkManager may start before the upgraded app has opened.
      expect(await account.syncOnce(), (reached: true, changed: false));
      expect(requests, isEmpty);
      var refreshes = 0;
      await account.enable(
        refreshDates: () async {
          refreshes++;
          return true;
        },
      );
      // Date refresh waits for the foreground session handoff.
      expect(await fromWorker('refreshDates'), isTrue);
      expect(refreshes, 1);
      expect(account.server.value, address);
      expect(account.email.value, 'user@caldo.invalid');
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('sync_session')!)['refresh_token'],
        'fresh',
      );
      expect(Sync.instance.server, isNull);
      await account.signOut();
      expect(account.email.value, isNull);
      expect(prefs.containsKey('sync_session'), isFalse);
      await account.signIn('User', 'password');
      expect(account.email.value, 'user@caldo.invalid');
      expect(prefs.containsKey('sync_session'), isTrue);
      expect(await fromWorker('sync'), isTrue);
      expect(await account.syncOnce(), (reached: true, changed: false));
      expect(await Sync.instance.run(), isFalse);
      expect(account.backupDestination, isNull);
      expect(Sync.instance.server, isNull);
      expect(calls, contains('stop'));
      expect(calls, isNot(contains('keep')));
      expect(requests, [
        '/auth/v1/token refresh_token',
        '/auth/v1/logout',
        '/auth/v1/token password',
      ]);
    }, _LocalHttp()),
  );
}
