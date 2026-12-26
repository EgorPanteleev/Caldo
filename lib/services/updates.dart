import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import '../utils/platform.dart';
import 'android_update_installer.dart';
import 'desktop.dart';
import 'linux_update_installer.dart';
import 'release_announcements.dart';
import 'release_catalog.dart';

export 'release_catalog.dart' show ReleaseNotes, Update;

/// Where a download has got to, from nothing to all of it, or null while
/// nothing is being downloaded.
typedef DownloadProgress = double?;

/// A Linux rollback happens after the download has already succeeded.
enum InstallHitch { allow, failed, refused, rolledBack }

/// What a GitHub check requested from Settings could establish.
enum UpdateCheck { available, current, failed, busy }

/// Receives the publisher's retained release catalog and owns the offer,
/// while the platform installers own downloads and installation.
class Updates with WidgetsBindingObserver {
  Updates._(this._announcements, {this.usesGithub = false});

  @visibleForTesting
  Updates.forTesting([Stream<ReleasePublication> Function()? announcements])
    : this._(announcements);

  @visibleForTesting
  Updates.githubForTesting() : this._(null, usesGithub: true);

  static final instance = Updates._(
    ReleaseAnnouncements.enabled ? ReleaseAnnouncements.connect : null,
    usesGithub: !ReleaseAnnouncements.enabled,
  );

  static const _channel = MethodChannel('caldo/updates');
  // Every recent release rather than only the latest, so that notes and an
  // urgent mark on one in between are not lost on a phone that skipped it.
  static final _releases = Uri.parse(
    'https://api.github.com/repos/EgorPanteleev/Caldo/releases?per_page=20',
  );

  static const _urgentKey = 'updateUrgent';
  final Stream<ReleasePublication> Function()? _announcements;
  final bool usesGithub;

  static const _lookGap = Duration(minutes: 1);
  static const _lookEvery = Duration(minutes: 2);
  Timer? _every;
  DateTime? _looked;
  Future<Update?>? _looking;

  String? _failedDigest;
  bool _enabled = false;
  String? _putOff;
  bool _starting = false;
  Future<void>? _restoringDownload;
  Future<SharedPreferences>? _preferences;
  StreamSubscription<void>? _subscription;
  Timer? _reconnect;
  var _retrySeconds = 2;
  var _connection = 0;
  String? _requestedVersion;
  int? _requestedRevision;
  int? _announcementRevision;
  Update? _announced;

  /// Where the current download has got to.
  final ValueNotifier<DownloadProgress> progress = ValueNotifier(null);

