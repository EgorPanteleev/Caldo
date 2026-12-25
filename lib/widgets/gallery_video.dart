import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../l10n/strings.dart';
import 'photo_viewer.dart';

Future<void> showGalleryVideo(
  BuildContext context, {
  required Future<Uri?> Function() video,
  ImageProvider? preview,
  required String name,
  required Widget action,
  MediaOpening? opening,
}) => showPhotoRoute(
  context,
  rootNavigator: true,
  opening: opening,
  builder: (_) => _GalleryVideo(video, preview, name, action),
);

String galleryVideoTime(Duration duration) {
  final seconds = duration.inSeconds;
  final hours = seconds ~/ 3600;
  final minutes = (seconds ~/ 60) % 60;
  final remainder = (seconds % 60).toString().padLeft(2, '0');
  if (hours == 0) return '$minutes:$remainder';
  return '$hours:${minutes.toString().padLeft(2, '0')}:$remainder';
}

class _GalleryVideo extends StatefulWidget {
  final Future<Uri?> Function() video;
  final ImageProvider? preview;
  final String name;
  final Widget action;

  const _GalleryVideo(this.video, this.preview, this.name, this.action);

  @override
  State<_GalleryVideo> createState() => _GalleryVideoState();
}

class _GalleryVideoState extends State<_GalleryVideo> {
  VideoPlayerController? _player;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    final uri = await widget.video();
    if (!mounted) return;
    if (uri == null) {
      setState(() => _failed = true);
      return;
    }
    final player = uri.isScheme('file')
        ? VideoPlayerController.file(File.fromUri(uri))
        : VideoPlayerController.contentUri(uri);
    setState(() => _player = player);
    try {
      await player.initialize();
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await player.play();
      }
    } on PlatformException {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    unawaited(_player?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_player case final player?)
            ValueListenableBuilder(
              valueListenable: player,
              builder: (context, value, _) {
                if (_failed || value.hasError || !value.isInitialized) {
                  return _placeholder(failed: _failed || value.hasError);
                }
                return Stack(
                  children: [
                    Center(
                      child: AspectRatio(
                        aspectRatio: value.aspectRatio,
                        child: VideoPlayer(player),
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: ColoredBox(
                        color: Colors.black54,
                        child: SafeArea(
                          top: false,
                          child: Row(
                            children: [
                              IconButton(
                                color: Colors.white,
                                tooltip: value.isPlaying
                                    ? S.of(context).attachmentPauseVideo
                                    : S.of(context).attachmentPlayVideo,
                                icon: Icon(
                                  value.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                                onPressed: value.isPlaying
                                    ? player.pause
                                    : player.play,
                              ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 16,
                                  ),
                                  child: VideoProgressIndicator(
                                    player,
                                    allowScrubbing: true,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 18,
                                    ),
                                    colors: const VideoProgressColors(
                                      playedColor: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  end: 12,
                                ),
                                child: Text(
                                  '${galleryVideoTime(value.position)} / '
                                  '${galleryVideoTime(value.duration)}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            )
          else
            _placeholder(failed: _failed),
          Align(
            alignment: Alignment.topCenter,
            child: ColoredBox(
              color: Colors.black54,
              child: SafeArea(
                bottom: false,
                child: ListTile(
                  leading: const BackButton(color: Colors.white),
                  title: Text(
                    widget.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: widget.action,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _placeholder({required bool failed}) => Stack(
    fit: StackFit.expand,
    children: [
      if (widget.preview case final preview?)
        Image(
          image: preview,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      Center(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black54,
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: failed
                ? Icon(
                    Icons.error_outline,
                    color: Colors.white,
                    semanticLabel: S.of(context).attachmentReadFailed,
                  )
                : const CircularProgressIndicator(color: Colors.white),
          ),
        ),
      ),
    ],
  );
}
