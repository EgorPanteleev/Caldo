import 'dart:async';
import 'dart:typed_data';

import 'package:caldo/db/database.dart';
import 'package:caldo/models/secret.dart';
import 'package:caldo/services/sealing.dart';
import 'package:caldo/services/vault_controller.dart';
import 'package:caldo/services/vault_preferences.dart';
import 'package:caldo/services/vault_runtime.dart';
import 'package:caldo/services/vault_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  setUp(resetTestDatabase);

  final db = AppDatabase.instance;
  late VaultController vault;
  late _Device device;
  late _Store store;
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 12, 21);
    store = _Store(db);
    device = _Device();
    vault = VaultController(
      store: store,
      device: device,
      preferences: const SharedVaultPreferences(),
      now: () => now,
      onChanged: () {},
      hasAccount: () => false,
      syncNow: () async {},
      syncSoon: () {},
      promptWords: () => const {'title': 'Open vault', 'cancel': 'Cancel'},
      kdf: Kdf.quick,
    );
    await vault.start();
    await vault.create('test password');
  });

  tearDown(() {
    vault.dispose();
    return db.close();
  });

  test('resume locks at the threshold measured from the first pause', () async {
    await vault.save(const Secret(title: 'Example'));
    vault.away();
    now = now.add(const Duration(seconds: 59));
    vault.resume();
    expect(vault.state, VaultState.open);
    expect(device.clears, 1);

    vault.away();
    now = now.add(const Duration(seconds: 30));
    vault.away();
    now = now.add(const Duration(seconds: 30));
    expect(vault.state, VaultState.open);
    vault.resume();
    expect(vault.state, VaultState.locked);
    expect(vault.secrets, isEmpty);
    expect(device.clears, 2);
  });

  test(
    'biometric prompt pauses are ignored, even with immediate lock',
    () async {
      await vault.setLockAfter(0);
      final prompt = vault.setFinger(true);
      expect(vault.asking, isTrue);
      vault.away();
      vault.resume();
      expect(vault.state, VaultState.open);
      expect(device.clears, 0);

      device.sealed.complete(Uint8List(4));
      await prompt;
      expect(vault.fingerOn, isTrue);
      expect(vault.asking, isFalse);
      vault.away();
      expect(vault.state, VaultState.locked);
    },
  );

  test('a reload waiting for secrets cannot reopen a locked vault', () async {
    await vault.save(const Secret(title: 'Example'));
    await vault.setLockAfter(0);
    final pendingRead = Completer<void>();
    store.beforeSecrets = () {
      pendingRead.complete();
      return store.allowSecrets.future;
    };
    final reload = vault.reload();
    await pendingRead.future;

    vault.away();
    expect(vault.state, VaultState.locked);
    store.allowSecrets.complete();
    await reload;
    expect(vault.state, VaultState.locked);
    expect(vault.secrets, isEmpty);
    expect(vault.sealedElsewhere, 0);
  });

  test(
    'reload clears opened rows and biometric enrollment for deleted keys',
    () async {
      device.sealed.complete(Uint8List(4));
      await vault.setFinger(true);
      await vault.save(const Secret(title: 'Example'));
      await db.deleteVault();
      await vault.reload();
      expect(vault.state, VaultState.none);
      expect(vault.secrets, isEmpty);
      expect(vault.fingerOn, isFalse);
      expect(device.forgets, 1);
      expect((await const SharedVaultPreferences().read()).fingerKey, isNull);
    },
  );
}

class _Device implements VaultRuntime {
  final sealed = Completer<Uint8List>();
  int clears = 0;
  int forgets = 0;

  @override
  Future<bool> fingerAvailable() async => true;

  @override
  Future<Uint8List> sealWithFinger(Uint8List key, Map<String, String> words) =>
      sealed.future;

  @override
  Future<Uint8List> openWithFinger(Uint8List box, Map<String, String> words) =>
      throw UnimplementedError();

  @override
  Future<void> forgetFinger() async => forgets++;

  @override
  Future<void> clearCopied() async => clears++;
}

class _Store implements VaultStore {
  _Store(this.db);

  final AppDatabase db;
  Future<void> Function()? beforeSecrets;
  final allowSecrets = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> getVaultKeys() => db.getVaultKeys();

  @override
  Future<void> insertVaultKey(Map<String, Object?> key) =>
      db.insertVaultKey(key);

  @override
  Future<void> updateVaultKey(String uuid, Map<String, Object?> key) =>
      db.updateVaultKey(uuid, key);

  @override
  Future<List<Map<String, Object?>>> getSecrets() async {
    await beforeSecrets?.call();
    return db.getSecrets();
  }

  @override
  Future<void> putSecret({
    required String uuid,
    required String keyId,
    required String sealed,
    required int createdAt,
  }) => db.putSecret(
    uuid: uuid,
    keyId: keyId,
    sealed: sealed,
    createdAt: createdAt,
  );

  @override
  Future<void> deleteSecret(String uuid) => db.deleteSecret(uuid);

  @override
  Future<void> mergeVaultKeys({
    required Set<String> from,
    required String into,
    required Map<String, String> resealed,
  }) => db.mergeVaultKeys(from: from, into: into, resealed: resealed);

  @override
  Future<void> deleteVault() => db.deleteVault();
}
