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

/// Finds out whether a newer Caldo has been released, fetches it, and hands
/// it to Android to install over this one.
///
/// Releases are the GitHub ones, read from the public API with no account
/// and no token: the repository is public for exactly this reason, since an
/// app that can read a private repository carries a key to it that anyone
/// with the APK can take out. Each release carries the same three APKs, and
/// the one fetched is the one built for this phone's processor. A release
/// that carries [linuxFile] as well is offered to a desktop, which unpacks
/// it over itself (`Desktop.replaceWith`); one that does not is offered to
/// phones alone.
///
/// The app checks only after `main` calls [enable]. Android's periodic job
/// calls [backgroundNotice] when there may be no activity.
class Updates {
  Updates._();

  static final instance = Updates._();

  static const _channel = MethodChannel('caldo/updates');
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
    _enabled = true;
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
    if (!_enabled || _starting || progress.value != null) return null;
    if (_looking case final ongoing?) return ongoing;
    final now = DateTime.now();
    if (_looked case final last?
        when !force && now.difference(last) < _lookGap) {
      return null;
    }
    _looked = now;
    _looking = _look().whenComplete(() {
      _looking = null;
    });
    return _looking!;
  }

  Future<Update?> _look() async {
    final prefs = await SharedPreferences.getInstance();
    final Map<String, Object?>? info;
    try {
      info = await _info();
    } catch (_) {
      return null;
    }
    final installed = info?['version'] as String?;
    if (info == null || installed == null || installed.isEmpty) return null;
    // The urgent release found before bars the app before GitHub has
    // answered, and whether or not it can.
    if (offered.value == null) {
      final kept = _unkeep(prefs.getString(_urgentKey));
      if (kept != null && isNewer(kept.version, than: installed)) {
        available.value = offered.value = kept;
      }
    }

    final Update? update;
    try {
      update = await _fetch(info, desktop: onDesktop);
    } catch (_) {
      return null;
    }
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
  ) async => _notice(await _fetch(info, desktop: false));

  static String _keep(Update update) => jsonEncode({
    'version': update.version,
    'file': '${update.file}',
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
        urgent: true,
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

  /// The newer release, if there is one. Null on any failure at all — no
  /// network, GitHub out of reach or rate-limited, a release with no file
  /// for this phone — because not hearing about an update is the cost of
  /// every one of those, and none of them is worth telling anyone about.
  Future<Update?> check() async {
    if (!_enabled) return null;
    try {
      final info = await _info();
      return info == null ? null : await _fetch(info, desktop: onDesktop);
    } catch (_) {
      return null;
    }
  }

  /// The newer release, or null when there is none; throws when that can't
  /// be found out.
  static Future<Update?> _fetch(
    Map<String, Object?> info, {
    required bool desktop,
  }) async {
    final installed = info['version'] as String? ?? '';
    // A build that cannot say what it is has nothing to be newer than.
    if (installed.isEmpty) return null;
    final abi = info['abi'] as String? ?? '';

    // No falling back on a desktop: the APK for every phone is still
    // not a program for this one, and nor is one built for another
    // processor.
    final names = desktop
        ? [if (Abi.current() == Abi.linuxX64) linuxFile]
        : [apkFor(abi), 'Caldo-universal.apk'];
    return pick(
      await _getJson(_releases) as List<dynamic>,
      installed: installed,
      names: names,
    );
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
          if (_versionOf(r) case final v when isNewer(v, than: installed))
            (v, r),
    ]..sort((a, b) => isNewer(a.$1, than: b.$1) ? -1 : 1);
    if (newer.isEmpty) return null;

    final (version, latest) = newer.first;
    final assets = [
      for (final a in latest['assets'] as List<dynamic>? ?? const [])
        if (a is Map) a,
    ];
    String? url;
    String? linuxSha256;
    for (final name in names) {
      for (final asset in assets) {
        final download = asset['browser_download_url'];
        if (url != null || asset['name'] != name || download is! String) {
          continue;
        }
        url = download;
        if (asset['digest'] case final String digest when name == linuxFile) {
          linuxSha256 = _sha256(
            digest.startsWith('sha256:') ? digest.substring(7) : null,
          );
        }
      }
    }
    if (url == null) return null;

    final bodies = [
      for (final (v, r) in newer) (v, r['body'] as String? ?? ''),
    ];
    return Update(
      version,
      Uri.parse(url),
      linuxSha256: linuxSha256,
      notes: [
        for (final (v, body) in bodies)
          if (cleanNotes(body) case final text when text.isNotEmpty)
            ReleaseNotes(v, text),
      ],
      urgent: bodies.any((b) => urgentMark.hasMatch(b.$2)),
    );
  }

  static String? _sha256(Object? raw) =>
      raw is String && RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(raw)
      ? raw.toLowerCase()
      : null;

  static String _versionOf(Map<dynamic, dynamic> release) {
    final tag = release['tag_name'] as String? ?? '';
    return tag.startsWith('v') ? tag.substring(1) : tag;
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
    if (_starting || progress.value != null) return;
    _starting = true;
    hitch.value = null;
    try {
      if (!await install(update)) hitch.value = InstallHitch.allow;
    } catch (_) {
      hitch.value = InstallHitch.failed;
    } finally {
      _starting = false;
    }
  }

  /// Fetches [update] into the app's own cache and installs it over this
  /// one. Returns false when Android first wants the user to allow Caldo to
  /// install apps — the settings page for that has been opened instead, and
  /// tapping again once it is allowed carries on.
  ///
  /// On a desktop the program is unpacked over the one installed and
  /// started in its place — where the user it runs as may write there. One
  /// a package manager installed is not Caldo's to replace, and the page
  /// the release is on is opened instead.
  Future<bool> install(Update update) async {
    final linuxSha256 = update.linuxSha256;
    if (onDesktop && (linuxSha256 == null || !await Desktop.canUpdate())) {
      await Desktop.open('$_page/v${update.version}');
      return true;
    }
    final info = await _info();
    final dir = info?['dir'] as String?;
    if (dir == null) throw StateError('no download directory');
    final file = File(
      '$dir/Caldo-${update.version}.${onDesktop ? 'tar.gz' : 'apk'}',
    );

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
          // Renamed into place, that half of an APK was taken for a finished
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

    if (onDesktop) {
      try {
        // Ends this program; the new one opens in its place.
        if (!await Desktop.replaceWith(file.path, linuxSha256!)) {
          await Desktop.open('$_page/v${update.version}');
        }
      } on FileSystemException {
        // Not a download worth keeping: the next tap fetches it again.
        if (file.existsSync()) file.deleteSync();
        rethrow;
      }
      return true;
    }
    final outcome = await _channel.invokeMethod<String>('install', {
      'path': file.path,
      'words': {
        'title': S.current.updateInstalled(update.version),
        'text': S.current.tapToOpen,
        'channel': S.current.updatesChannel,
      },
    });
    return outcome == 'started';
  }

  static Future<Object?> _getJson(Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await client.getUrl(url);
      // GitHub turns away requests without one.
      request.headers
        ..set(HttpHeaders.userAgentHeader, 'Caldo')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != 200) {
        throw HttpException('status ${response.statusCode}');
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      return jsonDecode(body);
    } finally {
      client.close(force: true);
    }
  }

  /// Whether [version] comes after [than], read as dotted numbers — so 1.3.10
  /// is after 1.3.9, which comparing them as text gets backwards.
  @visibleForTesting
  static bool isNewer(String version, {required String than}) {
    List<int> parts(String v) => [
      for (final p in v.split('+').first.split('.')) int.tryParse(p) ?? 0,
    ];
    final a = parts(version);
    final b = parts(than);
    for (var i = 0; i < a.length || i < b.length; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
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
