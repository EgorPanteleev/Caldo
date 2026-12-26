import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/attachments.dart';
import '../theme/app_theme.dart';
import '../theme/effect_settings.dart';
import '../theme/look.dart';
import 'islands.dart';
import 'popups.dart';

String _label(S s, GalleryAlbum album) => album.videos
    ? s.attachmentAllVideos
    : album.bucket == null
    ? s.attachmentAllMedia
    : album.name;

const _night = Color(0xFF1C2C42);

Color galleryControlColour(BuildContext context, Color fill) {
  final brightness = Theme.of(context).brightness;
  final stock =
      brightness == Brightness.dark &&
      Look.current.colourOf(Surface.popups, brightness) == null &&
      Look.current.colourOf(Surface.chatIslands, brightness) == null;
  return Island.colourOver(
    context,
    stock ? _night : fill,
    surface: Surface.chatIslands,
  );
}

class GalleryHandle extends StatelessWidget {
  const GalleryHandle({super.key, required this.busy});

  final bool busy;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 24,
    child: Center(
      child: Container(
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: AppTheme.of(context).text.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(2),
        ),
        child: busy ? const LinearProgressIndicator() : null,
      ),
    ),
  );
}

/// Floating controls stay solid over moving photos, even with glass enabled.
class GalleryHeader extends StatelessWidget {
  const GalleryHeader({
    super.key,
    required this.fill,
    required this.album,
    required this.busy,
    required this.onBack,
    required this.onClose,
    required this.onBrowse,
    required this.onAlbum,
    required this.cover,
  });

  final Color fill;
  final GalleryAlbum? album;
  final bool busy;
  final VoidCallback onBack;
  final VoidCallback onClose;
  final VoidCallback onBrowse;
  final ValueChanged<GalleryAlbum>? onAlbum;
  final Widget Function(String id) cover;

  static Rect _bounds(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject();
    return box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  }

  Future<void> _albums(BuildContext context) async {
    // Closing the keyboard can take the header out of the still-open sheet.
    final sheet = ModalRoute.of(context);
    final result = await showIslandPopup<GalleryAlbum>(
      context: context,
      anchor: _bounds(context).deflate(6),
      scrollsItself: true,
      colour: (Theme.of(context).brightness == Brightness.dark ? _night : fill)
          .withValues(alpha: 0.87),
      effects: [
        Effect(EffectKind.blur, const {'radius': 22.0}),
      ],
      child: _Albums(cover: cover),
    );
    if (sheet?.isCurrent == true && result != null) onAlbum?.call(result);
  }

  Future<void> _more(BuildContext context) async {
    final sheet = ModalRoute.of(context);
    final action = await showCornerMenu<VoidCallback>(
      context: context,
      anchor: _bounds(context),
      items: [
        PopupMenuItem(
          value: onBrowse,
          child: Text(S.of(context).attachmentBrowsePhotos),
        ),
        PopupMenuItem(
          value: onClose,
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
    if (sheet?.isCurrent == true) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final words = MaterialLocalizations.of(context);
    final colour = galleryControlColour(context, fill);
    final canChoose = !busy && onAlbum != null;
    final current = album;
    Widget pill(Widget child) => Material(
      color: colour,
      shape: StadiumBorder(side: BorderSide(color: p.border)),
      clipBehavior: Clip.antiAlias,
      child: child,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [fill, fill.withValues(alpha: 0)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Row(
          children: [
            pill(
              IconButton(
                tooltip: words.backButtonTooltip,
                onPressed: busy ? null : onBack,
                icon: Icon(Icons.arrow_back_rounded, color: p.text),
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: pill(
                    InkWell(
                      onTap: canChoose ? () => _albums(context) : null,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: EdgeInsetsDirectional.only(
                          start: 18,
                          end: canChoose ? 10 : 18,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                current == null
                                    ? s.attachmentGallery
                                    : _label(s, current),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (canChoose)
                              Icon(Icons.arrow_drop_down, color: p.text),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (busy)
              const Padding(
                padding: EdgeInsets.all(14),
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              pill(
                Builder(
                  builder: (context) => IconButton(
                    tooltip: s.chatMore,
                    onPressed: () => _more(context),
                    icon: Icon(Icons.more_vert, color: p.text),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Albums extends StatefulWidget {
  const _Albums({required this.cover});

  final Widget Function(String id) cover;

  @override
  State<_Albums> createState() => _AlbumsState();
}

class _AlbumsState extends State<_Albums> {
  late final _albums = Attachments.instance.galleryAlbums();

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    return FutureBuilder(
      future: _albums,
      builder: (context, snapshot) {
        final albums = snapshot.data;
        if (albums == null || albums.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              heightFactor: 1,
              child: snapshot.connectionState == ConnectionState.waiting
                  ? const CircularProgressIndicator()
                  : Text(
                      albums == null
                          ? s.attachmentReadFailed
                          : s.attachmentNoPhotos,
                    ),
            ),
          );
        }
        return ListView.builder(
          shrinkWrap: true,
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemCount: albums.length,
          itemBuilder: (context, index) {
            final album = albums[index];
            return InkWell(
              onTap: () => Navigator.pop(context, album),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox.square(
                        dimension: 32,
                        child: widget.cover(album.cover),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        _label(s, album),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(color: p.text, fontSize: 17),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${album.count}',
                      style: TextStyle(
                        color: p.text.withValues(alpha: 0.46),
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
