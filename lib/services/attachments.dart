import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../db/database.dart';
import 'package:caldo_worker/models/task.dart';
import '../utils/platform.dart';
import 'attachment_ingestion.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'desktop.dart';
import 'local_attachment_files.dart';

/// Where an attachment is taken from.
enum AttachFrom { photos, camera, files, media }

/// What a pick came back with: the copies made, and the names of any left
/// out for being too big.
class Picked {
  final List<Attachment> attached;
  final List<String> tooBig;
  final int unreadable;

  const Picked(this.attached, [this.tooBig = const [], this.unreadable = 0]);

  static const none = Picked([]);

  factory Picked.fromPlatform(Map<Object?, Object?>? answer) {
    if (answer == null) return none;
    return Picked(
      [
        for (final item in answer['attached'] as List? ?? const [])
          ?Attachment.fromJson(item),
      ],
      [for (final name in answer['tooBig'] as List? ?? const []) '$name'],
      answer['unreadable'] as int? ?? 0,
    );
  }
}

enum GalleryAccess { unsupported, none, partial, full }

typedef GalleryPhoto = ({
  String id,
  String name,
  bool video,
  Duration? duration,
  DateTime? date,
});
typedef GalleryAlbum = ({
  String? bucket,
  String name,
  int count,
  bool videos,
  String cover,
});
typedef GalleryPage = ({
  GalleryAccess access,
  List<GalleryPhoto> photos,
  bool more,
});

/// The files and photos attached to tasks: picked through Android's own
/// pickers or taken with the camera, copied into Caldo's own storage, and
/// opened in whatever app on the phone reads them (the `caldo/attachments`
/// channel, `Attachments.kt`). On a desktop the same is done from here
/// (`Desktop`), with the system's file dialog for a picker and no camera.
///
/// A copy is kept rather than a link to the original. A picked document's
/// link lasts only as long as the grant that came with it, the photo
/// picker's for the life of the app that asked, and an original can be
/// moved or deleted from under it; the copy is the task's own.
///
/// Nothing deletes a copy when a task lets go of it. Undo writes a task back
/// as it was, attachments and all, and a task closed with its form cancelled
/// leaves copies nothing will ever refer to; the ones no task refers to are
/// swept up on the next start instead ([sweep]), as the alarms are rebuilt
/// from the agenda rather than kept in step by hand.
class Attachments {
  Attachments._();
  static final Attachments instance = Attachments._();

  static const _channel = MethodChannel('caldo/attachments');

  /// The directory the copies are kept in, once Android has said where that
  /// is ([enable]) or a test has.
  String? dir;

  /// Asks Android where the copies are kept. Called from `main` and nowhere
  /// else, so a widget test, which nothing on the platform side answers,
  /// draws every attachment as missing rather than throwing.
  Future<void> enable() async {
    dir = onDesktop
        ? Desktop.attachments
        : await _channel.invokeMethod<String>('dir');
  }

  /// The copy of [a], or null when there is nowhere to look.
  File? fileOf(Attachment a) {
    final d = dir;
    return d == null ? null : File(p.join(d, a.file));
  }

  /// Whether [a]'s copy is on this phone. A task restored from a backup
  /// made elsewhere names files that never came with it.
  bool has(Attachment a) => fileOf(a)?.existsSync() ?? false;

  /// [a]'s copy deleted, with the folder it was made in: it was the chat's
  /// to send, not a task's to keep.
  void discardChatCopy(Attachment a) {
    final folder = fileOf(a)?.parent;
    if (folder == null) return;
    unawaited(
      folder.delete(recursive: true).then((_) {}, onError: (Object _) {}),
    );
  }

  /// Has the user pick photos or files, or take a photo, and copies them in.
  /// Nothing comes back when they back out.
  Future<Picked> pick(AttachFrom from) async {
    if (onDesktop) {
      // The system's file dialog, and the copying done here: a path on a
      // desktop needs no grant to be read.
      final paths = await Desktop.pickFiles(images: from == AttachFrom.photos);
      final copied = await copyLocalAttachments(
        paths,
        into: dir ?? Desktop.attachments,
      );
      return Picked(copied.attached, copied.tooBig);
    }
    return Picked.fromPlatform(
      await _ask<Map<Object?, Object?>>('pick', {'from': from.name}),
    );
  }

