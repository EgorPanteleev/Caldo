import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import '../utils/platform.dart';
import 'android_update_installer.dart';
import 'desktop.dart';
import 'linux_update_installer.dart';
import 'release_catalog.dart';

export 'release_catalog.dart' show ReleaseNotes, Update;

/// Where a download has got to, from nothing to all of it, or null while
/// nothing is being downloaded.
typedef DownloadProgress = double?;

/// What kept an update from being installed: Caldo isn't allowed to install
/// apps yet, the download failed, or Android's installer turned it down.
enum InstallHitch { allow, failed, refused }

/// What a check requested from Settings could establish.
enum UpdateCheck { available, current, failed, busy }

/// Finds releases for this device and hands a downloaded update to the
/// Android or Linux installer.
///
/// Releases are the GitHub ones, read from the public API with no account
/// and no token: the repository is public for exactly this reason, since an
/// app that can read a private repository carries a key to it that anyone
/// with the APK can take out. Android selects the processor's APK or a
/// universal one. Linux selects [ReleaseCatalog.linuxFile] and installs it through
/// `Desktop.replaceWith`.
///
/// The app checks only after `main` calls [enable]. Android's periodic job
/// calls [backgroundNotice] when there may be no activity.
class Updates {
  Updates._();

  @visibleForTesting
  Updates.forTesting() : this._();

  static final instance = Updates._();

  static const _channel = MethodChannel('caldo/updates');
  // Every recent release rather than only the latest, so that notes and an
  // urgent mark on one in between are not lost on a phone that skipped it.
  static final _releases = Uri.parse(
    'https://api.github.com/repos/EgorPanteleev/Caldo/releases?per_page=20',
  );

  /// The last urgent release found, kept so that the app is barred from
  /// the first frame of every start until it is installed — offline too.
  static const _urgentKey = 'updateUrgent';

  /// The least time between two looks. Every return to the app looks, and
  /// some returns come close together — from the file picker, the
  /// fingerprint prompt — while GitHub answers sixty an hour without a token.
  static const _lookGap = Duration(minutes: 1);

  /// How often an app left open on screen looks again. Looking only on
  /// starts and returns left a release unseen for as long as Caldo stayed
  /// in front, which is most of the day on the desktop. Thirty an hour
  /// keeps well inside GitHub's sixty.
  static const _lookEvery = Duration(minutes: 2);

  bool _enabled = false;

  /// The version Later was pressed on since the app started: it isn't
  /// offered again until the app starts afresh, but a newer one is — put
  /// off for good, a release out an hour later went unseen all day.
  String? _putOff;

  Timer? _every;

  /// When the last look set out, and whether it is still out.
  DateTime? _looked;
  Future<Update?>? _looking;
  bool _starting = false;
  Future<void>? _restoringDownload;

  /// Where the current download has got to.
  final ValueNotifier<DownloadProgress> progress = ValueNotifier(null);

  /// The newer release, once [look] has found one, whether or not it has
  /// been put off — Settings offers it either way.
  final ValueNotifier<Update?> available = ValueNotifier(null);

  /// The release shown in the prompt or, if urgent, the update wall.
  final ValueNotifier<Update?> offered = ValueNotifier(null);

  /// Why the last install did not get through, until the next one starts.
  final ValueNotifier<InstallHitch?> hitch = ValueNotifier(null);

