import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import '../utils/platform.dart';
import 'desktop.dart';

/// A newer release than the one installed, and the file of it this phone
/// should fetch — an APK, or on a desktop the program packed up.
@immutable
class Update {
  final String version;
  final Uri file;

  /// SHA-256 from the official GitHub release asset metadata for Linux.
  final String? linuxSha256;

  /// What each release between the one installed and this one says about
  /// itself, newest first — skipping a few versions shows all their notes.
  final List<ReleaseNotes> notes;

  /// Whether any of those releases is marked as one not to put off
  /// ([Updates.urgentMark]): it stands in front of the whole app until it
  /// is installed (`UpdateWall`).
  final bool urgent;

  const Update(
    this.version,
    this.file, {
    this.linuxSha256,
    this.notes = const [],
    this.urgent = false,
  });
}

/// A release's own words, as written on GitHub.
@immutable
class ReleaseNotes {
  final String version;
  final String text;

  const ReleaseNotes(this.version, this.text);
}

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
/// universal one. Linux selects [linuxFile] and installs it through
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
  static const _downloads = MethodChannel('caldo/update-download');
  static const _downloadPoll = Duration(milliseconds: 500);
  // Every recent release rather than only the latest, so that notes and an
  // urgent mark on one in between are not lost on a phone that skipped it.
  static final _releases = Uri.parse(
    'https://api.github.com/repos/EgorPanteleev/Caldo/releases?per_page=20',
  );

  /// Written in a release's notes, marks it as one not to be put off. A
  /// comment, so GitHub's page does not show it.
  static final urgentMark = RegExp(
    r'<!--\s*priority:\s*high\s*-->',
    caseSensitive: false,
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

  /// Where a release can be read about and fetched by hand.
  static const _page = 'https://github.com/EgorPanteleev/Caldo/releases/tag';

  /// The desktop's file in a release: the program's directory, packed
  /// (`tool/package_linux.sh`).
  static const linuxFile = 'Caldo-linux-x64.tar.gz';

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
    final installed = _installedVersion(info);
    // The urgent release found before bars the app before GitHub has
    // answered, and whether or not it can.
    if (offered.value == null) {
      final kept = _unkeep(prefs.getString(_urgentKey));
      if (kept != null && isNewer(kept.version, than: installed)) {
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
    await _fetch(info, installed: _installedVersion(info), desktop: false),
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
        linuxSha256: _sha256(map['linux_sha256']),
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

  static final _versionPattern = RegExp(r'^\d+(?:\.\d+)*(?:\+\d+)?$');

  static String _installedVersion(Map<String, Object?> info) {
    final version = info['version'];
    if (version is String && _versionPattern.hasMatch(version)) return version;
    throw StateError('Invalid installed version');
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
        ? [if (Abi.current() == Abi.linuxX64) linuxFile]
        : [apkFor(abi), 'Caldo-universal.apk'];
    return pick(await _getReleases(), installed: installed, names: names);
  }

  /// The newest of [releases] (GitHub's list) newer than [installed], with
  /// the first of [names] it carries, or null if it is not newer or carries
  /// none of them. Drafts and pre-releases don't count.
  @visibleForTesting
  static Update? pick(
    List<dynamic> releases, {
    required String installed,
    required List<String> names,
  }) {
    final newer = <(String, Map<dynamic, dynamic>)>[
      for (final r in releases)
        if (r is Map && r['draft'] != true && r['prerelease'] != true)
          if (_versionOf(r) case final String v
              when isNewer(v, than: installed))
            (v, r),
    ]..sort((a, b) => _compareVersions(b.$1, a.$1));
    for (final (version, release) in newer) {
      final asset = _assetFor(release, names);
      if (asset == null) continue;

      // Include only releases the selected download would catch up through.
      final bodies = [
        for (final (v, r) in newer)
          if (!isNewer(v, than: version))
            if (r['body'] case final String body) (v, body),
      ];
      return Update(
        version,
        asset.file,
        linuxSha256: asset.sha256,
        notes: [
          for (final (v, body) in bodies)
            if (cleanNotes(body) case final text when text.isNotEmpty)
              ReleaseNotes(v, text),
        ],
        urgent: bodies.any((b) => urgentMark.hasMatch(b.$2)),
      );
    }
    return null;
  }

  static ({Uri file, String? sha256})? _assetFor(
    Map<dynamic, dynamic> release,
    List<String> names,
  ) {
    final assets = release['assets'];
    if (assets is! List) return null;
    for (final name in names) {
      for (final asset in assets.whereType<Map>()) {
        if (asset['name'] != name) continue;
        final download = asset['browser_download_url'];
        final file = download is String ? Uri.tryParse(download) : null;
        if (file == null || !file.isScheme('https') || file.host.isEmpty) {
          continue;
        }
        final digest = asset['digest'];
        final sha256 =
            name == linuxFile &&
                digest is String &&
                digest.startsWith('sha256:')
            ? _sha256(digest.substring(7))
            : null;
        return (file: file, sha256: sha256);
      }
    }
    return null;
  }

  static String? _sha256(Object? raw) =>
      raw is String && RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(raw)
      ? raw.toLowerCase()
      : null;

  static String? _versionOf(Map<dynamic, dynamic> release) {
    final tag = release['tag_name'];
    if (tag is! String) return null;
    final version = tag.startsWith('v') ? tag.substring(1) : tag;
    return _versionPattern.hasMatch(version) ? version : null;
  }

  /// A release's notes as they read on its page: without comments (the
  /// [urgentMark] among them), Windows line ends, or blank lines at either
  /// end.
  @visibleForTesting
  static String cleanNotes(String body) => body
      .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '')
      .replaceAll('\r', '')
      .trim();

  /// Installs [update], noting in [hitch] what stopped it. A tap while a
  /// download is under way does nothing.
  Future<void> start(Update update) async {
    if (_restoringDownload case final restoring?) await restoring;
    await _start(update);
  }

  Future<void> _restoreDownload() async {
    try {
      final saved = await _downloads.invokeMapMethod<String, Object?>(
        'current',
      );
      if (saved == null) return;
      final id = saved['id'] as int;
      final update = _unkeep(saved['update'] as String?);
      if (update == null) return;
      // Android can replace Caldo before it retires the queued download.
      final installed = await this.installed();
      if (installed != null && !isNewer(update.version, than: installed)) {
        await _downloads.invokeMethod<void>('clear', {'id': id});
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
        await _installDesktop(update);
      } else {
        await _installAndroid(update, downloadId: downloadId);
      }
    } catch (error) {
      debugPrint('Could not start a Caldo update: $error');
      hitch.value = InstallHitch.failed;
    } finally {
      progress.value = null;
      _starting = false;
    }
  }

  Future<void> _installAndroid(Update update, {int? downloadId}) async {
    progress.value = 0;
    String? path;
    if (downloadId == null) {
      final started = (await _downloads.invokeMapMethod<String, Object?>(
        'begin',
        {
          'version': update.version,
          'url': '${update.file}',
          'update': _keep(update),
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
        progress.value = (status['progress'] as num).toDouble();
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
      await _downloads.invokeMethod<void>('clear', {'id': downloadId});
    }
    if (outcome != 'started') hitch.value = InstallHitch.allow;
  }

  Future<void> _waitForForeground() async {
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

  /// Unpacks the program over the installed one if its directory can be
  /// updated. A package-managed copy opens the release page instead.
  Future<void> _installDesktop(Update update) async {
    final linuxSha256 = update.linuxSha256;
    if (linuxSha256 == null || !await Desktop.canUpdate()) {
      await Desktop.open('$_page/v${update.version}');
      return;
    }
    final info = await _info();
    final dir = info?['dir'] as String?;
    if (dir == null) throw StateError('no download directory');
    final file = File('$dir/Caldo-${update.version}.tar.gz');

    if (!file.existsSync()) {
      // Whatever an earlier update left behind goes first: each is twenty
      // megabytes of a version that is either installed already or never
      // will be.
      final folder = Directory(dir)..createSync(recursive: true);
      for (final old in folder.listSync()) {
        if (old is File) old.deleteSync();
      }
      final partial = File('${file.path}.part');
      progress.value = 0;
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 10);
        try {
          final request = await client.getUrl(update.file);
          final response = await request.close();
          if (response.statusCode != 200) {
            throw HttpException('download failed: ${response.statusCode}');
          }
          final total = response.contentLength;
          var received = 0;
          final sink = partial.openWrite();
          try {
            // A connection that stops sending without closing would hold
            // the prompt at its last percent for good.
            await for (final chunk in response.timeout(
              const Duration(seconds: 30),
            )) {
              sink.add(chunk);
              received += chunk.length;
              if (total > 0) progress.value = received / total;
            }
          } finally {
            await sink.close();
          }
          // A connection dropped early ends the stream as if it were done.
          // Renamed into place, that half of a bundle was taken for a finished
          // download on every tap after, and every install of it failed.
          if (total > 0 && received != total) {
            throw HttpException('download cut short: $received of $total');
          }
        } finally {
          client.close(force: true);
        }
        // Renamed into place only once it is whole, so a download cut off
        // half way is never mistaken for one that finished.
        await partial.rename(file.path);
      } finally {
        progress.value = null;
      }
    }

    try {
      // Ends this program; the new one opens in its place.
      if (!await Desktop.replaceWith(file.path, linuxSha256)) {
        await Desktop.open('$_page/v${update.version}');
      }
    } on FileSystemException {
      // Not a download worth keeping: the next tap fetches it again.
      if (file.existsSync()) file.deleteSync();
      rethrow;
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

  /// Whether [version] comes after [than], read as dotted numbers — so 1.3.10
  /// is after 1.3.9, which comparing them as text gets backwards.
  @visibleForTesting
  static bool isNewer(String version, {required String than}) =>
      _compareVersions(version, than) > 0;

  static int _compareVersions(String version, String than) {
    List<int> parts(String v) => [
      for (final p in v.split('+').first.split('.')) int.tryParse(p) ?? 0,
    ];
    final a = parts(version);
    final b = parts(than);
    for (var i = 0; i < a.length || i < b.length; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// Which of a release's three APKs is built for a phone whose processor
  /// Android names [abi].
  @visibleForTesting
  static String apkFor(String abi) => switch (abi) {
    'arm64-v8a' => 'Caldo-arm64.apk',
    'armeabi-v7a' => 'Caldo-armv7.apk',
    _ => 'Caldo-universal.apk',
  };
}

class _ReleaseStatus implements Exception {
  final int code;

  const _ReleaseStatus(this.code);

  @override
  String toString() => 'GitHub release request returned HTTP $code';
}
