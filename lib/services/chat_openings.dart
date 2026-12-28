import 'dart:async';

import 'package:collection/collection.dart';
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/models/task.dart';
import 'chat_uploads.dart';

typedef PendingOpening = ({
  Map<String, Object?> made,
  List<Attachment> files,
  Map<String, dynamic> row,
  SupabaseClient? client,
  String? user,
});

/// Openings are visible before persistence. Commands wait on the same
/// in-flight operation and a refused opening can be retried under its ID.
class ChatOpenings {
  final Map<String, PendingOpening> pending = {};
  final _writing = <String, Future<void>>{};
  final _cleaning = <String, Future<void>>{};
  final SupabaseClient? Function() currentClient;
  final ChatUploads uploads;

  ChatOpenings({required this.currentClient, required this.uploads});

  Map<String, dynamic> stage(
    Map<String, Object?> made,
    List<Attachment> files,
  ) {
    final at = DateTime.now().toUtc().toIso8601String();
    final row = <String, dynamic>{
      ...made,
      'state': made['state'] ?? 'new',
      'created_at': at,
      'updated_at': at,
    };
    final client = currentClient();
    pending[made['id'] as String] = (
      made: made,
      files: files,
      row: row,
      client: client,
      user: client?.auth.currentUser?.id,
    );
    return row;
  }

  void replaceRow(
    String chat,
    Map<String, dynamic> row, {
    Map<String, Object?>? fields,
  }) {
    final (:made, :files, :client, :user, row: _) = pending[chat]!;
    pending[chat] = (
      made: fields ?? made,
      files: files,
      row: row,
      client: client,
      user: user,
    );
  }

  bool writing(String chat) => _writing.containsKey(chat);

  void launch(
    String chat,
    Future<void> Function() send, {
    required bool retryable,
  }) {
    final writing = _writing[chat] = send();
    void retire() {
      if (identical(_writing[chat], writing)) _writing.remove(chat);
    }

    unawaited(
      writing.then(
        (_) => retire(),
        onError: (Object _) {
          if (retryable) retire();
        },
      ),
    );
  }

  Future<void> ready(String chat) async {
    if (_writing[chat] case final writing?) await writing;
  }

  Future<void> settled(Iterable<String> chats) => Future.wait([
    for (final chat in chats)
      if (_writing[chat] case final writing?)
        writing.then((_) {}, onError: (Object _) {}),
  ]);

  bool owns(PendingOpening opening) =>
      opening.client != null &&
      identical(opening.client, currentClient()) &&
      opening.client?.auth.currentUser?.id == opening.user;

  // Older queued openings can still contain a project snapshot.
  Future<Map<String, dynamic>> _insert(
    SupabaseClient client,
    Map<String, Object?> fields,
  ) async {
    final saved = await client
        .from('chats')
        .insert(Map.of(fields)..remove('project'))
        .select('state, created_at, updated_at')
        .single();
    return {...fields, ...saved}..remove('project');
  }

  /// Wait for confirmation before replacing a local task. A lost response
  /// can leave this exact opening on the server. Never overwrite it on retry.
  Future<({Map<String, dynamic> row, bool conflict})> publishDraft(
    Map<String, Object?> made,
  ) async {
    final client = currentClient()!;
    final user = client.auth.currentUser?.id;
    if (user == null ||
        made['state'] != 'waiting' ||
        made.containsKey('task_uuid')) {
      throw StateError('A draft must wait for Start.');
    }
    try {
      return (row: await _insert(client, made), conflict: false);
    } on PostgrestException catch (error) {
      if (error.code != '23505' ||
          !identical(client, currentClient()) ||
          client.auth.currentUser?.id != user) {
        rethrow;
      }
      final row = await client
          .from('chats')
          .select()
          .eq('id', made['id']!)
          .single();
      return (row: row, conflict: !_sameDraft(made, row));
    }
  }

  /// Compare every submitted field, including the project ID and rule data.
  /// Optional columns still matter when a retry removes a previous choice.
  static bool _sameDraft(Map<String, Object?> made, Map<String, dynamic> row) {
    const defaults = <String, Object?>{
      'workspace': null,
      'project_id': null,
      'project_archive_id': null,
      'rules': [],
      'roles': [],
      'allow_sets': [],
      'account': null,
      'task_uuid': null,
      'parent_id': null,
      'preface': null,
      'files': null,
      'context': '',
      'notes': '',
      'carry_on': false,
    };
    const equality = DeepCollectionEquality();
    final expected = {...defaults, ...made}..remove('project');
    final accepted = {...defaults, ...row};
    return expected.entries.every(
      (e) => equality.equals(e.value, accepted[e.key]),
    );
  }

  Future<Map<String, dynamic>> publish(
    String chat,
    PendingOpening opening, {
    bool Function()? cancelled,
  }) async {
    final (:client, :user, :made, :files, row: _) = opening;
    if (client == null || !owns(opening)) {
      throw StateError('The account changed.');
    }
    Future<Map<String, dynamic>> insert(Map<String, Object?> fields) {
      if (!owns(opening)) throw StateError('The account changed.');
      return _insert(client, {
        ...fields,
        if (cancelled?.call() == true) 'state': 'ended',
      });
    }

    // A retry uses the same keys. Let an earlier cleanup retire before it
    // can race the new upload and delete files from the retry.
    if (_cleaning[chat] case final cleanup?) await cleanup;
    if (!owns(opening)) throw StateError('The account changed.');
    try {
      final put = await uploads.upload(client, chat, files);
      final fields = {...made, if (put.isNotEmpty) 'files': put};
      try {
        return await insert(fields);
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST204' || !error.message.contains('language')) {
          rethrow;
        }
        return await insert({...fields}..remove('language'));
      }
    } catch (_) {
      final cleanup = _cleaning[chat] = uploads.remove(client, user, chat);
      unawaited(
        cleanup.whenComplete(() {
          if (identical(_cleaning[chat], cleanup)) _cleaning.remove(chat);
        }),
      );
      rethrow;
    }
  }
}
