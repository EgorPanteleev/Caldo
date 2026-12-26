import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/chat_send_queue.dart';
import 'package:caldo/services/local_chat.dart';
import 'package:caldo/services/local_connection.dart';
import 'package:caldo/services/talk_feed.dart';
import 'package:caldo/services/terminal_order.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:caldo_worker/utils/uuid.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

const _key = ChatInput(chat: 'a', kind: 'keys', key: '123456789abc', data: 'λ');
const _size = ChatInput(
  chat: 'a',
  kind: 'size',
  key: '123456789siz',
  cols: 81,
  rows: 27,
);
const _line = ChatInput(
  chat: 'a',
  kind: 'line',
  key: '123456789xyz',
  data: 'pwd',
);

/// A pinned worker on loopback. Nothing is written to a real account.
class _Server {
  final clients = <SecureSocket>[];
  final keys = <String>[];
  final frames = <Map>[];
  final tickets = <String>[];
  final ticket = newUuid();
  final arrived = Completer<void>();
  late final SecureServerSocket server;
  late final String certificate;
  Map<String, Object> output = piece;
  bool accept = true;
  bool drop = false;
  Completer<void>? hold;

  Future<void> start() async {
    final result = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'ec',
      '-pkeyopt',
      'ec_paramgen_curve:prime256v1',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=test',
      '-keyout',
      '-',
      '-out',
      '-',
    ]);
    expect(result.exitCode, 0);
    final pem = result.stdout as String;
    final start = pem.indexOf('-----BEGIN CERTIFICATE-----');
    certificate = pem
        .substring(start)
        .split('-----')[2]
        .replaceAll(RegExp(r'\s'), '');
    final context = SecurityContext()
      ..usePrivateKeyBytes(ascii.encode(pem.substring(0, start)))
      ..useCertificateChainBytes(ascii.encode(pem.substring(start)));
    server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    server.listen(serve, onError: (Object _) {});
    addTearDown(() async {
      for (final client in clients) {
        client.destroy();
      }
      await server.close();
    });
  }

  Map offer(String nonce) => {
    'nonce': nonce,
    'certificate': certificate,
    'ticket': ticket,
    'endpoints': [
      {'ip': '127.0.0.1', 'port': server.port},
    ],
  };

  Future<void> serve(SecureSocket socket) async {
    clients.add(socket);
    await for (final line
        in socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      if (line == ticket) {
        tickets.add(line);
        socket.writeln('ready');
        continue;
      }
      final command = jsonDecode(line) as Map;
      frames.add(command);
      keys.add(command['key'] as String);
      if (!arrived.isCompleted) arrived.complete();
      await hold?.future;
      if (drop) {
        socket.destroy();
        return;
      }
      if (accept) {
        socket.writeln(jsonEncode({'out': output}));
      }
      socket.writeln(jsonEncode({'seq': command['seq'], 'accepted': accept}));
    }
  }

  static const piece = {
    'life': 1,
    'seq': 0,
    'at': 0,
    'start': 0,
    'data': 'echo',
  };
}

