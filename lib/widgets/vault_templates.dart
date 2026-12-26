import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../models/secret.dart';
import 'choice_sheet.dart';

extension VaultTemplate on SecretKind {
  String label(S s) => switch (this) {
    SecretKind.login => s.vaultAccount,
    SecretKind.card => s.vaultCard,
    SecretKind.wifi => s.vaultWifi,
    SecretKind.pin => s.vaultPin,
    SecretKind.note => s.vaultNote,
  };

  IconData get icon => switch (this) {
    SecretKind.login => Icons.key_rounded,
    SecretKind.card => Icons.credit_card_rounded,
    SecretKind.wifi => Icons.wifi_rounded,
    SecretKind.pin => Icons.dialpad_rounded,
    SecretKind.note => Icons.description_outlined,
  };
}

extension VaultLabel on SecretSlot {
  String label(S s) => switch (this) {
    SecretSlot.cardNumber => s.vaultCardNumber,
    SecretSlot.expiry => s.vaultExpiry,
    SecretSlot.securityCode => s.vaultSecurityCode,
    SecretSlot.network => s.vaultNetwork,
    SecretSlot.pin => s.vaultPin,
  };
}

Future<SecretKind?> chooseSecretKind(BuildContext context, SecretKind kind) {
  final s = S.of(context);
  return choose(
    context,
    title: s.vaultType,
    selected: kind,
    options: [
      for (final option in SecretKind.values)
        Option(option, option.label(s), icon: option.icon),
    ],
  );
}