  void enable() {
    if (_enabled) return;
    _enabled = true;
    if (defaultTargetPlatform == TargetPlatform.android) {
      _restoringDownload = _restoreDownload().whenComplete(() {
        _restoringDownload = null;
      });
    }
    if (onDesktop && Platform.environment['CALDO_UPDATE_ROLLED_BACK'] == '1') {
      hitch.value = InstallHitch.failed;
    }
    // Inactive counts as on screen: a desktop window is inactive whenever
    // another one has the focus, while it is still in plain sight.
    _every ??= Timer.periodic(_lookEvery, (_) {
      switch (WidgetsBinding.instance.lifecycleState) {
        case AppLifecycleState.resumed || AppLifecycleState.inactive:
          look();
        default:
      }
    });
    // The installer answers the activity long after `install` has returned.
    // Unheard, a refusal (a lower version code, a broken file) left the
    // prompt as if the tap had done nothing at all.
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'refused') hitch.value = InstallHitch.refused;
      if (call.method == 'updateRequested') await takeNotificationAction();
    });
  }

  /// Takes the Update action whether it launched the app or brought it back.
  Future<void> takeNotificationAction() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (await _channel.invokeMethod<bool>('takeUpdateAction') != true) return;
    final update = await look(force: true);
    if (update == null) return;
    offered.value = update;
    await start(update);
  }

  /// What is installed and where a download goes: from the activity on a
  /// phone, and on a desktop from the program's own directory.
  Future<Map<String, Object?>?> _info() async => onDesktop
      ? {
          'version': await Desktop.version(),
          'abi': 'linux',
          'dir': Desktop.updates,
        }
      : await _channel.invokeMapMethod<String, Object?>('info');

  /// The version installed, as Android has it, or null before [enable] or if
  /// the activity cannot be asked.
  Future<String?> installed() async {
    if (!_enabled) return null;
    try {
      final info = await _info();
      return info?['version'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Checks for a newer release and offers it — on starting, on every
  /// return to the app, and every [_lookEvery] while it is on screen, so
  /// one released is offered within minutes. One Later was pressed on is
  /// not offered again unless urgent; and nothing is while a download is
  /// under way, which a fresh offer would only disturb.
  ///
  /// Returns the release from this check. On failure, a previously offered
  /// release can stay on screen without being used by the notification action.
  Future<Update?> look({bool force = false}) async {
    if (!_enabled) return null;
    if (_restoringDownload case final restoring?) await restoring;
    if (_starting || progress.value != null) return null;
    final now = DateTime.now();
    if (_looked case final last?
        when _looking == null && !force && now.difference(last) < _lookGap) {
      return null;
    }
    try {
      return await _refresh();
    } catch (error) {
      debugPrint('Could not check for a Caldo update: $error');
      return null;
    }
  }

  /// An explicit check skips the automatic interval and shares an active
  /// lookup with the app or notification action.
  Future<UpdateCheck> check() async {
    if (!_enabled) return UpdateCheck.failed;
    if (_restoringDownload case final restoring?) await restoring;
    if (_starting || progress.value != null) return UpdateCheck.busy;
    try {
      return await _refresh() == null
          ? UpdateCheck.current
          : UpdateCheck.available;
    } catch (error) {
      debugPrint('Could not check for a Caldo update: $error');
      return UpdateCheck.failed;
    }
  }

  Future<Update?> _refresh() {
    if (_looking case final ongoing?) return ongoing;
    _looked = DateTime.now();
    _looking = _look().whenComplete(() {
      _looking = null;
    });
    return _looking!;
  }

  Future<Update?> _look() async {
    final prefs = await SharedPreferences.getInstance();
    final info = await _info();
    if (info == null) throw StateError('No installed build information');
    final installed = ReleaseCatalog.installedVersion(info);
    // The urgent release found before bars the app before GitHub has
    // answered, and whether or not it can.
    if (offered.value == null) {
      final kept = _unkeep(prefs.getString(_urgentKey));
      if (kept != null &&
          ReleaseCatalog.isNewer(kept.version, than: installed)) {
        available.value = offered.value = kept;
      }
    }

    final update = await _fetch(info, installed: installed, desktop: onDesktop);
    if (_starting) return update;
    if (update == null) {
      // Nothing newer after all — installed, or the release taken down,
      // which must not leave the app barred behind a file that is gone.
      await prefs.remove(_urgentKey);
      available.value = offered.value = null;
      await _notify(null);
      return null;
    }
    if (update.urgent) {
      await prefs.setString(_urgentKey, _keep(update));
    } else {
      await prefs.remove(_urgentKey);
    }
    available.value = update;
    // Later may have been pressed while the check was running. Settings
    // can also reopen a regular prompt that had been put off.
    final promptOpen = offered.value?.urgent == false;
    offered.value = isPutOff(update) && !promptOpen ? null : update;
    await _notify(update);
    return update;
  }

  Future<void> _notify(Update? update) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('updateNotice', _notice(update));
    } on PlatformException catch (error) {
      debugPrint('Could not show the update notification: $error');
    }
  }

  static Map<String, String> _notice(Update? update) => {
    if (update != null) ...{
      'version': update.version,
      'title': S.current.updateOut(update.version),
      'text': update.urgent
          ? S.current.updateImportantLine
          : S.current.updateReady,
      'channel': S.current.updatesChannel,
      'action': S.current.update,
    },
  };

  /// The same release check for Android's periodic job. A failed look throws
  /// so Android can retry while leaving the last notification in place.
  static Future<Map<String, String>> backgroundNotice(
    Map<String, Object?> info,
  ) async => _notice(
    await _fetch(
      info,
      installed: ReleaseCatalog.installedVersion(info),
      desktop: false,
    ),
  );

  static String _keep(Update update) => jsonEncode({
    'version': update.version,
    'file': '${update.file}',
    'urgent': update.urgent,
    'linux_sha256': ?update.linuxSha256,
    'notes': [
      for (final n in update.notes) [n.version, n.text],
    ],
  });

  static Update? _unkeep(String? kept) {
    if (kept == null) return null;
    try {
      final map = jsonDecode(kept) as Map<String, dynamic>;
      return Update(
        map['version'] as String,
        Uri.parse(map['file'] as String),
        linuxSha256: ReleaseCatalog.linuxDigest(map['linux_sha256']),
        notes: [
          for (final n in map['notes'] as List<dynamic>)
            ReleaseNotes(n[0] as String, n[1] as String),
        ],
        urgent: map['urgent'] as bool? ?? true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Whether Later was pressed on [update]'s version since the app started.
  @visibleForTesting
  bool isPutOff(Update update) => update.version == _putOff && !update.urgent;

  /// Keeps the prompt for [update] away until the app starts again, or a
  /// newer release comes out. An urgent release can't be put off.
  void later(Update update) {
    if (update.urgent) return;
    _putOff = update.version;
    offered.value = null;
  }

  /// The newer release, or null when there is none; throws when that can't
  /// be found out.
  static Future<Update?> _fetch(
    Map<String, Object?> info, {
    required String installed,
    required bool desktop,
  }) async {
    final abi = info['abi'] as String? ?? '';

    // No falling back on a desktop: the APK for every phone is still
    // not a program for this one, and nor is one built for another
    // processor.
    final names = desktop
        ? [if (Abi.current() == Abi.linuxX64) ReleaseCatalog.linuxFile]
        : [ReleaseCatalog.apkFor(abi), 'Caldo-universal.apk'];
    return ReleaseCatalog.pick(
      await _getReleases(),
      installed: installed,
      names: names,
    );
  }

  /// Installs [update], noting in [hitch] what stopped it. A tap while a
  /// download is under way does nothing.
  Future<void> start(Update update) async {
    if (_restoringDownload case final restoring?) await restoring;
    await _start(update);
  }

  Future<void> _restoreDownload() async {
    try {
      final saved = await AndroidUpdateInstaller.current();
      if (saved == null) return;
      final (:id, :savedUpdate) = saved;
      final update = _unkeep(savedUpdate);
      if (update == null) return;
      // Android can replace Caldo before it retires the queued download.
      final installed = await this.installed();
      if (installed != null &&
          !ReleaseCatalog.isNewer(update.version, than: installed)) {
        await AndroidUpdateInstaller.clear(id);
        return;
      }
      available.value = offered.value = update;
      unawaited(_start(update, downloadId: id));
    } catch (error) {
      debugPrint('Could not restore a Caldo update download: $error');
    }
  }

  Future<void> _start(Update update, {int? downloadId}) async {
    if (_starting || progress.value != null) return;
    _starting = true;
    hitch.value = null;
    try {
      if (onDesktop) {
        await LinuxUpdateInstaller.install(
          update,
          directory: () async => (await _info())?['dir'] as String?,
          onProgress: (value) => progress.value = value,
        );
      } else {
        final started = await AndroidUpdateInstaller.install(
          update,
          savedUpdate: _keep(update),
          downloadId: downloadId,
          onProgress: (value) => progress.value = value,
        );
        if (!started) hitch.value = InstallHitch.allow;
      }
    } catch (error) {
      debugPrint('Could not start a Caldo update: $error');
      hitch.value = InstallHitch.failed;
    } finally {
      progress.value = null;
      _starting = false;
    }
  }

  static Future<List<dynamic>> _getReleases() async {
    try {
      return await _readReleases();
    } catch (error) {
      final retry = switch (error) {
        SocketException() || TimeoutException() || HttpException() => true,
        _ReleaseStatus(:final code) => code == 408 || code >= 500,
        _ => false,
      };
      if (!retry) rethrow;
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return _readReleases();
  }

  static Future<List<dynamic>> _readReleases() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    Future<List<dynamic>> read() async {
      final request = await client.getUrl(_releases);
      // GitHub turns away requests without one.
      request.headers
        ..set(HttpHeaders.userAgentHeader, 'Caldo')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final response = await request.close();
      if (response.statusCode != 200) throw _ReleaseStatus(response.statusCode);
      final body = jsonDecode(await response.transform(utf8.decoder).join());
      if (body is! List ||
          body.any(
            (r) =>
                r is! Map || r['tag_name'] is! String || r['assets'] is! List,
          )) {
        throw const FormatException('Invalid GitHub release list');
      }
      return body;
    }

    try {
      return await read().timeout(const Duration(seconds: 10));
    } finally {
      client.close(force: true);
    }
  }
}

class _ReleaseStatus implements Exception {
  final int code;

  const _ReleaseStatus(this.code);

  @override
  String toString() => 'GitHub release request returned HTTP $code';
}
