import 'package:flutter/services.dart';

import '../utils/platform.dart';
import 'desktop.dart';

Future<bool> openPage(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  if (onDesktop) return Desktop.open(url);
  try {
    return await const MethodChannel(
          'caldo/updates',
        ).invokeMethod<bool>('open', {'url': url}) ??
        false;
  } on PlatformException {
    return false;
  }
}
