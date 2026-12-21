import 'package:shared_preferences/shared_preferences.dart';

import 'vault_storage.dart';

/// The vault's existing device-local preference keys.
class SharedVaultPreferences implements VaultPreferences {
  const SharedVaultPreferences();

  static const _lockAfter = 'vault_lock_after';
  static const _finger = 'vault_finger';
  static const _fingerKey = 'vault_finger_key';

  @override
  Future<({int lockAfter, String? finger, String? fingerKey})> read() async {
    final prefs = await SharedPreferences.getInstance();
    return (
      lockAfter: prefs.getInt(_lockAfter) ?? 1,
      finger: prefs.getString(_finger),
      fingerKey: prefs.getString(_fingerKey),
    );
  }

  @override
  Future<void> saveFinger(String box, String uuid) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_finger, box);
    await prefs.setString(_fingerKey, uuid);
  }

  @override
  Future<void> forgetFinger() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_finger);
    await prefs.remove(_fingerKey);
  }

  @override
  Future<void> setLockAfter(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_lockAfter, minutes);
  }
}
