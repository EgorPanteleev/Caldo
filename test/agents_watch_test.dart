import 'dart:async';

import 'package:caldo/services/agents_watch.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase/supabase.dart';

class _Account extends ValueNotifier<_Client?> {
  _Account() : super(null);

  void changed() => notifyListeners();
}

class _Auth extends GoTrueClient {
  User? user;

  _Auth() : super(autoRefreshToken: false);

  @override
  User? get currentUser => user;
}

class _Client extends SupabaseClient {
  final opened = <_Channel>[];
  final removed = <RealtimeChannel>[];
  late final _Auth _auth = _Auth();

  _Client()
    : super(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );

  @override
  GoTrueClient get auth => _auth;

  void signIn(String id) {
    _auth.user = User(
      id: id,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      createdAt: '',
    );
  }

  @override
  RealtimeChannel channel(
    String name, {
    RealtimeChannelConfig opts = const RealtimeChannelConfig(),
  }) {
    final channel = _Channel(name, realtime);
    opened.add(channel);
    return channel;
  }

  void emit(String table) => opened
      .lastWhere((channel) => channel.handlers.containsKey(table))
      .emit(table);

  @override
  Future<String> removeChannel(RealtimeChannel channel) async {
    expect(opened, contains(channel));
    removed.add(channel);
    return 'ok';
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    _auth.dispose();
  }
}

class _Channel extends RealtimeChannel {
  final handlers = <String, void Function(PostgresChangePayload)>{};

  _Channel(super.topic, super.socket);

  @override
  RealtimeChannel onPostgresChanges({
    required PostgresChangeEvent event,
    String? schema,
    String? table,
    PostgresChangeFilter? filter,
    List<PostgresChangeFilter>? filters,
    List<String>? select,
    required void Function(PostgresChangePayload) callback,
  }) {
    handlers[table!] = callback;
    return this;
  }

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
    Duration? timeout,
  ]) => this;

  void emit(String table) => handlers[table]!(
    PostgresChangePayload(
      schema: 'public',
      table: table,
      commitTimestamp: DateTime(2026),
      eventType: PostgresChangeEvent.update,
      newRecord: const {},
      oldRecord: const {},
      errors: null,
    ),
  );
}

void main() {
  late _Account account;
  late AgentsWatch watch;
  late List<_Client> clients;
  late int nextClient;
  late List<bool> reads;
  late List<String> rows;
  late int accountReads;
  late int projectReads;
  late int redraws;
  Completer<void>? accountsInFlight;

  _Client signIn(String user) {
    final client = clients[nextClient++]..signIn(user);
    account.value = client;
    return client;
  }

  setUp(() {
    account = _Account();
    clients = [_Client(), _Client()];
    nextClient = 0;
    reads = [];
    rows = [];
    accountReads = 0;
    projectReads = 0;
    redraws = 0;
    accountsInFlight = null;
    watch = AgentsWatch(
      accountChanges: account,
      client: () => account.value,
      refresh: ({required recheckWorkers}) => reads.add(recheckWorkers),
      readProjects: () => projectReads++,
      changed: (table, _) => rows.add(table),
      reloadAccounts: (current) async {
        await accountsInFlight?.future;
        if (current()) accountReads++;
      },
      redraw: () => redraws++,
    );
  });

  tearDown(() async {
    account.dispose();
    for (final client in clients) {
      await client.dispose();
    }
  });

  testWidgets('a signed-out watch attaches on sign-in', (tester) async {
    watch.watch();
    expect(reads, [true]);

    final client = signIn('one');
    expect(reads, [true, true]);
    expect(projectReads, 2);
    expect(client.opened.map((channel) => channel.handlers.keys), [
      ['chats', 'workers'],
      ['agent_accounts'],
      ['chat_pulls'],
    ]);
    client.emit('workers');
    expect(rows, ['workers']);

    watch.unwatch();
    expect(client.removed, client.opened);
  });

  testWidgets('account swaps retire subscriptions and queued refreshes', (
    tester,
  ) async {
    final first = signIn('one');
    watch.watch();
    first.emit('agent_accounts');
    first.emit('chat_pulls');

    final second = signIn('two');
    expect(first.removed, first.opened);
    expect(second.removed, isEmpty);
    first.emit('workers');
    first.emit('chats');
    first.emit('chat_pulls');
    await tester.pump(const Duration(milliseconds: 250));
    expect(rows, isEmpty);
    expect(reads, [true, true]);
    expect(accountReads, 0);

    // A user change on a retained SDK client still opens a fresh scope.
    final previous = second.opened.toList();
    second.signIn('three');
    account.changed();
    expect(second.removed, previous);
    previous.first.emit('workers');
    second.emit('workers');
    expect(rows, ['workers']);
    watch.unwatch();
    expect(second.removed, second.opened);
  });

  testWidgets('final unwatch retires debounces and an awaiting refresh', (
    tester,
  ) async {
    final client = signIn('one');
    watch
      ..watch()
      ..watch();
    watch.unwatch();
    expect(client.removed, isEmpty);

    accountsInFlight = Completer<void>();
    client.emit('agent_accounts');
    await tester.pump(const Duration(milliseconds: 250));
    client.emit('chat_pulls');

    watch.unwatch();
    expect(client.removed, client.opened);
    accountsInFlight!.complete();
    await tester.pump(const Duration(minutes: 2));
    expect(reads, [true]);
    expect(accountReads, 0);
    expect(redraws, 0);
    expect(signIn('two').opened, isEmpty);
  });

  testWidgets('the active scope resumes, polls and coalesces updates', (
    tester,
  ) async {
    final client = signIn('one');
    watch.watch();
    client.emit('chat_pulls');
    client.emit('chat_pulls');
    client.emit('agent_accounts');
    await tester.pump(const Duration(milliseconds: 250));
    expect(reads, [true, false]);
    expect(accountReads, 1);

    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 30));
    }
    expect(redraws, 3);
    expect(reads, [true, false, false]);

    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(reads, [true, false, false, true]);
    watch.unwatch();

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(reads, [true, false, false, true]);
  });
}
