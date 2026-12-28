import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_transfer.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/chat_uploads.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/chat_transfer_overlay.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:supabase/supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('caldo/backup');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final portrait = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABQAAAAoCAIAAABxU02MAAAAJElEQVR4nGMICW8gGzGMah7V'
    'PKp5VPOo5lHNo5pHNY9qJhcBAGZzpo4L92TVAAAAAElFTkSuQmCC',
  );
  final landscape = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
    'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
  );
  final root = Directory.systemTemp.createTempSync('caldo-chat-photos');
  messenger.setMockMethodCallHandler(channel, (_) async => root.path);
  tearDownAll(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  Future<SupabaseClient> signIn(
    String server,
    String user,
    MockClientHandler handle,
  ) async {
    final client = SupabaseClient(
      server,
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
        disconnectOnEmptyChannelsAfter: Duration.zero,
      ),
      httpClient: MockClient(handle),
    );
    addTearDown(client.dispose);
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': 'token',
        'token_type': 'bearer',
        'user': {'id': user},
      }),
    );
    return client;
  }

  test(
    'attachment dimensions follow the image header and JPEG orientation',
    () {
      expect(ChatFiles.shapeOf(landscape), (width: 40, height: 20));
      expect(ChatFiles.shapeOf(portrait.sublist(0, 20)), isNull);
      final jpeg = Uint8List.fromList([
        0xFF, 0xD8,
        0xFF, 0xE1, 0, 34, // EXIF block
        ...'Exif'.codeUnits, 0, 0,
        0x49, 0x49, 42, 0, 8, 0, 0, 0, // little-endian TIFF
        1, 0, // one entry in the first IFD
        0x12, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, // orientation 6
        0, 0, 0, 0,
        0xFF, 0xC0, 0, 8, 8, 0, 20, 0, 40, 0, // stored 40 × 20
      ]);
      expect(ChatFiles.shapeOf(jpeg), (width: 20, height: 40));
      expect(ChatFiles.shapeOf(jpeg.sublist(0, jpeg.length - 1)), isNull);
      expect(ChatFiles.shapeIn({'width': 0, 'height': 40}), isNull);
      expect(ChatFiles.shapeIn({'width': '20', 'height': 40}), isNull);
    },
  );

  group('chat upload recovery', () {
    const files = [
      Attachment(
        file: 'video/a.mp4',
        name: 'a.mp4',
        mime: 'video/mp4',
        size: 5,
      ),
      Attachment(
        file: 'log/a.json',
        name: 'a.json',
        mime: 'application/json',
        size: 5,
      ),
    ];
    final agents = Agents.instance;
    final attachments = Attachments.instance;
    final requests = <String>[];

    setUp(() async {
      requests.clear();
      final oldDir = attachments.dir;
      attachments.dir = p.join(root.path, 'recovery');
      addTearDown(() {
        attachments.dir = oldDir;
        agents.clientForTest = null;
      });
      for (final file in files) {
        final copy = attachments.fileOf(file)!;
        await copy.parent.create(recursive: true);
        await copy.writeAsString('bytes');
      }
    });

    Future<void> connect(MockClientHandler handle) async {
      agents.clientForTest = await signIn('https://local.invalid', 'me', (
        request,
      ) {
        requests.add(request.url.pathSegments.last);
        return handle(request);
      });
    }

    test('only the interrupted file repeats before one inbox insert', () async {
      await connect((request) async {
        if (requests.last == 'chat_in') {
          final row = jsonDecode(request.body) as Map;
          expect(row['data'], 'Recording');
          expect(
            [for (final file in row['files']) file['key']],
            ['retry/video', 'retry/log'],
          );
          return http.Response('', 201, request: request);
        }
        expect(request.headers['x-upsert'], 'true');
        expect(
          request.url.path,
          '/storage/v1/object/chat-files/me/retry/${requests.last}',
        );
        if (requests.length == 2) throw http.ClientException('Disconnected');
        if (requests.length == 3) return http.Response('Busy', 503);
        return http.Response('{"Key":"me/retry/${requests.last}"}', 200);
      });
      await agents.line('retry', 'Recording', files: files);
      expect(requests, ['video', 'log', 'log', 'log', 'chat_in']);
    });

    test(
      'counts payload bytes across chunks without the multipart envelope',
      () async {
        final data = Uint8List(350000);
        await attachments.fileOf(files.first)!.writeAsBytes(data);
        final received = Completer<void>();
        final release = Completer<void>();
        await connect((request) async {
          if (requests.last == 'chat_in') {
            return http.Response('', 201, request: request);
          }
          expect(request.bodyBytes.length, greaterThan(data.length));
          expect(request.headers['authorization'], 'Bearer token');
          received.complete();
          await release.future;
          return http.Response('{"Key":"me/chunks/video"}', 200);
        });
        final feed = TalkFeed.held('chunks', []);
        addTearDown(feed.dispose);
        final send = agents.line(
          'chunks',
          '',
          over: feed,
          files: [files.first],
        );
        final upload = agents.uploadOf('chunks', feed.items.single.id)!;
        final counts = <ChatBytes>[];
        upload.addListener(() {
          final transfer = upload.transfer;
          transfer?.addListener(() {
            if (transfer.value case final progress?) counts.add(progress);
          });
        });
        await received.future;
        expect(counts.first, (bytes: 0, total: files.first.size));
        expect(counts.last.bytes, data.length);
        expect(counts.length, greaterThan(2));
        expect(
          counts.skip(1).every((progress) => progress.total == data.length),
          isTrue,
        );
        release.complete();
        await send;
        expect(upload.value, isNull);
      },
    );

    test('a sustained outage stops with both copies still available', () async {
      await connect((_) async => http.Response('Unavailable', 500));
      await expectLater(
        agents.line('outage', '', files: files),
        throwsA(
          isA<ChatUploadFailure>().having(
            (e) => e.temporary,
            'temporary',
            isTrue,
          ),
        ),
      );
      expect(requests, ['video', 'video', 'video']);
      expect(files.every(attachments.has), isTrue);
    });

    test('changing clients cancels the next attempt', () async {
      final next = await signIn(
        'https://other.invalid',
        'me',
        (_) async => fail('Wrong client'),
      );
      await connect((_) async {
        agents.clientForTest = next;
        return http.Response('Busy', 503);
      });
      await expectLater(
        agents.line('switch', '', files: files),
        throwsStateError,
      );
      expect(requests, ['video']);
    });
  });

  test(
    'cancelled video reads never cache a partial download and can retry',
    () async {
      const key = 'clips/movie';
      final started = Completer<void>();
      final response = Completer<http.Response>();
      var downloads = 0;
      final client = await signIn('https://video.invalid', 'me', (
        request,
      ) async {
        expect(request.url.path, '/storage/v1/object/chat-files/me/$key');
        if (++downloads == 1) {
          started.complete();
          return response.future;
        }
        return http.Response('movie', 200);
      });
      final feed = TalkFeed.held('clips', [], client: client);
      addTearDown(feed.dispose);
      final first = feed.video(key, 5);
      await started.future;
      final download = feed.downloadOf(key)!;
      expect(download.value, (bytes: 0, total: 5));
      download.addListener(() {
        if (download.value?.bytes == 5) download.cancel();
      });
      response.complete(http.Response('stale', 200));
      await expectLater(first, throwsA(isA<ChatTransferCancelled>()));
      expect(feed.downloadOf(key), isNull);
      final movie = await feed.video(key, 5);
      expect(await movie.readAsString(), 'movie');
      expect((await feed.video(key, 5)).path, movie.path);
      expect(downloads, 2);
      await expectLater(feed.video('other/movie', 5), throwsStateError);
    },
  );

  test('a picked photo is sized locally before its upload finishes', () async {
    final uploads = <Completer<http.Response>>[
      Completer<http.Response>(),
      Completer<http.Response>(),
    ];
    final deliveries = <Map>[];
    var started = 0;
    final client = await signIn('https://local.invalid', 'me', (request) async {
      if (request.method == 'POST' &&
          request.url.path.startsWith('/storage/v1/object/')) {
        return uploads[started++].future;
      }
      if (request.method == 'GET' && request.url.path.startsWith('/rest/v1/')) {
        return http.Response('[]', 200, request: request);
      }
      if (request.url.path == '/rest/v1/chat_in') {
        deliveries.add(jsonDecode(request.body) as Map);
        return http.Response('', 201, request: request);
      }
      fail('Unexpected request ${request.method} ${request.url.path}');
    });
    final agents = Agents.instance..clientForTest = client;
    final attachments = Attachments.instance;
    final oldDir = attachments.dir;
    attachments.dir = p.join(root.path, 'picked');
    addTearDown(() {
      attachments.dir = oldDir;
      agents.clientForTest = null;
    });
    const photo = Attachment(
      file: 'one/portrait.png',
      name: 'portrait.png',
      mime: 'image/png',
      size: 95,
    );
    final picked = attachments.fileOf(photo)!;
    await picked.parent.create(recursive: true);
    await picked.writeAsBytes(portrait);

    final original = agents.talk('outgoing');
    final failed = agents.line('outgoing', '', over: original, files: [photo]);
    final failure = expectLater(
      failed,
      throwsA(
        isA<ChatUploadFailure>().having(
          (e) => e.temporary,
          'temporary',
          isFalse,
        ),
      ),
    );
    final pending = original.items.single;
    original.dispose();
    final feed = agents.talk('outgoing');
    addTearDown(feed.dispose);
    expect(feed.items.single.id, pending.id);
    expect(feed.items.single.body['files'], pending.body['files']);
    expect(agents.uploadOf('outgoing', pending.id), isNotNull);
    final showing = await feed.photo('outgoing/one');
    expect(showing.size, const Size(20, 40));
    expect(showing.image, isA<FileImage>());
    expect(deliveries, isEmpty);
    uploads[0].complete(http.Response('{"message":"refused"}', 403));
    await failure;
    expect(agents.uploadOf('outgoing', pending.id), isNull);
    expect(feed.items, isEmpty);
    final afterFailure = agents.talk('outgoing');
    expect(afterFailure.items, isEmpty);
    afterFailure.dispose();
    expect(deliveries, isEmpty);

    final retry = agents.line('outgoing', '', over: feed, files: [photo]);
    uploads[1].complete(http.Response('{"Key":"me/outgoing/one"}', 200));
    await retry;
    expect(started, 2);
    expect(deliveries.single['files'], [
      {
        'key': 'outgoing/one',
        'name': 'portrait.png',
        'mime': 'image/png',
        'size': 95,
        'width': 20,
        'height': 40,
      },
    ]);
    await picked.delete();
    final reopened = TalkFeed.held('outgoing', [], client: client);
    addTearDown(reopened.dispose);
    expect((await reopened.photo('outgoing/one')).size, const Size(20, 40));
  });

  test(
    'a downloaded photo survives reopening and is scoped to its owner',
    () async {
      const server = 'https://remote.invalid';
      const key = 'photo-chat/photo';
      var downloads = 0;
      final client = await signIn(server, 'me', (request) async {
        expect(request.url.path, '/storage/v1/object/chat-files/me/$key');
        downloads++;
        return http.Response.bytes(landscape, 200);
      });
      final feed = TalkFeed.held('photo-chat', [], client: client);
      addTearDown(feed.dispose);
      final first = await feed.photo(key);
      expect(first.size, const Size(40, 20));
      expect(first.image, isA<FileImage>());
      expect(downloads, 1);
      final file = (first.image as FileImage).file;
      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      await file.setLastModified(lastWeek);

      final offline = await signIn(server, 'me', (_) async {
        fail('A photo already on disk should open offline');
      });
      final reopened = TalkFeed.held('photo-chat', [], client: offline);
      addTearDown(reopened.dispose);
      expect(reopened.knownPhoto(key)?.size, const Size(40, 20));
      expect((await reopened.photo(key)).image, first.image);
      for (
        var i = 0;
        i < 50 &&
            (await file.lastModified()).isBefore(
              lastWeek.add(const Duration(days: 1)),
            );
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        (await file.lastModified()).isAfter(
          lastWeek.add(const Duration(days: 1)),
        ),
        isTrue,
      );
      await expectLater(reopened.photo('other-chat/photo'), throwsStateError);

      for (final (host, user) in [
        (server, 'other'),
        ('https://other.invalid', 'me'),
      ]) {
        final other = await signIn(host, user, (request) async {
          expect(request.url.path, '/storage/v1/object/chat-files/$user/$key');
          return http.Response.bytes(portrait, 200);
        });
        final otherFeed = TalkFeed.held('photo-chat', [], client: other);
        addTearDown(otherFeed.dispose);
        expect(otherFeed.knownPhoto(key), isNull);
        expect((await otherFeed.photo(key)).size, const Size(20, 40));
      }
    },
  );

  testWidgets(
    'wide chat limits left-aligned text and photos to half the pane',
    (tester) async {
      const chat = 'left-inset';
      const key = '$chat/landscape';
      const name = 'left-inset.png';
      final words = List.filled(26, 'Readable chat').join(' ');
      final client = (await tester.runAsync(
        () => signIn('https://left-inset.invalid', 'me', (request) async {
          expect(request.url.path, '/storage/v1/object/chat-files/me/$key');
          return http.Response.bytes(landscape, 200);
        }),
      ))!;
      final feed = TalkFeed.held(chat, [
        ChatItem(id: 'user', seq: 1, kind: 'user', body: {'text': words}),
        ChatItem(id: 'reply', seq: 2, kind: 'text', body: {'text': words}),
        const ChatItem(
          id: 'photo',
          seq: 3,
          kind: 'user',
          body: {
            'files': [
              {
                'key': key,
                'name': name,
                'mime': 'image/png',
                'width': 40,
                'height': 20,
              },
            ],
          },
        ),
        const ChatItem(id: 'short', seq: 4, kind: 'text', body: {'text': 'OK'}),
      ], client: client);
      addTearDown(feed.dispose);
      await tester.runAsync(() => feed.photo(key));

      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Widget transcript({required bool wide}) => MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(left: 160),
            child: Desk(
              wide: wide,
              child: TalkView(
                feed: feed,
                working: false,
                onAnswer: (_, _, _) {},
              ),
            ),
          ),
        ),
      );
      Finder bubble(String text, Surface surface) => find.ancestor(
        of: find.text(text, findRichText: true),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == surface,
        ),
      );

      final outgoing = bubble(words, Surface.bubble);
      final incoming = bubble(words, Surface.chatCards);
      final short = bubble('OK', Surface.chatCards);
      final photo = find.byWidgetPredicate(
        (w) => w is Image && w.semanticLabel == name,
      );
      final pane = find.byType(TalkView);

      for (final width in [1060.0, 1560.0]) {
        tester.view.physicalSize = Size(width, 780);
        await tester.pumpWidget(transcript(wide: true));
        await tester.pumpAndSettle();
        final conversation = tester.getRect(pane);
        final columnWidth = min(640.0, conversation.width / 2);
        for (final message in [outgoing, incoming, short, photo]) {
          final bounds = tester.getRect(message);
          expect(bounds.left, closeTo(conversation.left + 16, 0.1));
          expect(
            bounds.right,
            lessThanOrEqualTo(conversation.left + columnWidth - 16 + 0.1),
          );
        }
        expect(
          tester.getSize(incoming).width,
          closeTo((columnWidth - 32) * 0.94, 1),
        );
        expect(
          tester.getSize(outgoing).width,
          closeTo((columnWidth - 32) * 0.85, 1),
        );
        expect(tester.getSize(short).width, lessThan(100));
        expect(tester.getSize(photo).aspectRatio, closeTo(1.91, 0.001));
      }

      tester.view.physicalSize = const Size(660, 780);
      await tester.pumpWidget(transcript(wide: false));
      await tester.pumpAndSettle();
      expect(tester.getRect(incoming).left, inInclusiveRange(176, 204));
      expect(tester.getRect(outgoing).right, inInclusiveRange(608, 644));
      expect(tester.getRect(photo).right, closeTo(644, 0.1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('photo reserves space and can reopen an evicted original', (
    tester,
  ) async {
    const key = 'eviction/photo';
    const name = 'photo.png';
    final initial = Completer<http.Response>();
    final replacement = Completer<http.Response>();
    var downloads = 0;
    final client = (await tester.runAsync(
      () => signIn('https://eviction.invalid', 'me', (request) async {
        expect(request.url.path, '/storage/v1/object/chat-files/me/$key');
        if (++downloads == 1) return initial.future;
        return replacement.future;
      }),
    ))!;
    final feed = TalkFeed.held('eviction', const [
      ChatItem(
        id: 'm1',
        seq: 1,
        kind: 'text',
        body: {
          'files': [
            {
              'key': key,
              'name': name,
              'mime': 'image/png',
              'width': 40,
              'height': 20,
            },
          ],
        },
      ),
    ], client: client);
    addTearDown(feed.dispose);

    Finder decodedIn(Finder parent) => find.descendant(
      of: parent,
      matching: find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
    );
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 100 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      expect(ready(), isTrue);
    }

    final photo = find.byWidgetPredicate(
      (widget) => widget is Image && widget.semanticLabel == name,
    );
    final viewer = find.byType(Dialog);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
          ),
        ),
      );
      await waitFor(() => downloads == 1);
      expect(photo, findsNothing);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
      expect(find.text('0 B'), findsOneWidget);
      final loadingFrame = find
          .ancestor(
            of: find.byType(ChatTransferOverlay),
            matching: find.byType(Stack),
          )
          .first;
      final reserved = tester.getSize(loadingFrame);
      expect(reserved.aspectRatio, closeTo(1.91, 0.001));

      initial.complete(http.Response.bytes(landscape, 200));
      await waitFor(() => decodedIn(photo).evaluate().isNotEmpty);
      expect(tester.getSize(photo), reserved);
      expect(tester.widget<Image>(photo).fit, BoxFit.cover);
      expect(downloads, 1);

      // Simulate the cache removing this entry while Flutter still has the
      // thumbnail's decoded frame on screen.
      final cached = feed.knownPhoto(key)!.image as FileImage;
      await cached.file.delete();
      expect(decodedIn(photo), findsOneWidget);

      await tester.tap(photo);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await waitFor(() => downloads == 2);
      expect(decodedIn(viewer), findsOneWidget);
      expect(
        find.descendant(of: viewer, matching: find.byType(ChatTransferOverlay)),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      replacement.complete(http.Response.bytes(landscape, 200));
      final fullSize = find.descendant(of: viewer, matching: photo);
      await waitFor(
        () =>
            decodedIn(fullSize).evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(await cached.file.exists(), isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
