import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/attachments.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'photo_viewer.dart';
import 'popups.dart';
import 'surface_box.dart';

Future<Picked?> showChatAttachmentPicker(BuildContext context) {
  return showDimmedSheet<Picked>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    dimEffects: false,
    builder: (_) => const _ChatAttachmentPicker(),
  );
}

class _ChatAttachmentPicker extends StatefulWidget {
  const _ChatAttachmentPicker();

  @override
  State<_ChatAttachmentPicker> createState() => _ChatAttachmentPickerState();
}

class _ChatAttachmentPickerState extends State<_ChatAttachmentPicker>
    with WidgetsBindingObserver {
  final _attachments = Attachments.instance;
  final _photos = <GalleryPhoto>[];
  final _listedIds = <String>{};
  final _sheet = DraggableScrollableController();
  // In the order picked, which is the order they are sent in. Only a
  // notifier, never this state: a pick rebuilds the tiles whose number
  // changed and the footer, not the grid.
  final _selection = ValueNotifier<List<String>>(const []);
  // Kept in the image cache while the sheet is open, so a photo scrolled
  // back to is drawn at once rather than read from the phone again.
  final _thumbnails = <_GalleryImage>{};
  final _thumbnailReads = _ThumbnailReads();
  GalleryAccess? _access;
  bool _loading = false;
  bool _busy = false;
  bool _more = true;
  bool _closing = false;
  int? _dragPointer;
  double _highestExtent = 0;
  VelocityTracker? _dragVelocity;
  PointerDownEvent? _handleStart;
  // The library may change while a page is in flight, for example when the
  // app resumes after Android changes which photos it can see.
  int _offset = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPage();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sheet.dispose();
    _selection.dispose();
    for (final thumbnail in _thumbnails) {
      thumbnail.evict();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) _refresh();
  }

  Future<void> _refresh() {
    setState(() {
      _generation++;
      _offset = 0;
      _more = true;
      _loading = false;
      _photos.clear();
      _listedIds.clear();
      if (_access != GalleryAccess.full) _selection.value = const [];
      _access = null;
    });
    return _loadPage();
  }

  Future<void> _loadPage() async {
    if (_loading || !_more) return;
    setState(() => _loading = true);
    final generation = _generation;
    final page = await _attachments.galleryPage(_offset);
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _more = page?.more ?? false;
      if (page == null) {
        if (_offset == 0) _selection.value = const [];
        return;
      }
      _access = page.access;
      if (_offset == 0 && page.access != GalleryAccess.full) {
        _selection.value = const [];
      }
      _photos.addAll(page.photos.where((photo) => _listedIds.add(photo.id)));
      _offset += page.photos.length;
    });
  }

  Future<void> _askForAccess() async {
    setState(() => _busy = true);
    await _attachments.requestGalleryAccess();
    if (!mounted) return;
    await _refresh();
    if (mounted) setState(() => _busy = false);
  }

  List<String> get _selected => _selection.value;

  void _toggle(String id) {
    _selection.value = _selected.contains(id)
        ? [..._selected.where((picked) => picked != id)]
        : [..._selected, id];
  }

  /// Opens [photo] whole, with its mark in the head to pick it from there.
  Future<void> _view(GalleryPhoto photo, ImageProvider thumbnail) async {
    final screen = MediaQuery.sizeOf(context).longestSide;
    final image = _GalleryImage(
      photo,
      (screen * MediaQuery.devicePixelRatioOf(context)).round(),
    );
    await showPhotoViewer(
      context,
      image: () => image,
      preview: thumbnail,
      previewSide: 145,
      name: photo.name,
      action: ValueListenableBuilder(
        valueListenable: _selection,
        builder: (context, selected, _) => _PickMark(
          order: _orderIn(selected, photo.id),
          padding: const EdgeInsets.all(12),
          onTap: () => _toggle(photo.id),
        ),
      ),
    );
    // A whole photo is many thumbnails' worth of the image cache.
    image.evict();
  }

  Future<void> _pick([AttachFrom? source]) async {
    setState(() => _busy = true);
    final external = source == null
        ? Picked.none
        : await _attachments.pick(source);
    if (!mounted) return;
    if (source != null &&
        external.attached.isEmpty &&
        external.tooBig.isEmpty &&
        external.unreadable == 0) {
      await _refresh();
      if (mounted) setState(() => _busy = false);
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

  bool _atExtent(DraggableScrollableNotification notice) {
    if (notice.extent == notice.minExtent) _dismiss();
    if (_dragPointer != null) {
      _highestExtent = math.max(_highestExtent, notice.extent);
      if (_pullDistance >= 64) _dismiss();
    }
    return false;
  }

  // Count movement of the sheet after the grid hands off the drag at its top.
  double get _pullDistance => _sheet.sizeToPixels(_highestExtent - _sheet.size);

  void _startPull(PointerDownEvent event) {
    if (_dragPointer != null || _busy || !_sheet.isAttached) return;
    _dragPointer = event.pointer;
    _highestExtent = _sheet.size;
    _dragVelocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _movePull(PointerMoveEvent event) {
    if (event.pointer == _dragPointer) {
      _dragVelocity!.addPosition(event.timeStamp, event.position);
    }
  }

  void _endPull(PointerEvent event) {
    if (event.pointer != _dragPointer) return;
    if (event is PointerUpEvent && _sheet.isAttached && _pullDistance >= 24) {
      final tracker = _dragVelocity!
        ..addPosition(event.timeStamp, event.position);
      final velocity = tracker.getVelocity().pixelsPerSecond;
      if (velocity.dy > 650 && velocity.dy > velocity.dx.abs()) _dismiss();
    }
    _dragPointer = null;
    _dragVelocity = null;
  }

  void _pullHandle(PointerMoveEvent event) {
    final start = _handleStart;
    if (start == null || start.pointer != event.pointer) return;
    final drag = event.position - start.position;
    if (drag.dy >= 64 && drag.dy > drag.dx.abs()) _dismiss();
  }

  void _dismiss() {
    if (_busy || _closing) return;
    _closing = true;
    // Extent notifications can arrive during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_busy && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      } else {
        _closing = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    final short = MediaQuery.sizeOf(context).height < 500;
    final popup = SurfaceBox.drawnOf(
      context,
      Surface.popups,
      colour: p.panel,
      effects: const [],
    );
    // A flat fill preserves the popup's colours without copying the
    // backdrop on every frame of the grid.
    final base = Color.alphaBlend(
      popup.colour,
      SurfaceBox.groundColourOf(context),
    );
    final fill =
        Effects.fillOf([
          for (final effect in popup.effects)
            if (effect.kind == EffectKind.color ||
                effect.kind == EffectKind.luminosity)
              effect,
        ], base) ??
        base;
    return PopScope(
      canPop: !_busy,
      child: Listener(
        onPointerDown: _startPull,
        onPointerMove: _movePull,
        onPointerUp: _endPull,
        onPointerCancel: _endPull,
        child: NotificationListener<DraggableScrollableNotification>(
          onNotification: _atExtent,
          child: LayoutBuilder(
            builder: (context, bounds) => DraggableScrollableSheet(
              controller: _sheet,
              expand: false,
              minChildSize: short ? 0.70 : 0.42,
              initialChildSize: short ? 0.89 : 0.64,
              maxChildSize: 0.94,
              shouldCloseOnMinExtent: false,
              snap: true,
              snapSizes: [short ? 0.89 : 0.64],
              builder: (context, scroll) => Material(
                color: fill,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: p.border),
                  borderRadius: _corners,
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      Expanded(
                        child: _gallery(scroll, p, s, fill, bounds.maxWidth),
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
            ),
          ),
        ),
      ),
    );
  }

  static const _corners = BorderRadius.vertical(top: Radius.circular(24));

  Widget _header(AppPalette p, S s, Color fill) => ColoredBox(
    color: fill,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Container(
            width: 32,
            height: 3,
            decoration: BoxDecoration(
              color: p.faint,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s.attachmentGallery,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close, color: p.muted, size: 20),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _gallery(
    ScrollController scroll,
    AppPalette p,
    S s,
    Color fill,
    double width,
  ) {
    const inset = 8.0;
    const spacing = 4.0;
    final gridWidth = math.max(0.0, width - 2 * inset);
    final columns = math.max(1, (gridWidth / (145 + spacing)).ceil());
    final tileWidth = (gridWidth - (columns - 1) * spacing) / columns;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final pixels = (tileWidth * dpr).ceil().clamp(1, 384);
    return NotificationListener<ScrollNotification>(
      onNotification: (notice) {
        if (!_busy && notice.metrics.extentAfter < 360 && _photos.isNotEmpty) {
          _loadPage();
        }
        return false;
      },
      child: CustomScrollView(
        controller: scroll,
        cacheExtent: 145,
        physics: const _GalleryScrollPhysics(),
        slivers: [
          PinnedHeaderSliver(
            child: Listener(
              onPointerDown: (event) => _handleStart = event,
              onPointerMove: _pullHandle,
              onPointerUp: (_) => _handleStart = null,
              onPointerCancel: (_) => _handleStart = null,
              child: RepaintBoundary(child: _header(p, s, fill)),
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
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: inset),
              sliver: SliverGrid.builder(
                addAutomaticKeepAlives: false,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                ),
                itemCount: _photos.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return _CameraTile(
                      onTap: _busy ? null : () => _pick(AttachFrom.camera),
                    );
                  }
                  final photo = _photos[index - 1];
                  final thumbnail = _GalleryImage(
                    photo,
                    pixels,
                    thumbnails: _thumbnailReads,
                  );
                  _thumbnails.add(thumbnail);
                  return _PhotoTile(
                    key: ValueKey((_generation, photo.id)),
                    photo: photo,
                    thumbnail: thumbnail,
                    selection: _selection,
                    onOpen: _busy ? null : () => _view(photo, thumbnail),
                    onPick: _busy ? null : () => _toggle(photo.id),
                  );
                },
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
                // The gallery above is the one way to photos; Android's
                // own picker only where it can't read them (before 10).
                if (_access == GalleryAccess.unsupported)
                  _source(
                    s.attachmentBrowsePhotos,
                    Icons.collections_outlined,
                    AttachFrom.photos,
                  ),
                if (_photos.isEmpty)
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

/// Keep the built-in image deferral active through fast flings on high-DPI
/// phones, where the default physical-pixel threshold lets more decodes in.
class _GalleryScrollPhysics extends AlwaysScrollableScrollPhysics {
  const _GalleryScrollPhysics({super.parent});

  @override
  _GalleryScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _GalleryScrollPhysics(parent: buildParent(ancestor));

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) => velocity.abs() > 900;
}

class _CameraTile extends StatelessWidget {
  final VoidCallback? onTap;

  const _CameraTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final label = S.of(context).attachCamera;
    return Material(
      color: p.field,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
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
    );
  }
}

/// [id]'s place among the [selected], from 1, or null when not picked.
int? _orderIn(List<String> selected, String id) {
  final at = selected.indexOf(id);
  return at < 0 ? null : at + 1;
}

/// A photo in the gallery: a tap opens it, its mark or a long press picks it.
///
/// Kept cheap, as a screenful of them is drawn every frame of a scroll: no
/// Material or ink of its own (the photo covers any ink), one clip, and it
/// listens to the [selection] itself so a pick rebuilds only the tiles
/// whose number it changes.
class _PhotoTile extends StatefulWidget {
  final GalleryPhoto photo;
  final _GalleryImage thumbnail;
  final ValueListenable<List<String>> selection;
  final VoidCallback? onOpen;
  final VoidCallback? onPick;

  const _PhotoTile({
    super.key,
    required this.photo,
    required this.thumbnail,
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

  static const _corners = BorderRadius.all(Radius.circular(8));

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
        onTap: widget.onOpen,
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
                      frame != null || synchronous ? child : _placeholder(p),
                  errorBuilder: (context, _, _) =>
                      _placeholder(p, failed: true),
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

  Widget _placeholder(AppPalette p, {bool failed = false}) => ColoredBox(
    color: p.tabSelection,
    child: Center(
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(color: p.field, shape: BoxShape.circle),
        child: Icon(
          failed ? Icons.broken_image_outlined : Icons.image_outlined,
          color: p.muted,
          size: 21,
          semanticLabel: failed ? S.of(context).attachmentReadFailed : null,
        ),
      ),
    ),
  );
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
  final GalleryPhoto photo;
  final int side;
  final _ThumbnailReads? thumbnails;

  const _GalleryImage(this.photo, this.side, {this.thumbnails});

  void discardQueuedRead() => thumbnails?.discard(this);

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
        ? await Attachments.instance.imageOf(photo, side)
        : await reads.read(this);
    // Gone, or access taken back, since the gallery was read.
    if (bytes == null) throw StateError('${photo.name} could not be read');
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is _GalleryImage &&
      other.photo.id == photo.id &&
      other.side == side &&
      other.thumbnails == thumbnails;

  @override
  int get hashCode => Object.hash(photo.id, side, thumbnails);
}

final _discardedThumbnail = Object();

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
    if (identical(exception, _discardedThumbnail) || !hasListeners) return;
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }
}

/// Keep Android's two readers busy without queuing work for rows already
/// scrolled away. An in-flight thumbnail can still fill Flutter's cache.
class _ThumbnailReads {
  final _waiting = <_GalleryImage, Completer<Uint8List?>>{};
  int _reading = 0;

  Future<Uint8List?> read(_GalleryImage image) {
    final result = _waiting.putIfAbsent(image, Completer<Uint8List?>.new);
    _next();
    return result.future;
  }

  void discard(_GalleryImage image) {
    final queued = _waiting.remove(image);
    if (queued == null) return;
    // A tile that comes back before the cancellation settles can resolve again.
    PaintingBinding.instance.imageCache.evict(image);
    queued.completeError(_discardedThumbnail);
  }

  void _next() {
    while (_reading < 2 && _waiting.isNotEmpty) {
      final image = _waiting.keys.first;
      final result = _waiting.remove(image)!;
      _reading++;
      result.complete(
        Attachments.instance.thumbnailOf(image.photo, image.side).whenComplete(
          () {
            _reading--;
            _next();
          },
        ),
      );
    }
  }
}