void main() {
  late _Server server;
  late LocalChat local;
  late String nonce;
  late List<String> inbox, broadcasts;
  late ChatSendQueue queue;
  var active = true;
  Future<void> send(ChatInput input) => queue.send(
    input,
    deliver: local.deliver,
    broadcast: (m) => broadcasts.add(m['key'] as String),
  );

  setUp(() async {
    inbox = [];
    broadcasts = [];
    final db = SupabaseClient(
      'http://localhost:54321',
      'test',
      httpClient: MockClient((request) async {
        inbox.add(jsonDecode(request.body)['key'] as String);
        return http.Response('', 201, request: request);
      }),
    );
    addTearDown(db.dispose);
    queue = ChatSendQueue(
      currentClient: () => db,
      ready: (_) async {},
      openFeeds: (_) => const [],
      firstTitleChanged: (_) {},
    );
    server = _Server();
    await server.start();
    active = true;
    local = LocalChat(active: () => active, request: (n) => nonce = n)
      ..subscribed(true);
    addTearDown(local.close);
  });

  LocalChat shell() {
    final chat = LocalChat(
      active: () => active,
      request: (n) => nonce = n,
      shell: true,
    )..joining();
    addTearDown(chat.close);
    return chat;
  }

  testWidgets('a missing shell offer is bounded by both deadlines', (
    tester,
  ) async {
    for (final (age, wait) in [(0, 350), (500, 150), (700, 0)]) {
      final chat = shell()..subscribed(true);
      await tester.pump(Duration(milliseconds: age));
      var queued = 0;
      Future<void> enqueue() async {
        queued++;
      }

      final first = chat.deliver(_key, enqueue);
      if (wait > 0) {
        await tester.pump(Duration(milliseconds: wait - 1));
        expect(queued, 0);
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(queued, 1);
      expect(await first, isFalse);
      expect(await chat.deliver(_key, enqueue), isFalse);
      expect(queued, 2);
      chat.close();
    }
  });

  test('early shell resize and typing share the first connection', () async {
    local = shell();
    final size = send(_size);
    await Future<void>.delayed(Duration.zero);
    local.subscribed(true);
    final first = send(_key);
    final second = send(_key);
    await Future<void>.delayed(Duration.zero);
    expect(inbox, isEmpty);
    await local.offer({...server.offer(nonce), 'resize': true});
    await Future.wait([size, first, second]);
    expect(server.frames.map((f) => f['kind']), ['size', 'keys']);
    expect(server.frames.last['data'], 'λλ');
    expect(inbox, isEmpty);
    expect(broadcasts, isEmpty);
  });

  test(
    'no offer holds only the first shell write and late offers expire',
    () async {
      local = shell()..subscribed(true);
      final missed = nonce;
      final sent = send(_key);
      await Future<void>.delayed(Duration.zero);
      expect(inbox, isEmpty);
      await sent;
      await local.offer(server.offer(missed));
      expect(server.tickets, isEmpty);
      final next = send(_line);
      await Future<void>.delayed(Duration.zero);
      expect(inbox, [_key.key, _line.key]);
      await next;
      expect(broadcasts, inbox);
    },
  );

  test(
    'a disconnect releases waiting input without accepting an old offer',
    () async {
      local = shell()..subscribed(true);
      final missed = nonce;
      final sent = send(_line);
      await Future<void>.delayed(Duration.zero);
      expect(inbox, isEmpty);
      local.subscribed(false);
      await Future<void>.delayed(Duration.zero);
      expect(inbox, [_line.key]);
      await sent;
      local.subscribed(true);
      await local.offer(server.offer(missed));
      expect(server.tickets, isEmpty);
    },
  );

  test('shell controls skip discovery and invalidate its offer', () async {
    local = shell()..subscribed(true);
    const stop = ChatInput(chat: 'a', kind: 'stop', key: '123456789end');
    final sent = send(stop);
    await Future<void>.delayed(Duration.zero);
    expect(inbox, [stop.key]);
    await sent;
    await local.offer(server.offer(nonce));
    expect(server.tickets, isEmpty);
  });

  test(
    'live input skips the queue insert and terminal echo draws once',
    () async {
      final output = <String>[];
      final order = TermOrder(output.add);
      final detach = local.listen(order.piece);
      await local.offer(server.offer(nonce));
      server.hold = Completer();
      final a = send(_key);
      final b = send(_line);
      await server.arrived.future;
      expect(server.keys, [_key.key]);
      server.hold!.complete();
      await Future.wait([a, b]);
      expect(server.keys, [_key.key, _line.key]);
      expect(inbox, isEmpty);
      expect(broadcasts, isEmpty);
      expect(output, ['echo']);
      order.piece(_Server.piece);
      order.row(0, 'echo');
      expect(output, ['echo']);
      detach();
    },
  );

  test('local reply fragments and Realtime paint each suffix once', () async {
    final client = SupabaseClient(
      'http://localhost:54321',
      'test',
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
      ),
      httpClient: MockClient((r) async => http.Response('[]', 200, request: r)),
    );
    addTearDown(client.dispose);
    final feed = TalkFeed(
      client,
      'a',
      client.channel('chat:a'),
      () {},
      local: local,
      photoReady: () async {},
    );
    addTearDown(feed.dispose);
    final updates = <String?>[];
    feed.pieces.addListener(() => updates.add(feed.pieces.value['answer']));
    const first = {'id': 'answer', 'at': 0, 'text': 'one'};
    server.output = {'delta': first};
    await local.offer(server.offer(nonce));
    await send(_line);
    expect(updates, ['one']);
    feed.hear(first);
    feed.hear({'id': 'answer', 'at': 3, 'text': ' two'});
    expect(updates, ['one', 'one two']);
    expect(inbox, isEmpty);
  });

  test('a resize and the next key use one negotiated shell in order', () async {
    await local.offer({...server.offer(nonce), 'resize': true});
    server.hold = Completer();
    final size = send(_size);
    final key = send(_key);
    await server.arrived.future;
    expect(server.frames, [
      {'seq': 1, 'kind': 'size', 'key': _size.key, 'cols': 81, 'rows': 27},
    ]);
    server.hold!.complete();
    await Future.wait([size, key]);
    expect(server.keys, [_size.key, _key.key]);
    expect(server.tickets, hasLength(1));
    expect(inbox, isEmpty);
  });

  test('a worker without resize support never receives a size frame', () async {
    await local.offer(server.offer(nonce));
    await send(_size);
    await send(_key);
    expect(server.keys, isEmpty);
    expect(inbox, [_size.key, _key.key]);
  });

  test(
    'a program starting after the first request can answer immediately',
    () async {
      final missed = nonce;
      local.programStarted();
      expect(nonce, isNot(missed));
      await local.offer({...server.offer(missed), 'resize': true});
      expect(server.tickets, isEmpty);
      await local.offer({...server.offer(nonce), 'resize': true});
      await send(_key);
      expect(server.keys, [_key.key]);
      expect(inbox, isEmpty);
    },
  );

  test('an uncertain resize leaves later input to the queue', () async {
    server.drop = true;
    await local.offer({...server.offer(nonce), 'resize': true});
    await expectLater(send(_size), throwsA(isA<LocalDeliveryUnconfirmed>()));
    await send(_key);
    expect(server.keys, [_size.key]);
    expect(inbox, [_key.key]);
  });

  test('an explicit pre-handoff refusal can enqueue and wake once', () async {
    server.accept = false;
    await local.offer(server.offer(nonce));
    await send(_line);
    expect(server.keys, [_line.key]);
    expect(inbox, [_line.key]);
    expect(broadcasts, [_line.key]);
  });

  test(
    'losing an acknowledgement never replays input into the inbox',
    () async {
      server.drop = true;
      await local.offer(server.offer(nonce));
      await expectLater(send(_line), throwsA(isA<LocalDeliveryUnconfirmed>()));
      expect(server.keys, [_line.key]);
      expect(inbox, isEmpty);
      expect(broadcasts, isEmpty);
    },
  );

  test('a stalled handshake does not delay a reachable interface', () async {
    final stalled = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(stalled.close);
    final connected = Completer<void>();
    stalled.listen((socket) {
      addTearDown(socket.destroy);
      connected.complete();
    });
    final offer = server.offer(nonce);
    (offer['endpoints'] as List).insert(0, {
      'ip': '127.0.0.1',
      'port': stalled.port,
    });
    final watch = Stopwatch()..start();
    await local.offer(offer);
    watch.stop();
    await connected.future;
    expect(watch.elapsedMilliseconds, lessThan(650));
    await send(_line);
    expect(server.tickets, [server.ticket]);
    expect(server.keys, [_line.key]);
    expect(inbox, isEmpty);
  });

  test('a mismatched certificate receives no ticket or input', () async {
    await local.offer({...server.offer(nonce), 'certificate': 'wrong'});
    await send(_key);
    expect(server.tickets, isEmpty);
    expect(server.keys, isEmpty);
    expect(inbox, [_key.key]);
  });

  test('a cloud control invalidates old offers before later typing', () async {
    await local.offer(server.offer(nonce));
    const control = ChatInput(
      chat: 'a',
      kind: 'size',
      key: '123456789ctl',
      cols: 81,
    );
    await send(control);
    await local.offer(server.offer(nonce));
    await send(_line);
    expect(server.keys, isEmpty);
    expect(inbox, [control.key, _line.key]);
  });

  test(
    'account changes and attachments stay off the local connection',
    () async {
      await local.offer(server.offer(nonce));
      active = false;
      await send(_key);
      active = true;
      local.subscribed(true);
      await local.offer(server.offer(nonce));
      const files = ChatInput(
        chat: 'a',
        kind: 'line',
        key: '123456789pic',
        data: 'picture',
        files: [
          {'key': 'a/image'},
        ],
      );
      await send(files);
      expect(server.keys, isEmpty);
      expect(inbox, [_key.key, files.key]);
    },
  );

  test('leaving a chat allows a pending receipt to finish', () async {
    await local.offer(server.offer(nonce));
    server.hold = Completer();
    final sent = send(_line);
    await server.arrived.future;
    local.close();
    server.hold!.complete();
    await sent;
    expect(server.keys, [_line.key]);
    expect(inbox, isEmpty);
  });
}
