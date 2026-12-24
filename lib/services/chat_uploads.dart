import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/models/task.dart';
import 'attachments.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'chat_photos.dart';

/// Stages local previews and uploads the references delivered with a command.
class ChatUploads {
  final File? Function(Attachment) fileOf;
  final ChatPhotos photos;

  ChatUploads(this.fileOf, this.photos);

  String key(String chat, Attachment file) => '$chat/${p.dirname(file.file)}';

  List<Map<String, Object?>> references(String chat, List<Attachment> files) =>
      [
        for (final file in files)
          {
            'key': key(chat, file),
            'name': file.name,
            'mime': file.mime,
            'size': file.size,
          },
      ];

  Future<void> remember(
    SupabaseClient client,
    String chat,
    List<Attachment> files,
  ) async {
    final user = client.auth.currentUser?.id;
    if (user == null) return;
    await Future.wait([
      for (final attachment in files)
        if (attachment.isImage)
          if (fileOf(attachment) case final file?)
            photos.remember(client, user, key(chat, attachment), file),
    ]);
  }

  Future<List<Map<String, Object?>>> upload(
    SupabaseClient client,
    String chat,
    List<Attachment> files, {
    Future<void>? copies,
    void Function(int completed)? onUploaded,
  }) async {
    if (files.isEmpty) return const [];
    final user = client.auth.currentUser?.id;
    final kept = copies ?? remember(client, chat, files);
    try {
      final uploaded = <Map<String, Object?>>[];
      for (final attachment in files) {
        final file = fileOf(attachment);
        if (file == null) throw StateError('The attachment is unavailable.');
        if (client.auth.currentUser?.id != user) {
          throw StateError('The account changed.');
        }
        uploaded.add(
          await ChatFiles.upload(
            client,
            key(chat, attachment),
            file,
            name: attachment.name,
            mime: attachment.mime,
            size: attachment.size,
            upsert: true,
          ),
        );
        onUploaded?.call(uploaded.length);
      }
      return uploaded;
    } finally {
      // The compose flow can delete its picked copies as soon as we return.
      await kept;
    }
  }

  void sending(
    SupabaseClient client,
    String chat,
    List<Attachment> files,
    Future<void> sent,
  ) {
    final user = client.auth.currentUser?.id;
    if (user == null) return;
    for (final file in files.where((file) => file.isImage)) {
      photos.sending(client, user, key(chat, file), sent);
    }
  }

  void release(List<Attachment> files) {
    for (final attachment in files) {
      final folder = fileOf(attachment)?.parent;
      if (folder == null) continue;
      unawaited(
        folder.delete(recursive: true).then((_) {}, onError: (Object _) {}),
      );
    }
  }

  /// Photos and undelivered files are retired with their opening account.
  Future<void> remove(SupabaseClient client, String? user, String chat) async {
    if (user == null || client.auth.currentUser?.id != user) return;
    try {
      final folder = '$user/$chat';
      final bucket = client.storage.from(ChatFiles.bucket);
      const limit = 100;
      while (client.auth.currentUser?.id == user) {
        final left = await bucket.list(
          path: folder,
          searchOptions: const SearchOptions(limit: limit),
        );
        if (left.isEmpty || client.auth.currentUser?.id != user) return;
        final removed = await bucket.remove([
          for (final file in left) '$folder/${file.name}',
        ]);
        if (left.length < limit || removed.isEmpty) return;
      }
    } catch (_) {
      // Offline, or a server without the bucket: they wait there.
    }
  }
}

ChatUploads appChatUploads() =>
    ChatUploads(Attachments.instance.fileOf, ChatPhotos.instance);
