import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'markdown_text.dart';

/// Opens a draft or sent chat photo with room to zoom and pan; [action]
/// stands at the end of its head, as the gallery's selection mark does.
Future<void> showPhotoViewer(
  BuildContext context, {
  required FutureOr<ImageProvider> Function() image,
  ImageProvider? preview,
  required String name,
  String caption = '',
  String? time,
  Widget? action,
}) => showDialog<void>(
  context: context,
  useSafeArea: false,
  builder: (context) => Dialog.fullscreen(
    child: _PhotoViewer(
      image: image,
      preview: preview,
      name: name,
      caption: caption,
      time: time,
      action: action,
    ),
  ),
);

class _PhotoViewer extends StatefulWidget {
  final FutureOr<ImageProvider> Function() image;
  final ImageProvider? preview;
  final String name;
  final String caption;
  final String? time;
  final Widget? action;

  const _PhotoViewer({
    required this.image,
    required this.preview,
    required this.name,
    required this.caption,
    required this.time,
    required this.action,
  });

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  bool _showControls = true;
  late final _original = widget.image();

  static const _broken = Icon(
    Icons.broken_image_outlined,
    color: Colors.white70,
  );

  Widget _thumbnail() {
    final preview = widget.preview;
    return preview == null
        ? const SizedBox()
        : Image(
            image: preview,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox(),
          );
  }

  Widget _picture() {
    final original = _original;
    return FutureBuilder<ImageProvider>(
      future: original is Future<ImageProvider> ? original : null,
      initialData: original is ImageProvider ? original : null,
      builder: (context, snapshot) {
        final image = snapshot.data;
        if (image == null) return snapshot.hasError ? _broken : _thumbnail();
        return Image(
          image: image,
          semanticLabel: widget.name,
          fit: BoxFit.contain,
          frameBuilder: widget.preview == null
              ? null
              : (context, child, frame, synchronous) =>
                    frame != null || synchronous ? child : _thumbnail(),
          errorBuilder: (_, _, _) => _broken,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final time = widget.time;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              onTap: () => setState(() => _showControls = !_showControls),
              child: InteractiveViewer(
                maxScale: 5,
                child: Center(child: _picture()),
              ),
            ),
            if (_showControls)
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
                      subtitle: time == null
                          ? null
                          : Text(
                              time,
                              style: const TextStyle(color: Colors.white70),
                            ),
                      trailing: widget.action,
                    ),
                  ),
                ),
              ),
            if (_showControls && widget.caption.trim().isNotEmpty)
              Align(
                alignment: Alignment.bottomCenter,
                child: ColoredBox(
                  color: Colors.black54,
                  child: SafeArea(
                    top: false,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * 0.25,
                      ),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: SizedBox(
                          width: double.infinity,
                          child: Theme(
                            data: ThemeData.dark(),
                            child: MarkdownText(widget.caption, size: 16),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
