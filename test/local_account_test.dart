import 'package:caldo/services/account.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  for (final address in [null, 'http://127.0.0.1:54321']) {
    test(
      'ignore a saved session on the ${address ?? 'default'} server',
      () async {
        SharedPreferences.setMockInitialValues({
          'sync_server': ?address,
          'sync_session': 'previous session',
        });
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          channel.setMethodCallHandler(null);
        });

        // WorkManager can start before the upgraded app has ever opened.
        expect(await account.syncOnce(), (reached: true, changed: false));
        var refreshes = 0;
        await account.enable(
          refreshDates: () async {
            refreshes++;
            return true;
          },
        );
        expect(calls, ['stop']);
        expect(await fromWorker('sync'), isTrue);
        expect(await fromWorker('refreshDates'), isTrue);
        expect(refreshes, 1);
        expect(await Sync.instance.run(), isFalse);
        expect(account.server.value, isNull);
        expect(account.email.value, isNull);
        expect(account.client, isNull);
        expect(Sync.instance.server, isNull);
        await expectLater(
          account.setServer('http://localhost'),
          throwsStateError,
        );
        await expectLater(account.signIn('user', 'password'), throwsStateError);
        await expectLater(
          account.join('code', 'user', 'password'),
          throwsStateError,
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('sync_server'), address);
        expect(prefs.getString('sync_session'), 'previous session');
        expect(calls, ['stop']);
      },
    );
  }
}
