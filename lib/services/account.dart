import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import '../db/database.dart';
import '../db/sync_store.dart';
import '../models/task_edit.dart';
import '../theme/tweaks.dart';
import '../utils/platform.dart';
import 'account_token.dart';
import 'attachment_storage.dart';
import 'attachments.dart';
import 'backup.dart';
import 'caldo_server.dart';
import 'file_sync.dart';
import 'push.dart';
import 'sync.dart';

typedef BackupDestination = ({String login, String server, String owner});

/// Signing in, and the server a signed-in device syncs with.
///
/// The login is a name and a password, and an account is made only with an
/// invite (`supabase/migrations/…_invites.sql`). Codes sent by email were
/// the first way in, but the server has no mail of its own to send them
/// with. Auth wants an address, so a name is kept as one under a domain
/// that can never receive mail ([loginOf]).
///
/// Nothing happens until [enable] is called from `main`, so the widget tests
/// never go online; without an account the app is what it always was.
class Account {
  Account._();
  static final instance = Account._();

  static const _builtServer = CaldoServer.url;

  /// The address Auth knows the name [name] by.
  static String loginOf(String name) => CaldoServer.loginOf(name);

  /// The name in a login, or the login itself for an account made by email.
  static String nameIn(String login) => CaldoServer.nameIn(login);

  /// Letters, digits, `_` and `-`, in parts joined by single dots, three to
  /// thirty-two in all: what an address can carry before its `@`.
  static bool fitsName(String name) {
    final n = name.trim().toLowerCase();
    return n.length >= 3 &&
        n.length <= 32 &&
        RegExp(r'^[a-z0-9_-]+(\.[a-z0-9_-]+)*$').hasMatch(n);
  }

  /// The invite in [text]: a whole link as sent (caldo://invite/…) or the
  /// code alone, as typed or pasted on a computer, where the link opens
  /// nothing.
  static String inviteIn(String text) => text
      .trim()
      .split('/')
      .last
      .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
      .toUpperCase();

  static String linkTo(String invite) => 'caldo://invite/$invite';

  static const _serverKey = 'sync_server';
  static const _sessionKey = 'sync_session';

  /// The server's address in force, or null for none.
  final server = ValueNotifier<String?>(null);

  /// The login of whoever is signed in, or null.
  final email = ValueNotifier<String?>(null);

  /// Whether whoever is signed in may make invites.
  final admin = ValueNotifier<bool>(false);

  _AccountClient? _client;
  Future<void> _changes = Future.value();
  Future<bool>? _opening;
  bool _retiring = false;
  bool _signingOut = false;

  /// The client, while signed in: for what lives on the server only (the
  /// Agents tab's chats), not the synced rows.
  SupabaseClient? get client =>
      _client?.auth.currentSession == null ? null : _client;
  RealtimeChannel? _channel;
  Timer? _every;

  /// While open, a round this often even if nothing was heard: a realtime
  /// channel can drop without a word.
  static const _interval = Duration(minutes: 5);

  /// Android's round while the app is closed (`DailySync.kt`): booked here
  /// while signed in, and run here while the app's engine lives.
  static const _daily = MethodChannel('caldo/sync');

  /// Set for [syncOnce]: an engine with no screens, holding the session
  /// only for one round.
  bool _quiet = false;

  Future<void> enable({Future<bool> Function()? refreshDates}) async {
    final prefs = await SharedPreferences.getInstance();
    final address = prefs.getString(_serverKey) ?? _builtServer;
    server.value = address.isEmpty ? null : address;
    if (!onDesktop) {
      _daily.setMethodCallHandler((call) async {
        if (call.method == 'retire') {
          await _retire();
          return true;
        }
        if (call.method == 'refreshDates') {
          if (_retiring || await _opening == false) return false;
          return await refreshDates?.call();
        }
        if (call.method != 'sync') return null;
        if (_retiring || await _opening == false) return false;
        await Sync.instance.run();
        await Sync.instance.carried;
        return _reachedServer && !Sync.instance.attachmentWorkPending;
      });
    }
    // A cold WorkManager engine may already be saving a rotated session.
    // Wait for it before reading that session, without delaying the UI.
    unawaited(_opening = _open(prefs));
  }

  Future<bool> _open(SharedPreferences prefs) async {
    if (!onDesktop) {
      try {
        final ready = await _daily.invokeMethod<bool>('foregroundReady');
        if (ready != true) return false;
      } on MissingPluginException {
        // Tests have no activity.
      }
    }
    if (_retiring) return false;
    await prefs.reload();
    if (_retiring) return false;
    final address = prefs.getString(_serverKey) ?? _builtServer;
    if (address.isEmpty) return true;
    final stored = prefs.getString(_sessionKey);
    _connect(address);
    email.value = _userIn(stored)?['email'] as String?;
    unawaited(_book(stored != null));
    if (stored != null) unawaited(Sync.instance.run());
    return true;
  }

