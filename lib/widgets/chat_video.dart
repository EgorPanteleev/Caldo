import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../l10n/strings.dart';
import '../services/chat_transfer.dart';
import '../theme/app_theme.dart';
import '../utils/platform.dart';
import 'chat_transfer_overlay.dart';
import 'gallery_video.dart';

class ChatVideo extends StatefulWidget {
  final String name;
  final Future<File> Function() read;
  final ChatTransfer? Function() download;
  final ChatTransfer? upload;
  final String? label;
  final Widget idle;

  const ChatVideo({
    super.key,
    required this.name,
    required this.read,
    required this.download,
    required this.upload,
    required this.label,
    required this.idle,
  });

  @override
  State<ChatVideo> createState() => _ChatVideoState();
}

class _ChatVideoState extends State<ChatVideo> {
  bool _opening = false;
  bool _failed = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _failed = false;
    });
    try {
      final file = await widget.read();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      await showGalleryVideo(
        context,
        video: () async => file.uri,
        name: widget.name,
        action: const SizedBox.shrink(),
      );
    } on ChatTransferCancelled {
      // The file remains available to open again.
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.upload case final upload?) return _progress(context, upload);
    if (onDesktop || widget.label != null) return widget.idle;
    final download = widget.download();
    if (download != null) {
      // A reopened row can outlive the one which requested the video.
      return ValueListenableBuilder(
        valueListenable: download,
        child: _progress(context, download),
        builder: (_, progress, child) =>
            progress == null ? _idle(context) : child!,
      );
    }
    return _idle(context);
  }

  Widget _idle(BuildContext context) {
    return InkWell(
      onTap: _open,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          widget.idle,
          if (_failed) Text(S.of(context).attachmentReadFailed),
        ],
      ),
    );
  }

  Widget _progress(BuildContext context, ChatTransfer transfer) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: min(320, MediaQuery.sizeOf(context).width * .72),
        height: 174,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppTheme.of(context).panelHi),
            if (transfer.source case final file? when Platform.isAndroid)
              _VideoFrame(file),
            Positioned(
              left: 82,
              right: 10,
              bottom: 8,
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                ),
              ),
            ),
            ChatTransferOverlay(transfer, label: widget.label),
          ],
        ),
      ),
    );
  }
}

/// Keep a paused first frame only while uploading, never a player per
/// video in the scrollback.
class _VideoFrame extends StatefulWidget {
  final File file;
  const _VideoFrame(this.file);

  @override
  State<_VideoFrame> createState() => _VideoFrameState();
}

class _VideoFrameState extends State<_VideoFrame> {
  late final VideoPlayerController _player;

  @override
  void initState() {
    super.initState();
    _player = VideoPlayerController.file(
      widget.file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _player.initialize().then((_) {
      if (mounted) setState(() {});
    }, onError: (Object _) {});
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _player.value;
    if (!value.isInitialized || value.size.isEmpty) {
      return const SizedBox.shrink();
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox.fromSize(
            size: value.size,
            child: VideoPlayer(_player),
          ),
        ),
        Positioned(
          left: 8,
          bottom: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                galleryVideoTime(value.duration),
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
