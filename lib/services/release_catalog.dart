import 'package:meta/meta.dart';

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
  /// ([ReleaseCatalog.urgentMark]): it stands in front of the whole app until it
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

/// Compatible assets and release notes from the GitHub response.
abstract final class ReleaseCatalog {
  /// Written in a release's notes, marks it as one not to be put off. A
  /// comment, so GitHub's page does not show it.
  static final urgentMark = RegExp(
    r'<!--\s*priority:\s*high\s*-->',
    caseSensitive: false,
  );

  /// The desktop's file in a release: the program's directory, packed
  /// (`tool/package_linux.sh`).
  static const linuxFile = 'Caldo-linux-x64.tar.gz';

  static final _versionPattern = RegExp(r'^\d+(?:\.\d+)*(?:\+\d+)?$');

  static String installedVersion(Map<String, Object?> info) {
    final version = info['version'];
    if (version is String && _versionPattern.hasMatch(version)) return version;
    throw StateError('Invalid installed version');
  }

  /// The newest of [releases] (GitHub's list) newer than [installed], with
  /// the first of [names] it carries, or null if it is not newer or carries
  /// none of them. Drafts and pre-releases don't count.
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
            ? linuxDigest(digest.substring(7))
            : null;
        return (file: file, sha256: sha256);
      }
    }
    return null;
  }

  static String? linuxDigest(Object? raw) =>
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
  static String cleanNotes(String body) => body
      .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '')
      .replaceAll('\r', '')
      .trim();

  /// Whether [version] comes after [than], read as dotted numbers — so 1.3.10
  /// is after 1.3.9, which comparing them as text gets backwards.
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
  static String apkFor(String abi) => switch (abi) {
    'arm64-v8a' => 'Caldo-arm64.apk',
    'armeabi-v7a' => 'Caldo-armv7.apk',
    _ => 'Caldo-universal.apk',
  };
}
