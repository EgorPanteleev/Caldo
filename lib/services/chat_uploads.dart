import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:path/path.dart' as p;
import 'package:supabase/supabase.dart';

import 'package:caldo_worker/models/task.dart';
import '../utils/platform.dart';
import 'attachments.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'chat_photos.dart';
import 'chat_transfer.dart';

/// Only the upload can be repeated safely. A broken connection later,
/// while submitting the message, can mean a lost receipt.
bool chatConnectionLost(Object error) =>
    error is ClientException ||
    error is SocketException ||
    error is HttpException ||
    error is TimeoutException;

class ChatUploadFailure implements Exception {
  final String name;
  final Exception cause;

  ChatUploadFailure(this.name, this.cause);

  bool get unreadable => cause is FileSystemException;

  bool get temporary {
    final error = cause;
    if (error is StorageException) {
      final status = int.tryParse(error.statusCode ?? '');
      return status == 408 ||
          status == 429 ||
          (status != null && status >= 500 && status < 600);
    }
    return chatConnectionLost(error) || error is AuthRetryableFetchException;
  }

  @override
  String toString() => 'Could not upload $name';
}

/// Stages local previews and uploads the references delivered with a command.
class ChatUploads {
  final File? Function(Attachment) fileOf;
  final ChatPhotos photos;
  final SupabaseClient? Function()? currentClient;

  ChatUploads(this.fileOf, this.photos, {this.currentClient});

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

  bool _preview(Attachment file) =>
      file.isImage || !onDesktop && file.mime.startsWith('video/');

  Future<void> remember(
    SupabaseClient client,
    String chat,
    List<Attachment> files,
  ) async {
    final user = client.auth.currentUser?.id;
    if (user == null) return;
    await Future.wait([
      for (final attachment in files)
        if (_preview(attachment))
          if (fileOf(attachment) case final file?)
            photos.remember(client, user, key(chat, attachment), file),
    ]);
  }

  Future<List<Map<String, Object?>>> upload(
    SupabaseClient client,
    String chat,
    List<Attachment> files, {
    Future<void>? copies,
    ChatUpload? progress,
  }) async {
    if (files.isEmpty) return const [];
    final user = client.auth.currentUser?.id;
    final kept = copies ?? remember(client, chat, files);
    try {
      final uploaded = <Map<String, Object?>>[];
      for (final attachment in files) {
        final file = fileOf(attachment);
        if (file == null) {
          throw ChatUploadFailure(attachment.name, const FileSystemException());
        }
        final transfer = ChatTransfer();
        progress?.transfer = transfer;
        progress?.value = uploaded.length;
        try {
          uploaded.add(
            await _put(client, user, chat, attachment, file, transfer),
          );
        } finally {
          transfer.finish();
          progress?.transfer = null;
        }
      }
      progress?.value = uploaded.length;
      return uploaded;
    } finally {
      // The compose flow can delete its picked copies as soon as we return.
      await kept;
    }
  }

  // The same picked copy always replaces the same object. Only repeat
  // this write, never the inbox insert that hands it to the worker.
  Future<Map<String, Object?>> _put(
    SupabaseClient client,
    String? user,
    String chat,
    Attachment attachment,
    File file,
    ChatTransfer transfer,
  ) async {
    const delays = [Duration(milliseconds: 400), Duration(seconds: 1)];
    for (var attempt = 0; ; attempt++) {
      if (user == null ||
          client.auth.currentUser?.id != user ||
          currentClient != null && !identical(currentClient!(), client)) {
        throw StateError('The account changed.');
      }
      try {
        final object = key(chat, attachment);
        if (!attachment.isImage && !attachment.mime.startsWith('video/')) {
          return await ChatFiles.upload(
            client,
            object,
            file,
            name: attachment.name,
            mime: attachment.mime,
            size: attachment.size,
            upsert: true,
          );
        }
        final shape = await transfer.upload(
          client,
          user,
          object,
          file,
          attachment.mime,
          attachment.size,
        );
        transfer.check();
        return {
          'key': object,
          'name': attachment.name,
          'mime': attachment.mime,
          'size': attachment.size,
          'width': ?shape?.width,
          'height': ?shape?.height,
        };
      } on Exception catch (error) {
        transfer.check();
        final failure = ChatUploadFailure(attachment.name, error);
        if (attempt == delays.length || !failure.temporary) throw failure;
        await Future<void>.delayed(delays[attempt]);
      }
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
    for (final file in files.where(_preview)) {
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

ChatUploads appChatUploads(SupabaseClient? Function() currentClient) =>
    ChatUploads(
      Attachments.instance.fileOf,
      ChatPhotos.instance,
      currentClient: currentClient,
    );
