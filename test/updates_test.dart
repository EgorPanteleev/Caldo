import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/release_announcements.dart';
import 'package:caldo/services/release_catalog.dart' show ReleaseCatalog;
import 'package:caldo/services/updates.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/popups.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/update_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> _release(
  String tag, {
  String body = '',
  List<String> files = const ['Caldo-arm64.apk', 'Caldo-universal.apk'],
  bool prerelease = false,
  Map<String, String> digests = const {},
}) => {
  'tag_name': tag,
  'body': body,
  'draft': false,
  'prerelease': prerelease,
  'assets': [
    for (final f in files)
      {
        'name': f,
        'browser_download_url': 'https://example.com/$tag/$f',
        'digest': ?digests[f],
      },
  ],
};

const _phone = ['Caldo-arm64.apk', 'Caldo-universal.apk'];
const _updatesChannel = MethodChannel('caldo/updates');
const _downloadsChannel = MethodChannel('caldo/update-download');

Future<void> _lifecycle(AppLifecycleState state) async {
  const channel = SystemChannels.lifecycle;
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        channel.codec.encodeMessage(state.toString()),
        (_) {},
      );
}

class _ReleaseClient extends Fake implements HttpClient {
  _ReleaseClient(this.replies);

  final Map<Uri, Object> replies;
  final requests = <_ReleaseRequest>[];

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final request = _ReleaseRequest(url, replies[url]);
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {}
}

class _ReleaseRequest extends Fake implements HttpClientRequest {
  _ReleaseRequest(this.url, this.reply);

  final Uri url;
  final Object? reply;

  @override
  final _RequestHeaders headers = _RequestHeaders();

  @override
  Future<HttpClientResponse> close() async => _ReleaseResponse(reply);
}

class _RequestHeaders extends Fake implements HttpHeaders {
  final values = <String, Object>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }
}

