import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show Drag, DragStartBehavior;
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/attachments.dart';
import '../theme/app_theme.dart';
import 'gallery_camera.dart';
import 'gallery_header.dart';
import 'gallery_month.dart';
import 'gallery_placeholder.dart';
import 'gallery_scroll.dart';
import 'gallery_sheet_motion.dart';
import 'gallery_thumbnail_queue.dart';
import 'gallery_video.dart';
import 'photo_viewer.dart';
import 'popups.dart';

const chatGalleryGridKey = Key('chat-gallery-grid');

Future<Picked?> showChatAttachmentPicker(BuildContext context) {
  final requestCamera = popupRequestFocus(context) != false;
  return showDimmedSheet<Picked>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    dimEffects: false,
    motion: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Duration(milliseconds: 320),
            reverseDuration: Duration(milliseconds: 300),
          ),
    builder: (_) => _ChatAttachmentPicker(requestCamera: requestCamera),
  );
}

class _ChatAttachmentPicker extends StatefulWidget {
  const _ChatAttachmentPicker({required this.requestCamera});

  final bool requestCamera;

  @override
  State<_ChatAttachmentPicker> createState() => _ChatAttachmentPickerState();
}

class _ChatAttachmentPickerState extends State<_ChatAttachmentPicker>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _attachments = Attachments.instance;
  final _photos = <GalleryPhoto>[];
  final _listedIds = <String>{};
  late final AnimationController _extent;
  late final GalleryScrollController _scroll;
  final _canGoBack = ValueNotifier(false);
  // In the order picked, which is the order they are sent in. Only a
  // notifier, never this state: a pick rebuilds the tiles whose number
  // changed and the footer, not the grid.
  final _selection = ValueNotifier<List<String>>(const []);
  // Kept in the image cache while the sheet is open, so a photo scrolled
  // back to is drawn at once rather than read from the phone again.
  final _thumbnails = <_GalleryImage>{};
  final _thumbnailReads = GalleryThumbnailQueue<_GalleryImage, Uint8List?>(
    indexOf: (image) => image.gridIndex,
    load: (image) => Attachments.instance.thumbnailOf(image.id, image.side),
    afterLayout: (retry) {
      final binding = WidgetsBinding.instance;
      binding.scheduleFrameCallback((_) {
        binding.addPostFrameCallback((_) => retry());
      });
    },
  );
  late final _camera = GalleryCamera(requestPermission: widget.requestCamera);
  GalleryAlbum? _album;
  final _month = ValueNotifier<DateTime?>(null);
  bool _cameraInView = false;
  bool _viewing = false;
  GalleryAccess? _access;
  bool _loading = false;
  bool _busy = false;
  bool _more = true;
  bool _closing = false;
  var _sheet = const GallerySheetMotion(maximum: 0, safeTop: 0);
  double _minimum = 0;
  final _pull = GallerySheetPull();
  Drag? _handleDrag;
  // The library may change while a page is in flight, for example when the
  // app resumes after Android changes which photos it can see.
  int _offset = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _extent = AnimationController.unbounded(vsync: this)
      ..addListener(_updateBack);
    _scroll = GalleryScrollController(
      beginPull: _beginPull,
      stopHeight: _extent.stop,
      pullDown: _pullDown,
      scrollUp: _scrollUp,
      openingTravel: _openingTravel,
      endPull: _endPull,
      beginReturn: _beginReturn,
      setReturnHeight: _setReturnHeight,
      reduceMotion: () => MediaQuery.disableAnimationsOf(context),
    )..addListener(_updateBack);
    WidgetsBinding.instance.addObserver(this);
    _loadPage();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _extent.dispose();
    _scroll.dispose();
    _canGoBack.dispose();
    _selection.dispose();
    _month.dispose();
    _camera.dispose();
    for (final thumbnail in _thumbnails) {
      thumbnail.evict();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) {
      unawaited(_refresh());
    } else {
      unawaited(_updateCamera());
    }
  }

  Future<void> _updateCamera() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return _camera.show(
      _cameraInView &&
          _showCameraTile &&
          !_busy &&
          !_viewing &&
          !_closing &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed),
    );
  }

  bool get _showCameraTile => _album == null && _inline;

  bool get _inline => _access != null && _access != GalleryAccess.unsupported;

  void _cameraVisibility(bool visible, int generation) {
    if (generation != _generation || visible == _cameraInView) return;
    _cameraInView = visible;
    // Permission and texture changes must happen after the grid's layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) unawaited(_updateCamera());
    });
  }

  void _switchAlbum(GalleryAlbum album) {
    if (_busy || _closing || _viewing) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _album = album.bucket == null && !album.videos ? null : album;
    unawaited(_refresh(switching: true));
  }

  Future<void> _refresh({bool switching = false}) {
    setState(() {
      _generation++;
      _cameraInView = false;
      _offset = 0;
      _more = true;
      _loading = false;
      _photos.clear();
      _listedIds.clear();
      _month.value = null;
      if (!switching && _access != GalleryAccess.full) {
        _selection.value = const [];
      }
      _access = null;
    });
    unawaited(_updateCamera());
    return _loadPage(switching: switching);
  }

  Future<void> _loadPage({bool switching = false}) async {
    if (_loading || !_more) return;
    setState(() => _loading = true);
    final generation = _generation;
    final page = await _attachments.galleryPage(_offset, album: _album);
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _more = page?.more ?? false;
      if (page == null) {
        if (!switching && _offset == 0) _selection.value = const [];
        return;
      }
      _access = page.access;
      if (_offset == 0 &&
          page.access != GalleryAccess.full &&
          !(switching && page.access == GalleryAccess.partial)) {
        _selection.value = const [];
      }
      _photos.addAll(page.photos.where((photo) => _listedIds.add(photo.id)));
      _offset += page.photos.length;
    });
  }

  Future<void> _askForAccess() async {
    if (_busy || _viewing) return;
    setState(() => _busy = true);
    await _updateCamera();
    if (!mounted) return;
    await _attachments.requestGalleryAccess();
    if (!mounted) return;
    await _refresh();
    if (mounted) {
      setState(() => _busy = false);
      unawaited(_updateCamera());
    }
  }

  List<String> get _selected => _selection.value;

  void _toggle(String id) {
    _selection.value = _selected.contains(id)
        ? [..._selected.where((picked) => picked != id)]
        : [..._selected, id];
  }

  /// Opens the media with its selection mark in the viewer's header.
  Future<void> _view(
    GalleryPhoto photo,
    ImageProvider thumbnail,
    MediaOpening? opening,
  ) async {
    if (_busy || _viewing) return;
    _viewing = true;
    await _updateCamera();
    if (!mounted || _closing) return;
    final action = ValueListenableBuilder(
      valueListenable: _selection,
      builder: (context, selected, _) => _PickMark(
        order: _orderIn(selected, photo.id),
        padding: const EdgeInsets.all(12),
        onTap: () => _toggle(photo.id),
      ),
    );
    try {
      if (photo.video) {
        await showGalleryVideo(
          context,
          video: () => _attachments.videoOf(photo),
          preview: thumbnail,
          name: photo.name,
          action: action,
          opening: opening,
        );
        return;
      }
      final screen = MediaQuery.sizeOf(context).longestSide;
      final image = _GalleryImage(
        photo.id,
        (screen * MediaQuery.devicePixelRatioOf(context)).round(),
      );
      await showPhotoViewer(
        context,
        image: () => image,
        preview: thumbnail,
        previewSide: opening == null ? 145 : null,
        name: photo.name,
        action: action,
        opening: opening,
      );
      // A whole photo is many thumbnails' worth of the image cache.
      image.evict();
    } finally {
      _viewing = false;
      if (mounted) unawaited(_updateCamera());
    }
  }

  Future<void> _pick([AttachFrom? source]) async {
    if (_busy || _viewing) return;
    setState(() => _busy = true);
    await _updateCamera();
    if (!mounted) return;
    final external = source == null
        ? Picked.none
        : await _attachments.pick(source);
    if (!mounted) return;
    if (source != null &&
        external.attached.isEmpty &&
        external.tooBig.isEmpty &&
        external.unreadable == 0) {
      await _refresh();
      if (mounted) {
        setState(() => _busy = false);
        unawaited(_updateCamera());
      }
      return;
    }
    final selected = _selected;
    final inline = selected.isEmpty
        ? Picked.none
        : await _attachments.pickFromGallery(selected);
    if (!mounted) return;
    Navigator.of(context).pop(
      Picked(
        [...inline.attached, ...external.attached],
        [...inline.tooBig, ...external.tooBig],
        inline.unreadable + external.unreadable,
      ),
    );
  }

  double get _extra => _extent.value.clamp(_minimum, _maximum);

  double get _maximum => _sheet.maximum;

  double _openingTravel() => _sheet.openingTravel(_extra);

  void _beginPull() {
    _extent.stop();
    _pull.begin();
  }

  void _pullDown(double delta, {required bool dismissible}) {
    if (_closing) return;
    _extent.stop();
    final before = _extra;
    final next = _pull.lower(before, delta, floor: dismissible ? _minimum : 0);
    if (next != before) _extent.value = next;
  }

  double _scrollUp(double delta) {
    if (_closing) return 0;
    if (_extra >= _maximum) return delta;
    final (extent: next, :remainder) = _sheet.rise(_extra, delta);
    _extent.value = next;
    _pull.rose(next);
    return remainder;
  }

  bool _endPull(
    double velocity, {
    bool cancelled = false,
    bool dismissible = false,
  }) {
    if (_closing) return true;
    final result = _pull.release(
      _extra,
      velocity,
      minimum: _minimum,
      maximum: _maximum,
      cancelled: cancelled,
      dismissible: dismissible,
      busy: _busy,
    );
    if (result.dismiss) {
      _dismiss();
      return true;
    }
    if (result.restore case final target?) {
      _settle(target);
      return true;
    }
    return false;
  }

  void _settle(double target) {
    final distance = (target - _extra).abs();
    if (distance == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _extent.value = target;
      return;
    }
    _extent.animateTo(
      target,
      duration: GallerySheetMotion.settleDuration(distance),
      curve: Curves.easeOutCubic,
    );
  }

  void _updateBack() {
    final position = _scroll.hasClients ? _scroll.position : null;
    final scrolled =
        position != null &&
        position.hasContentDimensions &&
        position.pixels > position.minScrollExtent + galleryTopSlop;
    _canGoBack.value = _extra > galleryTopSlop || scrolled;
  }

  double _beginReturn() {
    if (_busy || _closing) return 0;
    _extent.stop();
    return math.max(0, _extra);
  }

  void _setReturnHeight(double height) {
    if (height != _extra) _extent.value = height;
  }

  void _backToCompact() {
    if (!_busy && !_closing) _scroll.returnToCompact();
  }

  void _dismiss() {
    if (_busy || _closing || ModalRoute.of(context)?.isCurrent != true) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final view = View.of(context);
    final safeTop = view.viewPadding.top / view.devicePixelRatio;
    final fill = gallerySheetColourOf(context);
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) return;
        _closing = true;
        unawaited(_updateCamera());
      },
      child: LayoutBuilder(
        builder: (context, bounds) {
          final short = bounds.maxHeight < 500;
          final initial = bounds.maxHeight * (short ? 0.89 : 0.64);
          final gridWidth = math.max(
            0.0,
            bounds.maxWidth - MediaQuery.paddingOf(context).horizontal,
          );
          _minimum = -initial * 0.5;
          _sheet = GallerySheetMotion(
            maximum: bounds.maxHeight - initial,
            safeTop: safeTop,
          );
          return Material(
            color: fill,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: p.border),
              borderRadius: _corners,
            ),
            clipBehavior: Clip.antiAlias,
            child: ValueListenableBuilder(
              valueListenable: _extent,
              builder: (_, _, child) {
                final height = initial + _extra;
                // Release the status-bar space throughout the fold so the
                // first row starts moving as soon as the sheet does.
                final inset = _sheet.topInset(_extra);
                return SizedBox(
                  height: height,
                  child: Padding(
                    padding: EdgeInsets.only(top: inset),
                    child: child,
                  ),
                );
              },
              child: SafeArea(
                top: false,
                child: Column(
                  children: [
                    Expanded(
                      child: NotificationListener<ScrollMetricsNotification>(
                        onNotification: (_) {
                          _updateBack();
                          return false;
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            _gallery(p, s, fill, gridWidth),
                            GalleryMonth(
                              scroll: _scroll,
                              month: _month,
                              expanded: _canGoBack,
                              fill: fill,
                            ),
                          ],
                        ),
                      ),
                    ),
                    ValueListenableBuilder(
                      valueListenable: _selection,
                      builder: (context, selected, _) =>
                          _footer(p, s, selected),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static const _corners = BorderRadius.vertical(top: Radius.circular(24));

  Widget _header(Color fill) => ValueListenableBuilder(
    valueListenable: _canGoBack,
    builder: (context, expanded, _) => GalleryHeader(
      fill: fill,
      album: _album,
      expanded: expanded,
      busy: _busy,
      onBack: _backToCompact,
      onClose: _dismiss,
      onBrowse: () => _pick(AttachFrom.media),
      onAlbum:
          _album != null ||
              _access == GalleryAccess.full ||
              _access == GalleryAccess.partial
          ? _switchAlbum
          : null,
      cover: (id) {
        final image = _GalleryImage(
          id,
          (32 * MediaQuery.devicePixelRatioOf(context)).ceil(),
          thumbnails: _thumbnailReads,
        );
        _thumbnails.add(image);
        return Image(
          image: image,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const Icon(Icons.image_outlined, size: 18),
        );
      },
    ),
  );

  Widget _gallery(AppPalette p, S s, Color fill, double width) {
    const inset = 2.0;
    const spacing = 2.0;
    final gridWidth = math.max(0.0, width - 2 * inset);
    final columns = math.max(3, (gridWidth / (145 + spacing)).ceil());
    final tileWidth = (gridWidth - (columns - 1) * spacing) / columns;
    final stride = tileWidth + spacing;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final pixels = (tileWidth * dpr).ceil().clamp(1, 384);
    final generation = _generation;
    final placeholderColour = GalleryPlaceholder.colourOver(context, fill);
    final cameraTiles = _showCameraTile ? 1 : 0;
    final grid = SliverGrid.builder(
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: spacing,
        crossAxisSpacing: spacing,
      ),
      itemCount: _photos.length + cameraTiles,
      itemBuilder: (context, index) {
        if (index < cameraTiles) {
          return _CameraTile(
            camera: _camera,
            onTap: _busy ? null : () => _pick(AttachFrom.camera),
          );
        }
        final photo = _photos[index - cameraTiles];
        final thumbnail = _GalleryImage(
          photo.id,
          pixels,
          thumbnails: _thumbnailReads,
          gridIndex: index,
        );
        _thumbnails.add(thumbnail);
        return _PhotoTile(
          key: ValueKey((_generation, photo.id)),
          photo: photo,
          thumbnail: thumbnail,
          placeholderColour: placeholderColour,
          selection: _selection,
          onOpen: _busy ? null : (opening) => _view(photo, thumbnail, opening),
          onPick: _busy ? null : () => _toggle(photo.id),
        );
      },
    );
    return NotificationListener<ScrollNotification>(
      onNotification: (notice) {
        if (!_busy && notice.metrics.extentAfter < 360 && _photos.isNotEmpty) {
          _loadPage();
        }
        return false;
      },
      child: CustomScrollView(
        key: chatGalleryGridKey,
        controller: _scroll,
        dragStartBehavior: DragStartBehavior.down,
        cacheExtent: 2 * stride,
        physics: const GalleryScrollPhysics(),
        slivers: [
          PinnedHeaderSliver(
            child: GestureDetector(
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragStart: (details) {
                _handleDrag = _scroll.dragHandle(
                  details,
                  () => _handleDrag = null,
                );
              },
              onVerticalDragUpdate: (details) => _handleDrag?.update(details),
              onVerticalDragEnd: (details) => _handleDrag?.end(details),
              onVerticalDragCancel: () => _handleDrag?.cancel(),
              child: RepaintBoundary(child: _header(fill)),
            ),
          ),
          if (_access == GalleryAccess.partial && _photos.isNotEmpty)
            SliverToBoxAdapter(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: TextButton.icon(
                    onPressed: _busy ? null : _askForAccess,
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: Text(s.attachmentMorePhotos),
                  ),
                ),
              ),
            ),
          if (_inline)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: inset),
              sliver: SliverLayoutBuilder(
                builder: (context, constraints) {
                  final offset = constraints.scrollOffset;
                  final covered = math.max(0.0, constraints.overlap);
                  // Give the mostly visible rows the first reader slots.
                  final halfTile = tileWidth / 2;
                  final first = ((offset + covered + halfTile) / stride)
                      .floor();
                  final last =
                      ((offset + constraints.remainingPaintExtent - halfTile) /
                              stride)
                          .floor();
                  _thumbnailReads.visible(
                    first * columns,
                    math.max(first, last + 1) * columns,
                  );
                  if (_photos.isNotEmpty) {
                    final index = (first * columns - cameraTiles).clamp(
                      0,
                      _photos.length - 1,
                    );
                    final date = _photos[index].date;
                    if (date?.month != _month.value?.month ||
                        date?.year != _month.value?.year) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && generation == _generation) {
                          _month.value = date;
                        }
                      });
                    }
                  }
                  _cameraVisibility(
                    _showCameraTile &&
                        offset + covered < tileWidth &&
                        constraints.remainingPaintExtent > 0,
                    generation,
                  );
                  return grid;
                },
              ),
            ),
          if (_photos.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: _loading
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _access == GalleryAccess.none
                                  ? s.attachmentPhotoAccessHint
                                  : s.attachmentNoPhotos,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.muted),
                            ),
                            if (_access == GalleryAccess.none ||
                                _access == GalleryAccess.partial)
                              TextButton(
                                onPressed: _busy ? null : _askForAccess,
                                child: Text(
                                  _access == GalleryAccess.partial
                                      ? s.attachmentMorePhotos
                                      : s.attachmentPhotoAccess,
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          if (_loading && _photos.isNotEmpty)
            const SliverToBoxAdapter(child: LinearProgressIndicator()),
        ],
      ),
    );
  }

  Widget _footer(AppPalette p, S s, List<String> selected) {
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.border)),
      ),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: selected.isEmpty
          ? Row(
              children: [
                // Use Android's picker on devices without the inline Gallery.
                if (_access == GalleryAccess.unsupported)
                  _source(
                    s.attachmentBrowsePhotos,
                    Icons.collections_outlined,
                    AttachFrom.media,
                  ),
                if (!_inline)
                  _source(
                    s.attachCamera,
                    Icons.photo_camera_outlined,
                    AttachFrom.camera,
                  ),
                _source(
                  s.attachFile,
                  Icons.insert_drive_file_outlined,
                  AttachFrom.files,
                ),
              ],
            )
          : SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : () => _pick(),
                icon: const Icon(Icons.attach_file, size: 18),
                label: Text('${s.chatAttachFiles} (${selected.length})'),
              ),
            ),
    );
  }

  Widget _source(String label, IconData icon, AttachFrom source) => Expanded(
    child: TextButton(
      onPressed: _busy ? null : () => _pick(source),
      style: TextButton.styleFrom(
        foregroundColor: AppTheme.of(context).text,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 21),
          const SizedBox(height: 2),
          Text(label, maxLines: 2, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
}

class _CameraTile extends StatelessWidget {
  final GalleryCamera camera;
  final VoidCallback? onTap;

  const _CameraTile({required this.camera, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final label = S.of(context).attachCamera;
    return Material(
      color: p.field,
      borderRadius: BorderRadius.circular(2),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ValueListenableBuilder(
          valueListenable: camera,
          builder: (context, preview, fallback) => preview == null
              ? fallback!
              : Semantics(
                  label: label,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      GalleryCameraPreview(preview),
                      const Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.all(7),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(6),
                              child: Icon(
                                Icons.photo_camera_outlined,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.photo_camera_outlined, color: p.text, size: 27),
                const SizedBox(height: 4),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [id]'s place among the [selected], from 1, or null when not picked.
int? _orderIn(List<String> selected, String id) {
  final at = selected.indexOf(id);
  return at < 0 ? null : at + 1;
}

/// A tap opens the media. The mark and long press select it for attachment.
///
/// Kept cheap, as a screenful of them is drawn every frame of a scroll: no
/// Material or ink of its own (the photo covers any ink), one clip, and it
/// listens to the [selection] itself so a pick rebuilds only the tiles
/// whose number it changes.
class _PhotoTile extends StatefulWidget {
  final GalleryPhoto photo;
  final _GalleryImage thumbnail;
  final Color placeholderColour;
  final ValueListenable<List<String>> selection;
  final ValueChanged<MediaOpening?>? onOpen;
  final VoidCallback? onPick;

  const _PhotoTile({
    super.key,
    required this.photo,
    required this.thumbnail,
    required this.placeholderColour,
    required this.selection,
    required this.onOpen,
    required this.onPick,
  });

  @override
  State<_PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<_PhotoTile> {
  late int? _order = _orderIn(widget.selection.value, widget.photo.id);

  @override
  void initState() {
    super.initState();
    widget.selection.addListener(_picked);
  }

  @override
  void didUpdateWidget(_PhotoTile old) {
    super.didUpdateWidget(old);
    if (old.thumbnail != widget.thumbnail) old.thumbnail.discardQueuedRead();
    if (old.selection != widget.selection) {
      old.selection.removeListener(_picked);
      widget.selection.addListener(_picked);
    }
    _order = _orderIn(widget.selection.value, widget.photo.id);
  }

  @override
  void dispose() {
    widget.selection.removeListener(_picked);
    widget.thumbnail.discardQueuedRead();
    super.dispose();
  }

  void _picked() {
    final order = _orderIn(widget.selection.value, widget.photo.id);
    if (order != _order) setState(() => _order = order);
  }

  static const _corners = BorderRadius.all(Radius.circular(2));

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final colors = Theme.of(context).colorScheme;
    final order = _order;
    return Semantics(
      label: widget.photo.name,
      selected: order != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpen == null
            ? null
            : () => widget.onOpen!(
                MediaOpening.fromThumbnail(context, widget.thumbnail),
              ),
        onLongPress: widget.onPick,
        child: ClipRRect(
          borderRadius: _corners,
          child: ColoredBox(
            color: p.field,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image(
                  image: widget.thumbnail,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.low,
                  excludeFromSemantics: true,
                  gaplessPlayback: true,
                  frameBuilder: (context, child, frame, synchronous) =>
                      frame != null || synchronous
                      ? child
                      : GalleryPlaceholder(widget.placeholderColour),
                  errorBuilder: (context, _, _) => GalleryPlaceholder(
                    widget.placeholderColour,
                    failed: true,
                  ),
                ),
                if (widget.photo.video)
                  PositionedDirectional(
                    bottom: 7,
                    start: 7,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.all(Radius.circular(4)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.play_arrow_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                            if (widget.photo.duration case final duration?)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  end: 3,
                                ),
                                child: Text(
                                  galleryVideoTime(duration),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (order != null)
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.16),
                        border: Border.all(color: colors.primary, width: 2),
                        borderRadius: _corners,
                      ),
                    ),
                  ),
                PositionedDirectional(
                  top: 0,
                  end: 0,
                  child: _PickMark(
                    order: order,
                    // Wider than the mark, toward the photo's middle, so a
                    // thumb finds it.
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 7, 7, 14),
                    onTap: widget.onPick,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The round mark in a photo's corner: empty, or the photo's place among
/// those picked. A tap on it picks the photo or lets it go.
class _PickMark extends StatelessWidget {
  final int? order;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  const _PickMark({
    required this.order,
    required this.padding,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final order = this.order;
    return Semantics(
      button: true,
      selected: order != null,
      label: S.of(context).select,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: Container(
            width: 25,
            height: 25,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: order == null
                  ? Colors.black.withValues(alpha: 0.42)
                  : colors.primary,
              border: Border.all(color: Colors.white, width: 1.5),
            ),
            child: order == null
                ? null
                : Text(
                    '$order',
                    style: TextStyle(
                      color: colors.onPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// A gallery photo at [side] pixels, read from the phone as it is shown:
/// whole for the viewer, or Android's own thumbnail of it for the grid.
@immutable
class _GalleryImage extends ImageProvider<_GalleryImage> {
  final String id;
  final int side;
  final GalleryThumbnailQueue<_GalleryImage, Uint8List?>? thumbnails;
  final int gridIndex;

  const _GalleryImage(
    this.id,
    this.side, {
    this.thumbnails,
    this.gridIndex = 0,
  });

  void discardQueuedRead() {
    if (thumbnails?.discard(this) == true) {
      // A returning tile can immediately queue a new read.
      PaintingBinding.instance.imageCache.evict(this);
    }
  }

  @override
  Future<_GalleryImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _GalleryImage key,
    ImageDecoderCallback decode,
  ) => _GalleryImageStream(_load(decode))
    // Let a later visit attempt to read an unavailable thumbnail again.
    ..addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final reads = thumbnails;
    final bytes = reads == null
        ? await Attachments.instance.imageOf(id, side)
        : await reads.read(this);
    // Gone, or access taken back, since the gallery was read.
    if (bytes == null) throw StateError('Media could not be read');
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is _GalleryImage &&
      other.id == id &&
      other.side == side &&
      other.thumbnails == thumbnails;

  @override
  int get hashCode => Object.hash(id, side, thumbnails);
}

class _GalleryImageStream extends MultiFrameImageStreamCompleter {
  _GalleryImageStream(Future<ui.Codec> codec) : super(codec: codec, scale: 1);

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (exception is GalleryThumbnailDiscarded || !hasListeners) return;
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }
}