  Future<T> _change<T>(Future<T> Function() action) {
    final next = _changes.then((_) async {
      if (_retiring || await _opening == false) {
        throw StateError('Sync engine is detached');
      }
      return action();
    });
    _changes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  /// One round from an engine with no screens: Android's while the app is
  /// closed. Takes the session up from where the app keeps it, runs the
  /// round, and lets go of it all again — no channel, no timer, and no
  /// session left in memory to be renewed here behind the app's back.
  Future<({bool reached, bool changed})> syncOnce() async {
    final prefs = await SharedPreferences.getInstance();
    // This engine may have been started long ago for the widget, and the
    // session renewed by the app since: an old refresh token used again
    // ends the session everywhere.
    await prefs.reload();
    final address = prefs.getString(_serverKey) ?? _builtServer;
    final stored = prefs.getString(_sessionKey);
    if (address.isEmpty || stored == null) {
      return (reached: true, changed: false);
    }
    _quiet = true;
    _connect(address);
    try {
      final changed = await Sync.instance.run();
      await Sync.instance.carried;
      return (
        reached: _reachedServer && !Sync.instance.attachmentWorkPending,
        changed: changed,
      );
    } finally {
      // WorkManager may time out its wait, but the headless engine still
      // owns auth until a rotated token has reached disk.
      while (true) {
        try {
          await _disconnect();
          break;
        } catch (_) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
      _quiet = false;
    }
  }

  // The account check is a final local outcome for this login. WorkManager
  // will be scheduled again when the user explicitly changes their session.
  bool get _reachedServer =>
      Sync.instance.server?.account != null &&
      (Sync.instance.reachedServer ||
          Sync.instance.error.value is SyncAccountMismatch);

  /// Books Android's daily round, or calls it off.
  Future<void> _book(bool signedIn) async {
    if (onDesktop || _quiet) return;
    try {
      await _daily.invokeMethod<void>(signedIn ? 'keep' : 'stop');
    } on MissingPluginException {
      // No activity: the widget's engine, or a test.
    }
  }

  static Map<String, dynamic>? _userIn(String? session) {
    if (session == null) return null;
    try {
      final json = jsonDecode(session);
      return json is Map ? json['user'] as Map<String, dynamic>? : null;
    } catch (_) {
      return null;
    }
  }

  void _connect(String address) {
    late final _AccountClient client;
    client = _AccountClient(address, (session) => _persist(client, session));
    _client = client;
    server.value = address;
    Sync.instance.bind(
      _Server(client, address, () async {
        await _restore(client);
        // Keep retrying the admin check if the last attempt was offline.
        if (!_quiet && !admin.value && client.auth.currentUser != null) {
          unawaited(_askAdmin(client));
        }
      }),
    );
  }

  Future<void> _retire() async {
    _retiring = true;
    try {
      await _opening;
    } catch (_) {
      // A startup error does not prevent cleaning up an opened client.
    }
    await _changes;
    await _disconnect();
  }

  Future<void> _pause() async {
    await Sync.instance.drain();
    await _stopListening();
  }

  Future<void> _disconnect() async {
    await _pause();
    await _dispose();
  }

  Future<void> _dispose() async {
    final client = _client;
    await client?.token.retire();
    _client = null;
    server.value = null;
    await client?.dispose();
  }

  Future<void> _persist(_AccountClient? client, Session? session) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = session == null
        ? await prefs.remove(_sessionKey)
        : await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
    if (!saved) throw StateError('Could not save Caldo session');
    // Removing the push registration can itself require a token refresh.
    if ((_retiring || _signingOut) && session != null) return;
    email.value = session?.user.email;
    if (session == null) {
      admin.value = false;
      await Tweaks.instance.setOn(false);
      await _stopListening();
      await _book(false);
      return;
    }
    if (_quiet) return;
    // The custom access-token callback supplies future Realtime joins.
    // Send the new token to channels that are already joined as well.
    final live = client!;
    live.realtime.setAuth(session.accessToken).ignore();
    _listen();
    unawaited(Push.signedIn(live));
    unawaited(_askAdmin(live));
    unawaited(_book(true));
  }

  Future<void> _askAdmin(SupabaseClient client) async {
    try {
      final allowed = await client.rpc('is_admin') as bool;
      if (identical(_client, client) && client.auth.currentUser != null) {
        admin.value = allowed;
      }
    } catch (_) {
      // Unreachable; asked again on the next sign-in or opening.
    }
  }

  /// Brings back the session kept from last time, renewing it if it has
  /// run out. Offline that fails, and the kept one is left for next time.
  Future<void> _restore(_AccountClient client) async {
    if (client.auth.currentSession != null) return;
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_sessionKey);
    if (stored == null) return;
    await client.token.restore(stored);
  }