class _ReleaseResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _ReleaseResponse(Object? reply)
    : statusCode = switch (reply) {
        int status => status,
        null => HttpStatus.notFound,
        _ => HttpStatus.ok,
      },
      super(Stream.value(utf8.encode(jsonEncode(reply))));

  @override
  final int statusCode;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a release is newer by its numbers, not by its spelling', () {
    // Compared as text, 1.3.10 comes before 1.3.9 — and every release from
    // the tenth patch on would be taken for an old one.
    expect(ReleaseCatalog.isNewer('1.3.10', than: '1.3.9'), isTrue);
    expect(ReleaseCatalog.isNewer('1.4.0', than: '1.3.13'), isTrue);
    expect(ReleaseCatalog.isNewer('2.0.0', than: '1.99.99'), isTrue);

    expect(ReleaseCatalog.isNewer('1.3.13', than: '1.3.13'), isFalse);
    expect(ReleaseCatalog.isNewer('1.3.9', than: '1.3.10'), isFalse);
    // The build number after a plus is not part of the release.
    expect(ReleaseCatalog.isNewer('1.3.13', than: '1.3.13+27'), isFalse);
    // A missing part counts as zero.
    expect(ReleaseCatalog.isNewer('1.4', than: '1.3.13'), isTrue);
    expect(ReleaseCatalog.isNewer('1.3', than: '1.3.0'), isFalse);
  });

  test('the file fetched is the one built for the phone', () {
    expect(ReleaseCatalog.apkFor('arm64-v8a'), 'Caldo-arm64.apk');
    expect(ReleaseCatalog.apkFor('armeabi-v7a'), 'Caldo-armv7.apk');
    // Anything else — an emulator's x86_64 — gets the one that runs
    // everywhere.
    expect(ReleaseCatalog.apkFor('x86_64'), 'Caldo-universal.apk');
    expect(ReleaseCatalog.apkFor(''), 'Caldo-universal.apk');
  });

  test('Linux takes SHA-256 from the selected release asset', () {
    const linux = ReleaseCatalog.linuxFile;
    final digest = List.filled(32, 'b0').join();
    final selected = ReleaseCatalog.pick(
      [
        _release(
          'v2.1.0',
          files: const [linux, 'Caldo-arm64.apk'],
          digests: {linux: 'sha256:$digest', 'Caldo-arm64.apk': 'sha256:other'},
        ),
      ],
      installed: '2.0.0',
      names: const [linux],
    );
    // The catalog must match the name emitted by tool/package_linux.sh.
    expect(selected?.file.pathSegments.last, 'Caldo-linux-x64.tar.gz');
    expect(selected?.linuxSha256, digest);
  });

  test('older Linux assets can still be opened from their release', () {
    const linux = ReleaseCatalog.linuxFile;
    for (final digest in [null, 'sha256:invalid', 'sha512:${'a' * 64}']) {
      final selected = ReleaseCatalog.pick(
        [
          _release('v2.1.0', files: const [linux], digests: {linux: ?digest}),
        ],
        installed: '2.0.0',
        names: const [linux],
      );
      expect(selected?.file.pathSegments.last, linux);
      expect(selected?.linuxSha256, isNull);
    }
  });

  test('an unusable preferred asset leaves the HTTPS fallback available', () {
    final update = ReleaseCatalog.pick(
      [
        {
          'tag_name': 'v2.0',
          'assets': [
            {
              'name': 'Caldo-arm64.apk',
              'browser_download_url': 'http://example.invalid/preferred.apk',
            },
            {
              'name': 'Caldo-universal.apk',
              'browser_download_url': 'https://example.invalid/fallback.apk',
            },
          ],
        },
      ],
      installed: '1.0',
      names: ['Caldo-arm64.apk', 'Caldo-universal.apk'],
    );

    expect(update?.file, Uri.parse('https://example.invalid/fallback.apk'));
  });

  test(
    'the default rollout keeps GitHub discovery and Android notices',
    () async {
      expect(Updates.instance.usesGithub, isTrue);
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const info = {'version': '2.51.0', 'abi': 'arm64-v8a'};
      final endpoint = Uri.parse(
        'https://api.github.com/repos/EgorPanteleev/Caldo/releases?per_page=20',
      );
      final client = _ReleaseClient({
        endpoint: [_release('v2.52.0')],
      });
      final updates = Updates.githubForTesting();
      final notices = <Map>[];
      messenger.setMockMethodCallHandler(_downloadsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
        switch (call.method) {
          case 'info':
            return info;
          case 'updateNotice':
            notices.add(call.arguments as Map);
            return null;
          default:
            fail('Unexpected update method ${call.method}');
        }
      });
      addTearDown(() {
        updates.stopListening();
        messenger.setMockMethodCallHandler(_updatesChannel, null);
        messenger.setMockMethodCallHandler(_downloadsChannel, null);
      });

      await HttpOverrides.runZoned(() async {
        updates.enable();
        expect(await updates.check(), UpdateCheck.available);
        expect(updates.offered.value?.version, '2.52.0');
        expect((await Updates.backgroundNotice(info))['version'], '2.52.0');
        expect(notices.single['version'], '2.52.0');
        client.replies[endpoint] = HttpStatus.notFound;
        expect(await updates.check(), UpdateCheck.failed);
        expect(updates.offered.value?.version, '2.52.0');
        expect(
          client.requests.map((request) => request.url),
          List.filled(3, endpoint),
        );
      }, createHttpClient: (_) => client);
    },
  );

  for (final (description, initialCatalog, arrivingVersion) in [
    ('a cold launch', null, '2.52.0'),
    ('an open app with an empty catalog', <Object>[], '2.52.0'),
    ('an open app with an older offer', [_release('v2.51.9')], '2.52.1'),
  ]) {
    test('Update from $description waits for the notified release', () async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await _lifecycle(AppLifecycleState.resumed);
      final dir = Directory.systemTemp.createTempSync('caldo-update-test-');
      final apk = File('${dir.path}/Caldo-$arrivingVersion.apk')..createSync();
      final announcements = StreamController<ReleasePublication>();
      final updates = Updates.forTesting(() => announcements.stream);
      final notices = <Map>[];
      final installed = Completer<String>();
      final initialNotice = Completer<void>();
      final staleNotice = Completer<void>();
      final downloads = <String>[];
      Map<String, String>? pendingAction = {
        'version': '2.52.0',
        'revision': '3',
      };

      messenger.setMockMethodCallHandler(_downloadsChannel, (call) async {
        switch (call.method) {
          case 'current':
            return null;
          case 'begin':
            downloads.add(call.arguments['version'] as String);
            expect(
              call.arguments['url'],
              'https://example.com/v$arrivingVersion/Caldo-arm64.apk',
            );
            return {'path': apk.path};
          default:
            fail('Unexpected download method ${call.method}');
        }
      });
      messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
        switch (call.method) {
          case 'info':
            return {
              'version': '2.51.0+42',
              'abi': 'arm64-v8a',
              'dir': dir.path,
            };
          case 'updateNotice':
            final notice = call.arguments as Map;
            notices.add(notice);
            if (notice['revision'] == '1') initialNotice.complete();
            if (notice['revision'] == '2') staleNotice.complete();
            return null;
          case 'takeUpdateAction':
            final requested = pendingAction;
            pendingAction = null;
            return requested;
          case 'install':
            installed.complete(call.arguments['path'] as String);
            return 'started';
          default:
            fail('Unexpected update method ${call.method}');
        }
      });
      addTearDown(() async {
        updates.stopListening();
        await announcements.close();
        await _lifecycle(AppLifecycleState.detached);
        messenger.setMockMethodCallHandler(_updatesChannel, null);
        messenger.setMockMethodCallHandler(_downloadsChannel, null);
        apk.deleteSync();
        dir.deleteSync();
      });

      updates.enable();
      if (initialCatalog == null) {
        await updates.takeNotificationAction();
      } else {
        announcements.add(ReleasePublication(1, initialCatalog));
        await initialNotice.future.timeout(const Duration(seconds: 5));
        expect(
          updates.offered.value?.version,
          initialCatalog.isEmpty ? null : '2.51.9',
        );
        // The Activity delivers a new intent to the existing Flutter engine.
        final handled = Completer<void>();
        await messenger.handlePlatformMessage(
          _updatesChannel.name,
          _updatesChannel.codec.encodeMethodCall(
            const MethodCall('updateRequested'),
          ),
          (_) => handled.complete(),
        );
        await handled.future.timeout(const Duration(seconds: 5));
      }
      expect(downloads, isEmpty);
      announcements.add(
        ReleasePublication(
          2,
          initialCatalog?.isEmpty == true ? [] : [_release('v2.52.0')],
        ),
      );
      await staleNotice.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(downloads, isEmpty);
      announcements.add(
        ReleasePublication(3, [
          _release('v$arrivingVersion', body: 'Calendrier amélioré'),
          _release('v2.51.1', body: '<!-- priority: high -->\nA skipped fix'),
        ]),
      );

      expect(
        await installed.future.timeout(const Duration(seconds: 5)),
        apk.path,
      );
      expect(downloads, [arrivingVersion]);
      final update = updates.offered.value!;
      expect(updates.available.value, same(update));
      expect(update.version, arrivingVersion);
      expect(update.notes.map((note) => (note.version, note.text)), [
        (arrivingVersion, 'Calendrier amélioré'),
        ('2.51.1', 'A skipped fix'),
      ]);
      expect(update.urgent, isTrue);
      expect(notices.last['version'], arrivingVersion);
      expect(notices.last['revision'], '3');
      expect(notices.last['action'], 'Update');
    });
  }

  for (final (label, releases, confirmedVersion) in [
    ('a withdrawal', <Object>[], null),
    ('an older compatible offer', [_release('v2.51.9')], '2.51.9'),
  ]) {
    test('Update consumes the tap when the catalog confirms $label', () async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await _lifecycle(AppLifecycleState.resumed);
      final announcements = StreamController<ReleasePublication>();
      final updates = Updates.forTesting(() => announcements.stream);
      final installCalls = <String>[];
      var received = Completer<void>();

      messenger.setMockMethodCallHandler(_downloadsChannel, (call) async {
        if (call.method == 'current') return null;
        expect(call.method, 'begin');
        installCalls.add('begin');
        return {'path': '/cache/updates/Caldo-2.53.0.apk'};
      });
      messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
        switch (call.method) {
          case 'info':
            return {'version': '2.51.0', 'abi': 'arm64-v8a'};
          case 'updateNotice':
            received.complete();
            return null;
          case 'takeUpdateAction':
            return {'version': '2.52.0', 'revision': '3'};
          case 'install':
            installCalls.add('install');
            return 'started';
          default:
            fail('Unexpected update method ${call.method}');
        }
      });
      addTearDown(() async {
        updates.stopListening();
        await announcements.close();
        await _lifecycle(AppLifecycleState.detached);
        messenger.setMockMethodCallHandler(_updatesChannel, null);
        messenger.setMockMethodCallHandler(_downloadsChannel, null);
      });

      Future<void> announce(ReleasePublication publication) async {
        received = Completer<void>();
        announcements.add(publication);
        await received.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
      }

      updates.enable();
      await updates.takeNotificationAction();
      await announce(const ReleasePublication(2, []));
      await announce(ReleasePublication(4, releases));
      expect(updates.offered.value?.version, confirmedVersion);
      await announce(ReleasePublication(5, [_release('v2.53.0')]));
      expect(updates.offered.value?.version, '2.53.0');
      expect(installCalls, isEmpty);
    });
  }

  test(
    'a broken stream keeps the offer and reconnects only when visible',
    () async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final streams = <StreamController<ReleasePublication>>[];
      final reconnected = Completer<void>();
      final initial = Completer<void>();
      final withdrawn = Completer<void>();
      final updates = Updates.forTesting(() {
        final stream = StreamController<ReleasePublication>();
        streams.add(stream);
        if (streams.length == 2) reconnected.complete();
        return stream.stream;
      });
      messenger.setMockMethodCallHandler(_downloadsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
        switch (call.method) {
          case 'info':
            return {'version': '2.51.0', 'abi': 'arm64-v8a'};
          case 'updateNotice':
            final notice = call.arguments as Map;
            if (notice['version'] == null) {
              withdrawn.complete();
            } else {
              initial.complete();
            }
            return null;
          default:
            throw StateError('Unexpected update method ${call.method}');
        }
      });
      addTearDown(() async {
        updates.stopListening();
        for (final stream in streams) {
          await stream.close();
        }
        await _lifecycle(AppLifecycleState.detached);
        messenger.setMockMethodCallHandler(_updatesChannel, null);
        messenger.setMockMethodCallHandler(_downloadsChannel, null);
      });

      await _lifecycle(AppLifecycleState.resumed);
      updates.enable();
      streams.single.add(ReleasePublication(1, [_release('v2.52.0')]));
      await initial.future;
      expect(updates.offered.value?.version, '2.52.0');
      final offer = updates.offered.value;
      streams.single.addError(const HttpException('offline'));
      await streams.single.close();
      expect(updates.offered.value, same(offer));
      await reconnected.future.timeout(const Duration(seconds: 5));

      await _lifecycle(AppLifecycleState.paused);
      expect(streams.last.hasListener, isFalse);
      expect(streams, hasLength(2));
      await _lifecycle(AppLifecycleState.resumed);
      expect(streams, hasLength(3));
      streams.last.add(const ReleasePublication(2, []));
      await withdrawn.future;
      expect(updates.offered.value, isNull);
      expect(updates.available.value, isNull);
    },
  );

  testWidgets('a hidden app leaves the transfer with Android', (tester) async {
    final updates = Updates.forTesting();
    final messenger = tester.binding.defaultBinaryMessenger;
    const path = '/cache/updates/Caldo-2.9.8.apk';
    const url = 'https://example.com/Caldo-arm64.apk';
    final calls = <String>[];
    String? requestedUrl;
    String? installedPath;
    var completed = false;
    messenger.setMockMethodCallHandler(_downloadsChannel, (call) async {
      calls.add(
        call.arguments is Map && call.arguments['id'] != null
            ? '${call.method}:${call.arguments['id']}'
            : call.method,
      );
      switch (call.method) {
        case 'begin':
          requestedUrl = call.arguments['url'] as String;
          return {'id': 42};
        case 'status':
          return completed ? {'path': path} : {'progress': 0.25};
        case 'clear':
          return null;
        default:
          fail('Unexpected download method ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
      calls.add(call.method);
      installedPath = call.arguments['path'] as String;
      return 'started';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_downloadsChannel, null);
      messenger.setMockMethodCallHandler(_updatesChannel, null);
    });
    await _lifecycle(AppLifecycleState.resumed);
    final update = Update('2.9.8', Uri.parse(url));
    final waiting = updates.start(update);
    await tester.pump();
    expect(updates.progress.value, 0.25);
    expect(requestedUrl, url);
    await _lifecycle(AppLifecycleState.paused);

    completed = true;
    await tester.pump(const Duration(seconds: 5));
    await updates.start(update);
    expect(calls, ['begin', 'status:42']);

    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    await waiting;
    expect(calls, ['begin', 'status:42', 'status:42', 'install', 'clear:42']);
    expect(installedPath, path);
    expect(updates.progress.value, isNull);
    expect(updates.hitch.value, isNull);
  });

  for (final alreadyInstalled in [false, true]) {
    testWidgets(
      alreadyInstalled
          ? 'a fresh app clears a download for its installed version'
          : 'a fresh app picks up the queued APK and keeps install permission flow',
      (tester) async {
        final updates = Updates.forTesting();
        final messenger = tester.binding.defaultBinaryMessenger;
        const path = '/cache/updates/Caldo-2.9.8.apk';
        final calls = <String>[];
        String? installedPath;
        messenger.setMockMethodCallHandler(_downloadsChannel, (call) async {
          calls.add(
            call.arguments is Map && call.arguments['id'] != null
                ? '${call.method}:${call.arguments['id']}'
                : call.method,
          );
          switch (call.method) {
            case 'current':
              return {
                'id': 42,
                'update': jsonEncode({
                  'version': '2.9.8',
                  'file': 'https://example.com/Caldo-arm64.apk',
                  'urgent': false,
                  'notes': [
                    ['2.9.8', 'A fix'],
                  ],
                }),
              };
            case 'status':
              return {'path': path};
            case 'clear':
              return null;
            default:
              fail('Unexpected download method ${call.method}');
          }
        });
        messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
          calls.add(call.method);
          if (call.method == 'info') {
            return {'version': alreadyInstalled ? '2.9.8+123' : '2.9.7'};
          }
          installedPath = call.arguments['path'] as String;
          return 'needs-permission';
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(_downloadsChannel, null);
          messenger.setMockMethodCallHandler(_updatesChannel, null);
          _updatesChannel.setMethodCallHandler(null);
        });
        await _lifecycle(AppLifecycleState.paused);
        updates.enable();
        try {
          await tester.pump();
          if (alreadyInstalled) {
            expect(calls, ['current', 'info', 'clear:42']);
            expect(updates.offered.value, isNull);
            expect(updates.progress.value, isNull);
            return;
          }
          expect(calls, ['current', 'info']);
          expect(updates.offered.value?.notes.single.text, 'A fix');
          expect(updates.offered.value?.urgent, isFalse);

          await _lifecycle(AppLifecycleState.resumed);
          await tester.pump();
          expect(calls, [
            'current',
            'info',
            'status:42',
            'install',
            'clear:42',
          ]);
          expect(installedPath, path);
          expect(updates.progress.value, isNull);
          expect(updates.hitch.value, InstallHitch.allow);
        } finally {
          updates.stopListening();
        }
      },
    );
  }

  testWidgets('a retiring engine clears only the job it installed', (
    tester,
  ) async {
    final old = Updates.forTesting();
    final replacement = Updates.forTesting();
    final messenger = tester.binding.defaultBinaryMessenger;
    final oldInstall = Completer<String>();
    final polled = <int>[];
    final cleared = <int>[];
    int? active = 1;
    var ready = false;
    messenger.setMockMethodCallHandler(_downloadsChannel, (call) async {
      switch (call.method) {
        case 'begin':
          return {'id': active};
        case 'current':
          return {
            'id': active,
            'update': jsonEncode({
              'version': '2.9.9',
              'file': 'https://example.com/new.apk',
              'urgent': false,
              'notes': [],
            }),
          };
        case 'status':
          final id = call.arguments['id'] as int;
          polled.add(id);
          if (id == 1) return {'path': '/updates/old.apk'};
          return ready ? {'path': '/updates/new.apk'} : {'progress': 0.25};
        case 'clear':
          final id = call.arguments['id'] as int;
          cleared.add(id);
          if (id == active) active = null;
          return null;
        default:
          fail('Unexpected download method ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
      if (call.method == 'info') return {'version': '2.9.7'};
      if (call.arguments['path'] == '/updates/old.apk') {
        return oldInstall.future;
      }
      return 'started';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_downloadsChannel, null);
      messenger.setMockMethodCallHandler(_updatesChannel, null);
      _updatesChannel.setMethodCallHandler(null);
    });
    await _lifecycle(AppLifecycleState.resumed);
    final retiring = old.start(
      Update('2.9.8', Uri.parse('https://example.com/old.apk')),
    );
    await tester.pump();
    expect(polled, [1]);

    active = 2;
    replacement.enable();
    try {
      await tester.pump();
      expect(replacement.progress.value, 0.25);
      expect(polled, [1, 2]);

      oldInstall.complete('started');
      await retiring;
      expect(cleared, [1]);
      expect(active, 2);

      ready = true;
      await tester.pump(const Duration(milliseconds: 500));
      expect(polled, [1, 2, 2]);
      expect(cleared, [1, 2]);
      expect(replacement.hitch.value, isNull);
    } finally {
      replacement.stopListening();
    }
  });

  test('the newest release is offered, with every skipped one\'s notes', () {
    final update = ReleaseCatalog.pick(
      [
        _release('v2.10.0', body: 'Ten\r\n'),
        _release('v2.9.8', body: '<!-- priority: high -->\nNew:\n\n- Fix'),
        _release('v2.9.7'),
        _release('v2.9.6', body: 'Installed already'),
        _release('v2.11.0', prerelease: true),
      ],
      installed: '2.9.6',
      names: _phone,
    )!;
    expect(update.version, '2.10.0');
    expect(update.file.path, '/v2.10.0/Caldo-arm64.apk');
    // Newest first; one with nothing to say leaves no heading.
    expect([for (final n in update.notes) n.version], ['2.10.0', '2.9.8']);
    expect(update.notes.first.text, 'Ten');
    // The mark is read, then taken out of what is shown.
    expect(update.notes.last.text, 'New:\n\n- Fix');
    // One urgent release on the way makes the whole update urgent.
    expect(update.urgent, isTrue);
  });

  test('nothing newer, or no file for this device, is no update', () {
    expect(
      ReleaseCatalog.pick(
        [_release('v2.9.6')],
        installed: '2.9.6',
        names: _phone,
      ),
      isNull,
    );
    expect(
      ReleaseCatalog.pick(
        [_release('v2.9.7')],
        installed: '2.9.6',
        names: [ReleaseCatalog.linuxFile],
      ),
      isNull,
    );
    final plain = ReleaseCatalog.pick(
      [_release('v2.9.7', body: 'priority: high, in words')],
      installed: '2.9.6',
      names: _phone,
    )!;
    expect(plain.urgent, isFalse);
  });

  test('each device is offered its latest compatible stable release', () {
    const linux = ReleaseCatalog.linuxFile;
    final releases = [
      _release('v2.10.0', body: '<!-- priority: high -->\nAndroid only'),
      _release('v2.9.9', body: 'Both platforms', files: [linux, ..._phone]),
      _release('v2.9.8', body: '<!-- priority: high -->\nEarlier fix'),
      _release('v99.example', files: [linux]),
    ];
    final selected = ReleaseCatalog.pick(
      releases,
      installed: '2.9.7',
      names: [linux],
    )!;
    expect(selected.version, '2.9.9');
    expect(selected.notes.map((note) => note.text), [
      'Both platforms',
      'Earlier fix',
    ]);
    expect(selected.urgent, isTrue);
    final afterFix = ReleaseCatalog.pick(
      releases,
      installed: '2.9.8',
      names: [linux],
    )!;
    expect(afterFix.urgent, isFalse);
    final android = ReleaseCatalog.pick(
      releases,
      installed: '2.9.8',
      names: _phone,
    )!;
    expect(android.version, '2.10.0');
    expect(android.urgent, isTrue);
  });

  test('Later puts off that version only, never an urgent one', () {
    final updates = Updates.instance;
    final file = Uri.parse('https://example.com/a.apk');
    updates.later(Update('2.9.7', file));
    expect(updates.isPutOff(Update('2.9.7', file)), isTrue);
    expect(updates.isPutOff(Update('2.9.8', file)), isFalse);
    updates.later(Update('2.9.9', file, urgent: true));
    expect(updates.isPutOff(Update('2.9.9', file, urgent: true)), isFalse);
    expect(updates.offered.value, isNull);
  });

  test('a Linux rollback warning follows only the failed archive', () {
    final updates = Updates.forTesting();
    final file = Uri.parse('https://example.com/Caldo-linux-x64.tar.gz');
    final failed = Update('2.9.7', file, linuxSha256: 'a' * 64);
    updates.hitch.value = InstallHitch.rolledBack;
    updates.offer(failed);
    expect(updates.hitch.value, InstallHitch.rolledBack);
    updates.offer(Update('2.9.8', file, linuxSha256: 'b' * 64));
    expect(updates.hitch.value, isNull);
    updates.offer(failed);
    expect(updates.hitch.value, InstallHitch.rolledBack);
    updates.offer(null);
    expect(updates.hitch.value, isNull);
  });

  group('update prompt', () {
    final updates = Updates.instance;
    final file = Uri.parse('https://example.com/a.apk');

    tearDown(() {
      updates.offered.value = null;
      updates.progress.value = null;
      updates.hitch.value = null;
    });

    Future<void> pump(
      WidgetTester tester,
      GlobalKey<NavigatorState> navigator, {
      ThemeData? theme,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme ?? AppTheme.dark(AppAccent.presets.first),
          navigatorKey: navigator,
          builder: (context, child) => ValueListenableBuilder<Update?>(
            valueListenable: updates.offered,
            builder: (context, update, _) => UpdatePrompt(
              update: update,
              navigator: navigator,
              child: DeskKeys(navigator: navigator, wide: true, child: child!),
            ),
          ),
          home: const Scaffold(body: Text('Home')),
        ),
      );
    }

    for (final urgent in [false, true]) {
      testWidgets(
        '${urgent ? 'urgent' : 'regular'} rollback offers the matching release and retry',
        (tester) async {
          final update = Update('2.9.7', file, urgent: urgent);
          updates.hitch.value = InstallHitch.rolledBack;
          if (urgent) {
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.dark(AppAccent.presets.first),
                home: UpdateWall(update: update),
              ),
            );
          } else {
            updates.offered.value = update;
            await pump(tester, GlobalKey<NavigatorState>());
          }
          await tester.pumpAndSettle();
          expect(
            find.text('Update failed. Caldo reopened the previous version.'),
            findsOneWidget,
          );
          expect(find.text('Update').hitTestable(), findsOneWidget);
          expect(find.text('Later'), urgent ? findsNothing : findsOneWidget);
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          String? page;
          messenger.setMockMethodCallHandler(_updatesChannel, (call) async {
            expect(call.method, 'open');
            page = (call.arguments as Map)['url'] as String;
            return true;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(_updatesChannel, null),
          );
          await tester.tap(find.text('GitHub'));
          await tester.pumpAndSettle();
          expect(
            page,
            'https://github.com/EgorPanteleev/Caldo/releases/tag/v2.9.7',
          );
          updates.hitch.value = InstallHitch.failed;
          await tester.pump();
          expect(find.text('GitHub'), findsNothing);
          expect(
            find.text('Download failed — tap to try again'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        '${urgent ? 'urgent' : 'regular'} update keeps the unfilled track visible',
        (tester) async {
          tester.view.physicalSize = const Size(411, 731);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final accent = AppAccent.presets.first;
          final look = Look.defaults.withColour(
            Surface.field,
            Brightness.dark,
            accent.color,
          );
          final theme = AppTheme.dark(accent, look: look);
          final update = Update('2.9.7', file, urgent: urgent);
          if (urgent) {
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: UpdateWall(update: update),
              ),
            );
          } else {
            updates.offered.value = update;
            await pump(tester, GlobalKey<NavigatorState>(), theme: theme);
            await tester.pumpAndSettle();
          }

          final bar = find.byType(LinearProgressIndicator);
          final painted = find.descendant(
            of: bar,
            matching: find.byType(CustomPaint),
          );
          for (final fraction in [0.25, 0.75]) {
            updates.progress.value = fraction;
            await tester.pump();
            expect(
              find.text('Downloading… ${(fraction * 100).round()}%'),
              findsOneWidget,
            );
            final barWidth = tester.getSize(painted).width;
            PaintPatternPredicate segment(double expectedWidth, bool filled) =>
                (method, args) {
                  final width = switch (method) {
                    #drawRect => (args[0] as Rect).width,
                    #drawRRect => (args[0] as RRect).width,
                    _ => null,
                  };
                  return width == expectedWidth &&
                      ((args[1] as Paint).color.toARGB32() ==
                              accent.color.toARGB32()) ==
                          filled;
                };
            expect(
              tester.renderObject(painted),
              paints
                ..something(segment(barWidth, false))
                ..something(segment(barWidth * fraction, true)),
            );
          }
        },
      );
    }

    testWidgets('opens with notes and blocks the current screen until Later', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      await pump(tester, navigator);
      var taps = 0;
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: TextButton(
                onPressed: () => taps++,
                child: const Text('Working screen'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final workingScreen = find.text('Working screen', skipOffstage: false);
      final outside = tester.getCenter(workingScreen);

      updates.offered.value = Update(
        '2.9.8',
        file,
        notes: const [
          ReleaseNotes('2.9.8', 'New:\n\n- Attachments sync.'),
          ReleaseNotes('2.9.7', 'Fixes:\n- A crash'),
        ],
      );
      await tester.pumpAndSettle();

      final dialog = find.byType(PopupDialog);
      expect(dialog, findsOneWidget);
      expect(tester.getCenter(dialog), const Offset(400, 300));
      // The screen behind blurred, by the dim as built for it.
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is SurfaceBox && w.surface == Surface.dim,
          ),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(find.text("What's new"), findsOneWidget);
      expect(find.text('Attachments sync.'), findsOneWidget);
      expect(find.text('A crash'), findsOneWidget);
      expect(find.text('2.9.7'), findsOneWidget);

      await tester.tapAt(outside);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      expect(taps, 0);

      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      await tester.tap(workingScreen);
      expect(taps, 1);
      expect(updates.offered.value, isNull);
    });

    testWidgets('an update arriving while typing keeps the keyboard open', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      await pump(tester, navigator);
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: TextField()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Draft');
      tester.view.viewInsets = FakeViewPadding(
        bottom: 250 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      updates.offered.value = Update('2.9.9', file);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(find.text('Draft'), findsOneWidget);
    });

    testWidgets('long notes scroll on a phone with both actions visible', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 460);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      updates.offered.value = Update(
        '2.9.7',
        file,
        notes: [
          ReleaseNotes('2.9.7', '${'- A change\n' * 30}- The last change'),
        ],
      );
      await pump(tester, GlobalKey<NavigatorState>());
      await tester.pumpAndSettle();

      expect(find.text('Update').hitTestable(), findsOneWidget);
      expect(find.text('Later').hitTestable(), findsOneWidget);
      final lastChange = find.text('The last change');
      expect(lastChange.hitTestable(), findsNothing);
      await tester.dragUntilVisible(
        lastChange,
        find.byType(SingleChildScrollView),
        const Offset(0, -160),
      );
      expect(lastChange.hitTestable(), findsOneWidget);
      expect(find.text('Update').hitTestable(), findsOneWidget);
      expect(find.text('Later').hitTestable(), findsOneWidget);
    });

    testWidgets('Update starts the installer flow and shows a failure', (
      tester,
    ) async {
      const channel = _downloadsChannel;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var attempts = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'begin');
        attempts++;
        throw PlatformException(code: 'update-download');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      updates.offered.value = Update('2.9.7', file);
      await pump(tester, GlobalKey<NavigatorState>());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(updates.hitch.value, InstallHitch.failed);
      expect(find.byType(PopupDialog), findsOneWidget);
      expect(find.text('Update').hitTestable(), findsOneWidget);
      expect(find.text('Later').hitTestable(), findsOneWidget);
    });

    testWidgets('an urgent one bars the app, with no Later', (tester) async {
      tester.view.physicalSize = const Size(411, 731);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: UpdateWall(
            update: Update(
              '2.9.7',
              file,
              notes: const [ReleaseNotes('2.9.7', '- A fix that matters')],
              urgent: true,
            ),
          ),
        ),
      );
      expect(find.text('Important'), findsOneWidget);
      expect(
        find.text("Caldo can't be used until this update is installed"),
        findsOneWidget,
      );
      expect(find.text('A fix that matters'), findsOneWidget);
      expect(find.text('Update'), findsOneWidget);
      expect(find.text('Later'), findsNothing);
    });
  });
}
