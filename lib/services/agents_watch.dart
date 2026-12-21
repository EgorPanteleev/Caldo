import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:supabase/supabase.dart';

/// Keeps the list current while any Agents screen or chat is watching it.
class AgentsWatch {
  final Listenable accountChanges;
  final SupabaseClient? Function() client;
  final void Function({required bool recheckWorkers}) refresh;
  final VoidCallback readProjects;
  final void Function(String table, PostgresChangePayload change) changed;
  final Future<void> Function(bool Function() current) reloadAccounts;
  final VoidCallback redraw;

  AgentsWatch({
    required this.accountChanges,
    required this.client,
    required this.refresh,
    required this.readProjects,
    required this.changed,
    required this.reloadAccounts,
    required this.redraw,
  });

  int _listeners = 0;
  _WatchSession? _session;
  bool get watching => _listeners > 0;

  void watch() {
    if (_listeners++ > 0) return;
    accountChanges.addListener(_bind);
    _bind();
  }

  void unwatch() {
    if (_listeners == 0 || --_listeners > 0) return;
    accountChanges.removeListener(_bind);
    _retire();
  }

  bool _current(_WatchSession session) =>
      identical(_session, session) && session.matches(client());

  void _bind() {
    final opening = client();
    if (_session?.matches(opening) == true) return;
    _retire();
    final session = _WatchSession(opening);
    _session = session;
    bool current() => _current(session);

    refresh(recheckWorkers: true);
    readProjects();
    if (opening == null || !current()) return;
    session.lifecycle = AppLifecycleListener(
      onResume: () {
        if (current()) refresh(recheckWorkers: true);
      },
    );

    RealtimeChannel rows(
      RealtimeChannel channel,
      String table,
      void Function(PostgresChangePayload) handle,
    ) => channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: table,
      callback: (change) {
        if (current()) handle(change);
      },
    );

    session.channels.add(
      rows(
        rows(opening.channel('caldo-agents'), 'chats', (change) {
          changed('chats', change);
        }),
        'workers',
        (change) => changed('workers', change),
      ).subscribe(),
    );
    // Optional tables have separate joins so an older server can still
    // deliver chat and worker changes.
    session.channels.add(
      rows(opening.channel('caldo-agent-accounts'), 'agent_accounts', (_) {
        session.accountsLater?.cancel();
        session.accountsLater = Timer(const Duration(milliseconds: 250), () {
          if (current()) unawaited(reloadAccounts(current));
        });
      }).subscribe(),
    );
    session.channels.add(
      rows(opening.channel('caldo-agent-pulls'), 'chat_pulls', (_) {
        refreshSoon();
      }).subscribe(),
    );

    // A worker can go offline without a row change, and Realtime can miss
    // a change. Redraw every tick and read back every fourth tick.
    var ticks = 0;
    session.every = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!current()) return;
      if (++ticks % 4 == 0) {
        refresh(recheckWorkers: false);
      } else {
        redraw();
      }
    });
  }

  /// Coalesces unreadable row changes and pull-request updates into one read.
  void refreshSoon() {
    final session = _session;
    if (session == null || !_current(session)) return;
    session.later?.cancel();
    session.later = Timer(const Duration(milliseconds: 250), () {
      if (_current(session)) refresh(recheckWorkers: false);
    });
  }

  void _retire() {
    final session = _session;
    _session = null;
    session?.close();
  }
}

class _WatchSession {
  final SupabaseClient? client;
  final String? user;
  final channels = <RealtimeChannel>[];
  AppLifecycleListener? lifecycle;
  Timer? every;
  Timer? later;
  Timer? accountsLater;

  _WatchSession(this.client) : user = client?.auth.currentUser?.id;

  bool matches(SupabaseClient? current) =>
      identical(client, current) && user == current?.auth.currentUser?.id;

  void close() {
    lifecycle?.dispose();
    every?.cancel();
    later?.cancel();
    accountsLater?.cancel();
    for (final channel in channels) {
      client!.removeChannel(channel).ignore();
    }
  }
}