  /// Hears when the account's rows change on the server, from another
  /// device, and runs a round then rather than waiting for the next.
  void _listen() {
    final client = _client;
    if (client == null || _channel != null) return;
    _channel = client
        .channel('caldo-sync')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'sync_rows',
          callback: (change) => Sync.instance.heard(change.newRecord),
        )
        .subscribe();
    _every = Timer.periodic(_interval, (_) => Sync.instance.run());
  }

  Future<void> _stopListening() async {
    _every?.cancel();
    _every = null;
    final channel = _channel;
    _channel = null;
    if (channel != null) await _client?.removeChannel(channel);
  }

  /// Points this device at the server at [address], or at none.
  Future<void> setServer(String? address) => _change(() async {
    final prefs = await SharedPreferences.getInstance();
    final next = address?.trim().replaceAll(RegExp(r'/+$'), '') ?? '';
    if (next == (server.value ?? '')) return;
    await _signOut();
    await prefs.setString(_serverKey, next);
    if (next.isNotEmpty) _connect(next);
  });

  /// Signs in. An installation previously claimed by a different account
  /// stays local until a transfer can be made explicitly.
  Future<void> signIn(String name, String password) => _change(() async {
    await _readyForLogin();
    final client = _client!;
    await client.auth.signInWithPassword(
      email: loginOf(name),
      password: password,
    );
    await client.token.save();
    await Sync.instance.run();
  });

  /// Makes an account with [invite] and signs in to it.
  Future<void> join(String invite, String name, String password) =>
      _change(() async {
        await _readyForLogin();
        final client = _client!;
        await client.auth.signUp(
          email: loginOf(name),
          password: password,
          data: {'invite': inviteIn(invite)},
        );
        if (client.auth.currentSession != null) await client.token.save();
        await Sync.instance.run();
      });

  Future<void> _readyForLogin() async {
    final address = server.value!;
    // Even a startup restore or queued timer must be finished before this
    // login can install another user's authentication in an SDK client.
    await _signOut();
    _connect(address);
  }

  /// A link that makes one account; only an admin's is honoured.
  Future<String> makeInvite() async =>
      linkTo(await _client!.rpc('make_invite') as String);

  /// Signs out while keeping the installation's data and sync ownership.
  Future<void> signOut() => _change(() async {
    final address = server.value;
    await _signOut();
    if (address != null) _connect(address);
  });

  Future<void> _signOut() async {
    _signingOut = true;
    try {
      await _pause();
      await Push.signingOut(client);
      final old = _client;
      await old?.token.retire();
      try {
        await old?.auth.signOut(scope: SignOutScope.local);
      } catch (_) {
        // Signed out here whether or not the server heard.
      }
      if (old == null) {
        await _persist(null, null);
      } else {
        await old.token.save();
      }
      await _dispose();
    } finally {
      _signingOut = false;
    }
  }

  /// Legacy installations saved a user ID without the server that issued
  /// it. Bind those rows only after the user confirms this exact session.
  Future<void> confirmLegacySync(SyncServer expected) => _change(() async {
    final user = expected.account;
    if (user == null || !identical(expected, Sync.instance.server)) return;
    await Sync.instance.store.adopt(
      expected.keyFor(user),
      user: user,
      confirmLegacy: true,
    );
    await Sync.instance.run();
  });

  BackupDestination? get backupDestination {
    final user = client?.auth.currentUser;
    final sync = Sync.instance.server;
    final login = user?.email;
    if (user == null ||
        login == null ||
        sync == null ||
        sync.account != user.id) {
      return null;
    }
    return (login: login, server: sync.address, owner: sync.keyFor(user.id));
  }

  /// Hold account changes until the copy commits, without waiting on a round
  /// trip. The store independently checks the owner before adding any rows.
  Future<BackupCopyResult> importBackup(
    BackupImport copy,
    BackupDestination expected,
  ) => _change(() async {
    final result = await copy.save(
      db: Sync.instance.store.db,
      owner: expected.owner,
      isCurrent: () => backupDestination == expected,
      root: Attachments.instance.dir,
    );
    if (result == BackupCopyResult.copied) Sync.instance.sendSoon();
    return result;
  });

  /// Deletes this account's server copy. The device keeps its own data.
  Future<void> deleteAccount() => _change(() async {
    final client = _client!;
    final id = client.auth.currentUser!.id;
    final address = server.value!;
    final was = Sync.instance.server!;
    await Sync.instance.drain();
    final files = _Files(client, id);
    try {
      // Pause uploads and authorize only the Storage requests for this deletion.
      final deletionToken = await files.setAccountDeletion(true);
      await files.removeAll(deletionToken: deletionToken);
      if (deletionToken == null) {
        await client.rpc('delete_account');
      } else {
        await client.rpc(
          'finish_attachment_account_deletion',
          params: {'p_token': deletionToken},
        );
      }
    } catch (_) {
      try {
        await files.setAccountDeletion(false);
      } catch (e) {
        debugPrint('Could not end attachment deletion: $e');
      }
      Sync.instance.bind(was);
      rethrow;
    }
    await _signOut();
    _connect(address);
  });
}

