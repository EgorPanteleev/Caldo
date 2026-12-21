import 'dart:typed_data';

/// Why a fingerprint did not open the vault.
enum FingerProblem {
  /// Backed out of; nothing to say.
  cancelled,

  /// The phone's fingerprints have changed since it was set up, or the
  /// key was otherwise lost: it is not coming back, and the master password
  /// is needed to set it up again.
  gone,

  /// Anything else — too many tries, no screen lock any more.
  failed,
}

class FingerException implements Exception {
  final FingerProblem problem;
  final String? message;

  const FingerException(this.problem, [this.message]);

  @override
  String toString() => 'FingerException($problem, $message)';
}

/// Platform effects used by the vault lifecycle.
abstract interface class VaultRuntime {
  Future<bool> fingerAvailable();
  Future<Uint8List> sealWithFinger(Uint8List key, Map<String, String> words);
  Future<Uint8List> openWithFinger(Uint8List box, Map<String, String> words);
  Future<void> forgetFinger();
  Future<void> clearCopied();
}
