import 'package:flutter/widgets.dart';

import '../db/database.dart';
import '../l10n/strings.dart';
import '../models/secret.dart';
import '../services/background.dart';
import '../services/sealing.dart';
import '../services/sync.dart';
import '../services/vault_controller.dart';
import '../services/vault_device.dart';
import '../services/vault_preferences.dart';

export '../services/vault_controller.dart' show VaultState;

/// Adapts the vault lifecycle to Flutter observers and view notifications.
class VaultProvider extends ChangeNotifier with WidgetsBindingObserver {
  VaultProvider({AppDatabase? db, VaultDevice? device, Kdf kdf = Kdf.strong}) {
    _controller = VaultController(
      store: db ?? AppDatabase.instance,
      device: device ?? VaultDevice.instance,
      preferences: const SharedVaultPreferences(),
      now: DateTime.now,
      onChanged: notifyListeners,
      hasAccount: () => Sync.instance.server?.account != null,
      syncNow: Sync.instance.waitForRows,
      syncSoon: () => Sync.instance.soon(),
      promptWords: () => {
        'title': S.current.vaultPromptTitle,
        'cancel': S.current.cancel,
      },
      kdf: kdf,
    );
  }

  late final VaultController _controller;
  bool _watching = false;

  static const lockChoices = VaultController.lockChoices;
  static const shortest = VaultController.shortest;

  Kdf get kdf => _controller.kdf;
  VaultState get state => _controller.state;
  List<Secret> get secrets => _controller.secrets;
  int get sealedElsewhere => _controller.sealedElsewhere;
  bool get looking => _controller.looking;
  bool get fingerAvailable => _controller.fingerAvailable;
  bool get fingerOn => _controller.fingerOn;
  int get lockAfter => _controller.lockAfter;
  bool get asking => _controller.asking;

  Future<void> start() {
    if (!_watching) {
      _watching = true;
      WidgetsBinding.instance.addObserver(this);
      Background.changed.addListener(_changedOutside);
    }
    return _controller.start();
  }

  @override
  void dispose() {
    if (_watching) {
      WidgetsBinding.instance.removeObserver(this);
      Background.changed.removeListener(_changedOutside);
    }
    _controller.dispose();
    super.dispose();
  }

  void _changedOutside() => reload();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        _controller.away();
      case AppLifecycleState.resumed:
        _controller.resume();
      default:
    }
  }

  Future<void> reload() => _controller.reload();
  Future<void> create(String password) => _controller.create(password);
  Future<bool> unlock(String password) => _controller.unlock(password);
  Future<void> unlockWithFinger() => _controller.unlockWithFinger();
  Future<void> setFinger(bool on) => _controller.setFinger(on);
  Future<void> setLockAfter(int minutes) => _controller.setLockAfter(minutes);
  Future<bool> changePassword(String current, String next) =>
      _controller.changePassword(current, next);
  void lock() => _controller.lock();
  Future<Secret> save(Secret secret) => _controller.save(secret);
  Future<void> delete(Secret secret) => _controller.delete(secret);
  Future<void> deleteVault() => _controller.deleteVault();
}