/// The rest of Supabase asks for access tokens through [AccountToken]. Keep
/// exposing the associated user's identity through the normal client API.
class _AccountClient extends SupabaseClient {
  final AccountToken token;

  factory _AccountClient(
    String address,
    Future<void> Function(Session?) persist,
  ) {
    final key = CaldoServer.keyFor(address);
    final auth = GoTrueClient(
      url: '$address/auth/v1',
      headers: {'apikey': key, 'Authorization': 'Bearer $key'},
      autoRefreshToken: false,
      flowType: AuthFlowType.implicit,
    );
    return _AccountClient._(address, key, AccountToken(auth, persist));
  }

  _AccountClient._(super.supabaseUrl, super.supabaseKey, this.token)
    : super(
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        accessToken: token.accessToken,
      );

  @override
  GoTrueClient get auth => token.auth;

  @override
  Future<void> dispose() async {
    await super.dispose();
    auth.dispose();
  }
}

/// The account's rows on the server, through the two functions the
/// migration makes (`supabase/migrations/…_sync.sql`).
class _Server extends SyncServer {
  final SupabaseClient _client;
  @override
  final String address;
  final Future<void> Function() _ready;

  _Server(this._client, this.address, this._ready);

  @override
  String? get account => _client.auth.currentUser?.id;

  @override
  Future<void> ready() => _ready();

  @override
  Future<void> push(List<SyncRow> rows) => _client.rpc(
    'sync_push',
    params: {
      'rows': [for (final r in rows) r.toJson()],
    },
  );

  @override
  Future<List<TaskReceipt>?> pushTaskEdits(
    List<SyncRow> rows,
    Map<String, TaskMutation> edits,
  ) async {
    try {
      final guarded = edits.values.any((edit) => edit.requiresCompletionRpc);
      final result = await _client.rpc(
        guarded ? 'sync_push_task_changes' : taskEditsRpc,
        params: {
          'rows': [
            for (final r in rows)
              if ((r.table == 'tasks' ? edits[r.uuid] : null)
                  case final TaskMutation edit)
                TaskEdit.entry(r.uuid, edit.toWire())
              else
                r.toJson(),
          ],
        },
      );
      return [
        for (final r in result as List)
          TaskReceipt.fromJson(r as Map<String, dynamic>),
      ];
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  }

  @override
  FileStore? get files => account == null ? null : _Files(_client, account!);

  @override
  Future<List<SyncRow>> pull(int since, int page) async {
    final rows = await _client.rpc(
      'sync_pull',
      params: {'since': since, 'page': page},
    );
    return [
      for (final r in rows as List) SyncRow.fromJson(r as Map<String, Object?>),
    ];
  }
}

/// The account's attachment files, in its own folder of the `attachments`
/// bucket (`supabase/migrations/…_attachments.sql`).
class _Files extends AttachmentStorage {
  final SupabaseClient _client;
  final String _owner;

  _Files(this._client, this._owner)
    : super(_client.storage.from('attachments'), _owner);

  StorageFileApi get _bucket => _client.storage.from('attachments');

  static const _page = 1000;

  Future<Set<String>> _deletionKeys() async {
    final kept = <String>{};
    for (var offset = 0; ; offset += _page) {
      final page = await _bucket.list(
        path: _owner,
        searchOptions: SearchOptions(limit: _page, offset: offset),
      );
      for (final f in page) {
        // A folder has no id; there are none in a home of files alone.
        if (f.id == null) continue;
        kept.add(f.name);
      }
      if (page.length < _page) return kept;
    }
  }

  Future<String?> setAccountDeletion(bool active) async {
    try {
      final token = await _client.rpc(
        'set_attachment_account_deletion',
        params: {'p_active': active},
      );
      return token as String?;
    } on PostgrestException catch (error) {
      // Older servers still authorize the explicit Storage call directly.
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  }

  Future<void> removeAll({String? deletionToken}) async {
    final keys = (await _deletionKeys()).toList();
    final bucket = _bucket;
    if (deletionToken != null) {
      bucket.setHeader('x-caldo-account-deletion', deletionToken);
    }
    for (var i = 0; i < keys.length; i += _page) {
      final some = keys.sublist(i, (i + _page).clamp(0, keys.length));
      await bucket.remove([for (final k in some) '$_owner/$k']);
    }
  }
}
