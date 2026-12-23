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

/// What kept an update from being installed: Caldo isn't allowed to install
/// apps yet, the download failed, or Android's installer turned it down.
enum InstallHitch { allow, failed, refused }

/// Receives the publisher's retained release catalog and owns the offer,
/// while the platform installers own downloads and installation.
class Updates with WidgetsBindingObserver {
  Updates._(this._announcements);

  @visibleForTesting
  Updates.forTesting([Stream<List<dynamic>> Function()? announcements])
    : this._(announcements);

  static final instance = Updates._(ReleaseAnnouncements.connect);

  static const _channel = MethodChannel('caldo/updates');
  static const _urgentKey = 'updateUrgent';
  final Stream<List<dynamic>> Function()? _announcements;

  bool _enabled = false;
  String? _putOff;
  bool _starting = false;
  Future<void>? _restoringDownload;
  Future<SharedPreferences>? _preferences;
  StreamSubscription<void>? _subscription;
  Timer? _reconnect;
  var _retrySeconds = 2;
  var _connection = 0;
  bool _notificationAction = false;
  bool _hasAnnouncement = false;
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
      hitch.value = InstallHitch.failed;
    }
    // The installer answers the activity long after `install` has returned.
    // Unheard, a refusal (a lower version code, a broken file) left the
    // prompt as if the tap had done nothing at all.
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'refused') hitch.value = InstallHitch.refused;
      if (call.method == 'updateRequested') await takeNotificationAction();
    });
    if (_announcements != null) {
      _preferences = _restoreUrgent();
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
    _hasAnnouncement = false;
    _reconnect = Timer(Duration(seconds: _retrySeconds), () {
      _reconnect = null;
      _connect();
    });
    if (_retrySeconds < 64) _retrySeconds *= 2;
  }

  void _disconnect() {
    _connection++;
    _hasAnnouncement = false;
    _retrySeconds = 2;
    _reconnect?.cancel();
    _reconnect = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  @visibleForTesting
  void stopListening() {
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    _channel.setMethodCallHandler(null);
  }

  /// A launch from Android's Update button waits for the retained catalog
  /// from the current connection before starting a download.
  Future<void> takeNotificationAction() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (await _channel.invokeMethod<bool>('takeUpdateAction') != true) return;
    _notificationAction = true;
    await _takeAnnouncedUpdate();
  }

  Future<void> _takeAnnouncedUpdate() async {
    if (!_notificationAction || !_hasAnnouncement) return;
    _notificationAction = false;
    final update = _announced;
    if (update == null || _starting) return;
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

  Future<SharedPreferences> _restoreUrgent() async {
    final prefs = await SharedPreferences.getInstance();
    final installed = await this.installed();
    final kept = _unkeep(prefs.getString(_urgentKey));
    if (offered.value == null &&
        installed != null &&
        kept != null &&
        ReleaseCatalog.isNewer(kept.version, than: installed)) {
      available.value = offered.value = kept;
    }
    return prefs;
  }

  Future<void> _receive(List<dynamic> rows, int connection) async {
    final prefs = await _preferences!;
    if (_restoringDownload case final restoring?) await restoring;
    final info = await _info();
    if (connection != _connection || info == null) return;
    final abi = info['abi'] as String? ?? '';
    final names = onDesktop
        ? [if (Abi.current() == Abi.linuxX64) ReleaseCatalog.linuxFile]
        : [ReleaseCatalog.apkFor(abi), 'Caldo-universal.apk'];
    final update = ReleaseCatalog.pick(
      rows,
      installed: ReleaseCatalog.installedVersion(info),
      names: names,
    );
    // Enqueue the preference write before yielding so an older connection
    // cannot persist its state after a newer catalog has been received.
    final saved = update != null && update.urgent
        ? prefs.setString(_urgentKey, _keep(update))
        : prefs.remove(_urgentKey);
    _retrySeconds = 2;
    _announced = update;
    _hasAnnouncement = true;
    // Keep an active download's prompt until its install flow settles.
    if (!_starting) _offerAnnouncement();
    await saved;
    if (connection != _connection) return;
    await _notify(update);
    if (connection == _connection) unawaited(_takeAnnouncedUpdate());
  }

  void _offerAnnouncement() {
    final update = _announced;
    available.value = update;
    final promptOpen = offered.value?.urgent == false;
    offered.value = update != null && isPutOff(update) && !promptOpen
        ? null
        : update;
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
      if (_hasAnnouncement && !identical(before, _announced)) {
        _offerAnnouncement();
      }
    }
  }
}
