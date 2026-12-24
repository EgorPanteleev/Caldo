import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/account_token.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase/supabase.dart';

Session _session(String refresh, {required bool expired}) {
  final expiry = DateTime.now().add(Duration(hours: expired ? -1 : 1));
  final claims = base64Url
      .encode(
        utf8.encode(jsonEncode({'exp': expiry.millisecondsSinceEpoch ~/ 1000})),
      )
      .replaceAll('=', '');
  return Session(
    accessToken: 'eyJhbGciOiJub25lIn0.$claims.signature',
    refreshToken: refresh,
    tokenType: 'bearer',
    user: const User(
      id: 'me',
      appMetadata: {},
      userMetadata: {},
      aud: 'authenticated',
      createdAt: '',
    ),
  );
}

class _Auth extends GoTrueClient {
  Session? session;
  final asked = Completer<String?>();
  final response = Completer<Session>();

  _Auth(this.session) : super(autoRefreshToken: false);

  @override
  Session? get currentSession => session;

  @override
  Future<void> setInitialSession(String json) async {
    await super.setInitialSession(json);
    session = super.currentSession;
  }

  @override
  Future<AuthResponse> refreshSession([String? refreshToken]) async {
    asked.complete(refreshToken ?? session?.refreshToken);
    final next = await response.future;
    session = next;
    return AuthResponse(session: next);
  }
}

void main() {
  test(
    'an expired session identifies local history while requests await renewal',
    () async {
      final auth = _Auth(null);
      final persisted = <Session?>[];
      final token = AccountToken(
        auth,
        (session) async => persisted.add(session),
      );
      addTearDown(auth.dispose);
      addTearDown(token.retire);

      String? local;
      final restore = token.restore(
        jsonEncode(_session('old', expired: true).toJson()),
        onLocalSession: (session) => local = session.user.id,
      );
      expect(await auth.asked.future, 'old');
      expect(local, 'me');
      expect(auth.currentUser?.id, 'me');
      expect(persisted, isEmpty);
      final request = token.accessToken();
      final renewed = _session('fresh', expired: false);
      auth.response.complete(renewed);
      await restore;
      expect(await request, renewed.accessToken);
      expect(persisted.single, renewed);
    },
  );

  test(
    'a network failure leaves the local identity available offline',
    () async {
      final auth = _Auth(null);
      final token = AccountToken(auth, (_) async => fail('Unexpected write'));
      addTearDown(auth.dispose);
      addTearDown(token.retire);

      final restore = token.restore(
        jsonEncode(_session('old', expired: true).toJson()),
      );
      expect(await auth.asked.future, 'old');
      final failed = expectLater(
        restore,
        throwsA(isA<AuthRetryableFetchException>()),
      );
      auth.response.completeError(
        AuthRetryableFetchException(message: 'offline'),
      );
      await failed;
      expect(auth.currentUser?.id, 'me');
      expect(auth.currentSession?.isExpired, isTrue);
    },
  );

  test('retirement waits for refresh and its persisted token', () async {
    final auth = _Auth(_session('old', expired: true));
    final writeStarted = Completer<String?>();
    final writeFinished = Completer<void>();
    final token = AccountToken(auth, (session) async {
      writeStarted.complete(session?.refreshToken);
      await writeFinished.future;
    });
    addTearDown(auth.dispose);

    final access = token.accessToken();
    expect(await auth.asked.future, 'old');
    var released = false;
    final retired = token.retire().then((_) => released = true);
    await expectLater(token.accessToken(), throwsStateError);
    expect(released, isFalse);

    final rotated = _session('new', expired: false);
    auth.response.complete(rotated);
    expect(await writeStarted.future, 'new');
    expect(released, isFalse);

    writeFinished.complete();
    expect(await access, rotated.accessToken);
    await retired;
    expect(released, isTrue);
  });

  test(
    'retirement keeps the rotated token available after a failed write',
    () async {
      final auth = _Auth(_session('old', expired: true));
      var failures = 2;
      String? saved;
      final token = AccountToken(auth, (session) async {
        if (failures-- > 0) throw StateError('disk');
        saved = session?.refreshToken;
      });
      addTearDown(auth.dispose);

      final access = token.accessToken();
      final failed = expectLater(access, throwsStateError);
      expect(await auth.asked.future, 'old');
      auth.response.complete(_session('new', expired: false));
      await failed;
      await expectLater(token.retire(), throwsStateError);
      expect(saved, isNull);

      await token.retire();
      expect(saved, 'new');
    },
  );
}
