import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:caldo_worker/services/caldo_server.dart';
import 'package:pointycastle/export.dart';
import 'package:supabase/supabase.dart';

import 'account.dart';
import 'sealing.dart';

/// The worker knows the random code. The relay sees a lookup digest and
/// an authenticated envelope containing only the new session's refresh token.
class WorkerPairing {
  static const alphabet = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
  final String code;

  WorkerPairing(this.code);

  factory WorkerPairing.generate() {
    final random = Random.secure();
    return WorkerPairing(
      List.generate(20, (_) => alphabet[random.nextInt(32)]).join(),
    );
  }

  Uint8List _digest(String use) =>
      SHA256Digest().process(utf8.encode('caldo-worker-v1/$use/$code'));

  String get locator =>
      _digest('lookup').map((n) => n.toRadixString(16).padLeft(2, '0')).join();

  String seal(String refreshToken) =>
      Sealing.sealText(_digest('key'), refreshToken, bound: locator);

  static Future<WorkerPairing> offer(String password) async {
    final account = Account.instance;
    final client = account.client!;
    final server = account.server.value!;
    return issue(
      client,
      server,
      password,
      () => identical(client, account.client),
    );
  }

  static Future<WorkerPairing> issue(
    SupabaseClient client,
    String server,
    String password,
    bool Function() stillSignedIn,
  ) async {
    final user = client.auth.currentUser!;
    final uri = Uri.parse(server);
    if (uri.scheme != 'https' &&
        !const ['127.0.0.1', 'localhost', '::1'].contains(uri.host)) {
      throw StateError('Pairing requires HTTPS');
    }
    final fresh = SupabaseClient(
      server,
      CaldoServer.keyFor(server),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    final pairing = WorkerPairing.generate();
    try {
      final result = await fresh.auth.signInWithPassword(
        email: user.email!,
        password: password,
      );
      bool current() =>
          stillSignedIn() && client.auth.currentUser?.id == user.id;
      if (!current() || result.user?.id != user.id) {
        throw StateError('Account changed');
      }
      await client.rpc(
        'offer_worker_pairing',
        params: {
          'locator': pairing.locator,
          'envelope': pairing.seal(result.session!.refreshToken!),
        },
      );
      if (!current()) throw StateError('Account changed');
      return pairing;
    } catch (_) {
      if (fresh.auth.currentSession != null) {
        await fresh.auth.signOut(scope: SignOutScope.local);
      }
      rethrow;
    } finally {
      await fresh.dispose();
    }
  }

  Future<void> cancel() async {
    await Account.instance.client?.rpc(
      'cancel_worker_pairing',
      params: {'locator': locator},
    );
  }
}
