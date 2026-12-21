/// Reads and writes sealed vault rows. The database owns their transactions.
abstract interface class VaultStore {
  Future<List<Map<String, Object?>>> getVaultKeys();
  Future<void> insertVaultKey(Map<String, Object?> key);
  Future<void> updateVaultKey(String uuid, Map<String, Object?> key);
  Future<List<Map<String, Object?>>> getSecrets();
  Future<void> putSecret({
    required String uuid,
    required String keyId,
    required String sealed,
    required int createdAt,
  });
  Future<void> deleteSecret(String uuid);
  Future<void> mergeVaultKeys({
    required Set<String> from,
    required String into,
    required Map<String, String> resealed,
  });
  Future<void> deleteVault();
}

/// Local settings, including the device's biometric copy of the key.
abstract interface class VaultPreferences {
  Future<({int lockAfter, String? finger, String? fingerKey})> read();
  Future<void> saveFinger(String box, String uuid);
  Future<void> forgetFinger();
  Future<void> setLockAfter(int minutes);
}
