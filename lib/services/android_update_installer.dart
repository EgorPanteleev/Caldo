import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;

import '../l10n/strings.dart';
import 'release_catalog.dart';

/// Android DownloadManager transfers and installer confirmation.
abstract final class AndroidUpdateInstaller {
  static const _channel = MethodChannel('caldo/updates');
  static const _downloads = MethodChannel('caldo/update-download');
  static const _downloadPoll = Duration(milliseconds: 500);

  static Future<({int id, String? savedUpdate})?> current() async {
    final saved = await _downloads.invokeMapMethod<String, Object?>('current');
    return saved == null
        ? null
        : (id: saved['id'] as int, savedUpdate: saved['update'] as String?);
  }

  static Future<void> clear(int downloadId) =>
      _downloads.invokeMethod<void>('clear', {'id': downloadId});

  static Future<bool> install(
    Update update, {
    required String savedUpdate,
    required void Function(double) onProgress,
    int? downloadId,
  }) async {
    onProgress(0);
    String? path;
    if (downloadId == null) {
      final started = (await _downloads.invokeMapMethod<String, Object?>(
        'begin',
        {
          'version': update.version,
          'url': '${update.file}',
          'update': savedUpdate,
        },
      ))!;
      path = started['path'] as String?;
      downloadId = started['id'] as int?;
    }
    while (path == null) {
      await _waitForForeground();
      final status = (await _downloads.invokeMapMethod<String, Object?>(
        'status',
        {'id': downloadId!},
      ))!;
      path = status['path'] as String?;
      if (path == null) {
        onProgress((status['progress'] as num).toDouble());
        await Future<void>.delayed(_downloadPoll);
      }
    }
    // The download can finish while Caldo is hidden. Android's installer
    // needs the visible activity to show its confirmation.
    await _waitForForeground();
    final outcome = await _channel.invokeMethod<String>('install', {
      'path': path,
      'words': {
        'title': S.current.updateInstalled(update.version),
        'text': S.current.tapToOpen,
        'channel': S.current.updatesChannel,
      },
    });
    if (downloadId != null) {
      await clear(downloadId);
    }
    return outcome == 'started';
  }

  static Future<void> _waitForForeground() async {
    final binding = WidgetsBinding.instance;
    while (binding.lifecycleState != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: resumed.complete);
      try {
        await resumed.future;
      } finally {
        listener.dispose();
      }
    }
  }
}