  /// Stages a Linux clipboard image as a chat-owned copy. A null result
  /// lets the editor paste text through its usual action.
  Future<Picked?> pasteChatImage() async {
    final folder = dir;
    if (!onDesktop || folder == null) return null;
    final image = await _ask<Map<Object?, Object?>>(
      'readClipboardImage',
      ChatFiles.largestFile,
    );
    final mime = image?['mime'];
    if (mime is! String) return null;
    final extension = switch (mime) {
      'image/jpeg' => 'jpg',
      'image/png' ||
      'image/webp' ||
      'image/gif' ||
      'image/bmp' => mime.substring('image/'.length),
      _ => null,
    };
    if (extension == null) return null;
    final name = 'clipboard.$extension';
    if (image?['tooBig'] == true) return Picked(const [], [name]);
    final bytes = image?['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) return const Picked([], [], 1);
    final copied = await ingestAttachments(
      [
        (
          name: name,
          mime: mime,
          length: () async => bytes.length,
          open: () async {
            var offset = 0;
            return (
              read: (int count) async {
                final end = min(offset + count, bytes.length);
                final chunk = Uint8List.sublistView(bytes, offset, end);
                offset = end;
                return chunk;
              },
              close: () async {},
            );
          },
        ),
      ],
      into: folder,
      limit: ChatFiles.largestFile,
    );
    return Picked(
      copied.attached,
      copied.tooBig,
      copied.attached.isEmpty && copied.tooBig.isEmpty ? 1 : 0,
    );
  }

  Future<List<GalleryAlbum>?> galleryAlbums() async {
    final rows = await _ask<List<Object?>>('galleryAlbums');
    if (rows == null) return null;
    return [
      for (final row in rows.cast<Map>())
        (
          bucket: row['bucket'] as String?,
          name: row['name'] as String,
          count: row['count'] as int,
          videos: row['videos'] == true,
          cover: row['cover'] as String,
        ),
    ];
  }

  Future<GalleryPage?> galleryPage(int offset, {GalleryAlbum? album}) async {
    final page = await _ask<Map<Object?, Object?>>('galleryPage', {
      'offset': offset,
      'bucket': ?album?.bucket,
      if (album?.videos == true) 'videos': true,
    });
    if (page == null) return null;
    return (
      access: GalleryAccess.values.byName(page['access'] as String),
      photos: [
        for (final photo in page['photos'] as List)
          (
            id: photo['id'] as String,
            name: photo['name'] as String,
            video: photo['video'] == true,
            date: switch (photo['dateMs']) {
              final int ms when ms > 0 && ms <= 8640000000000000 =>
                DateTime.fromMillisecondsSinceEpoch(ms),
              _ => null,
            },
            duration: switch (photo['durationMs']) {
              final int ms when ms > 0 => Duration(milliseconds: ms),
              _ => null,
            },
          ),
      ],
      more: page['more'] as bool,
    );
  }

  Future<void> requestGalleryAccess() => _ask<void>('galleryAccess');

  Future<bool> cameraAccess({required bool request}) async =>
      await _ask<bool>('cameraAccess', {'request': request}) ?? false;

  Future<Uint8List?> thumbnailOf(String id, int side) =>
      _ask<Uint8List>('galleryThumbnail', {'id': id, 'side': side});

  /// The photo itself, its longer side at most [side] pixels.
  Future<Uint8List?> imageOf(String id, int side) =>
      _ask<Uint8List>('galleryImage', {'id': id, 'side': side});

  Future<Uri?> videoOf(GalleryPhoto video) async {
    final uri = await _ask<String>('galleryVideo', {'id': video.id});
    return uri == null ? null : Uri.parse(uri);
  }

  Future<Picked> pickFromGallery(List<String> ids) async => Picked.fromPlatform(
    await _ask<Map<Object?, Object?>>('galleryPick', {'ids': ids}),
  );

  Future<T?> _ask<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Opens [a] in whatever app on the phone reads its type. False when
  /// there is none, or the copy is not here.
  Future<bool> open(Attachment a) async {
    if (onDesktop) {
      final file = fileOf(a);
      return file != null && file.existsSync() && await Desktop.open(file.path);
    }
    try {
      return await _channel.invokeMethod<bool>('open', {
            'file': a.file,
            'mime': a.mime,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Deletes every copy no task refers to.
  Future<void> sweep() async {
    if (dir == null) return;
    await AppDatabase.instance.withAttachmentSnapshot(
      (tasks, queued) => sweepAgainst(tasks, queued: queued),
    );
  }

  /// Deletes the copies in [dir] that none of [tasks] refers to, unless
  /// made within the last hour: one picked into a form still open — or
  /// open when Android put the app away to show the picker or the camera —
  /// belongs to no task yet.
  Future<void> sweepAgainst(
    Iterable<Task> tasks, {
    DateTime? now,
    Set<String> queued = const {},
  }) async {
    final d = dir;
    if (d == null) return;
    final folder = Directory(d);
    if (await FileSystemEntity.type(d, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final kept = {
      ...queued,
      for (final t in tasks)
        for (final a in t.attachments) a.file,
    };
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(hours: 1));
    // Each copy is in a folder of its own (see `Attachments.kt`), which
    // goes with it.
    final folders = <Directory>[];
    await for (final entry in folder.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is Directory) folders.add(entry);
      if (entry is! File || kept.contains(p.relative(entry.path, from: d))) {
        continue;
      }
      try {
        if ((await entry.lastModified()).isBefore(cutoff)) {
          await entry.delete();
        }
      } on FileSystemException {
        // Gone already, or not ours to delete; the next start tries again.
      }
    }
    for (final emptied in folders.reversed) {
      try {
        if (await emptied.list().isEmpty) await emptied.delete();
      } on FileSystemException {
        // As above.
      }
    }
  }
}
