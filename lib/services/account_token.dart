import 'dart:async';
import 'dart:convert';

import 'package:supabase/supabase.dart';

/// Owns token renewal so a retiring engine can wait for both the auth request
/// and its disk write. Supabase REST and Realtime use [accessToken] and the
/// SDK's own background refresh is off.
class AccountToken {
  final GoTrueClient auth;
  final Future<void> Function(Session?) persist;
  Future<Session?>? _renewal;
  Future<void>? _write;
  bool _unsaved = false;
  bool _retired = false;
  late final Timer _ticker;

  AccountToken(this.auth, this.persist) {
    // Keep Realtime authenticated even when nobody makes an HTTP request.
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      final expires = auth.currentSession?.expiresAt;
      if (expires == null) return;
      final soon = DateTime.now().add(const Duration(seconds: 90));
      if (expires * 1000 <= soon.millisecondsSinceEpoch) {
        _renew().ignore();
      }
    });
  }

  Future<void> restore(
    String json, {
    void Function(Session)? onLocalSession,
  }) async {
    final session = Session.fromJson(jsonDecode(json) as Map<String, dynamic>);
    if (session?.isExpired == true && session?.refreshToken == null) {
      await save();
      return;
    }
    // A saved identity can open local history during renewal. Network
    // clients still wait for a valid token through accessToken().
    await auth.setInitialSession(json);
    if (session != null) onLocalSession?.call(session);
    if (session?.isExpired == true) {
      await _renew(session!.refreshToken);
    } else {
      await save();
    }
  }

  Future<String?> accessToken() async {
    if (_retired) throw StateError('Account session is retired');
    final session = auth.currentSession;
    if (session?.isExpired == false) return session!.accessToken;
    final pending = _renewal;
    if (pending != null) return (await pending)?.accessToken;
    return session == null ? null : (await _renew())?.accessToken;
  }

  Future<Session?> _renew([String? refreshToken]) {
    if (_retired) return Future.error(StateError('Account session is retired'));
    return _renewal ??= _refresh(
      refreshToken,
    ).whenComplete(() => _renewal = null);
  }

  Future<Session?> _refresh(String? refreshToken) async {
    await _write;
    final before = auth.currentSession;
    try {
      await auth.refreshSession(refreshToken);
    } on AuthException catch (error) {
      if (auth.currentSession == null &&
          (before != null ||
              error.statusCode == '400' ||
              error.statusCode == '401')) {
        await save();
      }
      rethrow;
    }
    await save();
    return auth.currentSession;
  }

  Future<void> save() => _write ??= _save().whenComplete(() => _write = null);

  Future<void> _save() async {
    _unsaved = true;
    await persist(auth.currentSession);
    _unsaved = false;
  }

  /// Refuse new token work and wait for an outstanding rotation and write.
  /// If writing failed, retain the in-memory token for a retry.
  Future<void> retire() async {
    _retired = true;
    _ticker.cancel();
    try {
      await _renewal;
      await _write;
    } catch (_) {
      // A refused refresh leaves nothing to write. A failed disk write
      // still has its new value in auth and must succeed before handoff.
    }
    if (_unsaved) await save();
  }
}