  /// The announced release, whether or not it has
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
      _failedDigest = Platform.environment['CALDO_UPDATE_FAILED_DIGEST'];
      if (_failedDigest == null) hitch.value = InstallHitch.rolledBack;
    }
    // The installer answers the activity long after `install` has returned.
    // Unheard, a refusal (a lower version code, a broken file) left the
    // prompt as if the tap had done nothing at all.
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'refused') hitch.value = InstallHitch.refused;
      if (call.method == 'updateRequested') await takeNotificationAction();
    });
    if (usesGithub || _announcements != null) _preferences = _restoreUrgent();
    if (usesGithub) {
      _every = Timer.periodic(_lookEvery, (_) {
        switch (WidgetsBinding.instance.lifecycleState) {
          case AppLifecycleState.resumed || AppLifecycleState.inactive:
            unawaited(look());
          default:
        }
      });
    }
    if (_announcements != null) {
      final binding = WidgetsBinding.instance;
      binding.addObserver(this);
      if (binding.lifecycleState case final state?) {
        didChangeAppLifecycleState(state);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed || AppLifecycleState.inactive:
        _connect();
      default:
        _disconnect();
    }
  }

  void _connect() {
    final announcements = _announcements;
    if (announcements == null || _subscription != null || _reconnect != null) {
      return;
    }
    final connection = ++_connection;
    _subscription = announcements()
        .asyncMap((rows) => _receive(rows, connection))
        .listen(
          (_) {},
          cancelOnError: true,
          onError: (Object error, StackTrace stack) {
            debugPrint('Release announcement unavailable: $error');
            _retry(connection);
          },
          onDone: () => _retry(connection),
        );
  }

  void _retry(int connection) {
    if (connection != _connection) return;
    _subscription = null;
    _announcementRevision = null;
    _reconnect = Timer(Duration(seconds: _retrySeconds), () {
      _reconnect = null;
      _connect();
    });
    if (_retrySeconds < 64) _retrySeconds *= 2;
  }

  void _disconnect() {
    _connection++;
    _announcementRevision = null;
    _retrySeconds = 2;
    _reconnect?.cancel();
    _reconnect = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  @visibleForTesting
  void stopListening() {
    _every?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    _channel.setMethodCallHandler(null);
  }

  /// Android push and the live catalog can arrive in either order. The
  /// notification's version is the minimum the catalog must confirm.
  Future<void> takeNotificationAction() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final request = await _channel.invokeMapMethod<String, String>(
      'takeUpdateAction',
    );
    if (request == null) return;
    if (usesGithub) {
      final update = await look(force: true);
      if (update == null) return;
      offered.value = update;
      await start(update);
      return;
    }
    if (request['version'] case final version?) {
      _requestedVersion = version;
      _requestedRevision = int.tryParse(request['revision'] ?? '');
      await _takeAnnouncedUpdate();
    }
  }

  Future<void> _takeAnnouncedUpdate() async {
    final requested = _requestedVersion;
    final revision = _announcementRevision;
    if (requested == null ||
        revision == null ||
        revision < (_requestedRevision ?? 0)) {
      return;
    }
    // A current catalog also resolves a tap when its release was withdrawn.
    _requestedVersion = null;
    _requestedRevision = null;
    final update = _announced;
    if (_starting ||
        update == null ||
        ReleaseCatalog.isNewer(requested, than: update.version)) {
      return;
    }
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

  /// In a GitHub build, checks on starting, on every
  /// return to the app, and every [_lookEvery] while it is on screen, so
  /// one released is offered within minutes. One Later was pressed on is
  /// not offered again unless urgent; and nothing is while a download is
  /// under way, which a fresh offer would only disturb.
  ///
  /// Returns the release from this check. On failure, a previously offered
  /// release can stay on screen without being used by the notification action.
  Future<Update?> look({bool force = false}) async {
    if (!_enabled || !usesGithub) return null;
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
    if (!_enabled || !usesGithub) return UpdateCheck.failed;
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
    final prefs = await _preferences!;
    final info = await _info();
    if (info == null) throw StateError('No installed build information');
    final installed = ReleaseCatalog.installedVersion(info);
    final update = _select(await _getReleases(), info, installed, onDesktop);
    if (_starting) return update;
    await _saveUrgent(prefs, update);
    offer(update);
    await _notify(update);
    return update;
  }

  Future<SharedPreferences> _restoreUrgent() async {
    final prefs = await SharedPreferences.getInstance();
    final installed = await this.installed();
    final kept = _unkeep(prefs.getString(_urgentKey));
    if (offered.value == null &&
        installed != null &&
        kept != null &&
        ReleaseCatalog.isNewer(kept.version, than: installed)) {
      offer(kept);
    }
    return prefs;
  }

  Future<void> _receive(ReleasePublication catalog, int connection) async {
    final prefs = await _preferences!;
    if (_restoringDownload case final restoring?) await restoring;
    final info = await _info();
    if (connection != _connection || info == null) return;
    final update = _select(
      catalog.releases,
      info,
      ReleaseCatalog.installedVersion(info),
      onDesktop,
    );
    // Enqueue the preference write before yielding so an older connection
    // cannot persist its state after a newer catalog has been received.
    final saved = _saveUrgent(prefs, update);
    _retrySeconds = 2;
    _announced = update;
    _announcementRevision = catalog.revision;
    // Keep an active download's prompt until its install flow settles.
    if (!_starting) offer(update);
    await saved;
    if (connection != _connection) return;
    await _notify(update, revision: catalog.revision);
    if (connection == _connection) unawaited(_takeAnnouncedUpdate());
  }

  static Future<bool> _saveUrgent(SharedPreferences prefs, Update? update) =>
      update != null && update.urgent
      ? prefs.setString(_urgentKey, _keep(update))
      : prefs.remove(_urgentKey);

  static Update? _select(
    List<dynamic> rows,
    Map<String, Object?> info,
    String installed,
    bool desktop,
  ) {
    final abi = info['abi'] as String? ?? '';
    final names = desktop
        ? [if (Abi.current() == Abi.linuxX64) ReleaseCatalog.linuxFile]
        : [ReleaseCatalog.apkFor(abi), 'Caldo-universal.apk'];
    return ReleaseCatalog.pick(rows, installed: installed, names: names);
  }

  @visibleForTesting
  void offer(Update? update) {
    // The catalog can move on while the previous version is restarting.
    if (_failedDigest != null || hitch.value == InstallHitch.rolledBack) {
      // Older launchers report the rollback without identifying the archive.
      _failedDigest ??= update?.linuxSha256;
      hitch.value = update != null && update.linuxSha256 == _failedDigest
          ? InstallHitch.rolledBack
          : null;
    }
    available.value = update;
    final promptOpen = offered.value?.urgent == false;
    offered.value = update != null && isPutOff(update) && !promptOpen
        ? null
        : update;
  }

  Future<void> _notify(Update? update, {int? revision}) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('updateNotice', {
        ..._notice(update),
        if (revision != null) 'revision': revision.toString(),
      });
    } on PlatformException catch (error) {
      debugPrint('Could not show the update notification: $error');
    }
  }

  static Map<String, String> _notice(Update? update) => {
    'titleTemplate': S.current.updateOut('{release}'),
    'ready': S.current.updateReady,
    'channel': S.current.updatesChannel,
    'action': S.current.update,
    if (update != null) ...{
      'version': update.version,
      'title': S.current.updateOut(update.version),
      'text': update.urgent
          ? S.current.updateImportantLine
          : S.current.updateReady,
    },
  };

  /// Android's periodic worker only runs in builds using GitHub discovery.
  static Future<Map<String, String>> backgroundNotice(
    Map<String, Object?> info,
  ) async {
    if (ReleaseAnnouncements.enabled) return {};
    return _notice(
      _select(
        await _getReleases(),
        info,
        ReleaseCatalog.installedVersion(info),
        false,
      ),
    );
  }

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
    final before = _announced;
    _failedDigest = null;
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
      if (_announcementRevision != null && !identical(before, _announced)) {
        offer(_announced);
      }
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
