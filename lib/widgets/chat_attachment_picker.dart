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
import 'gallery_placeholder.dart';
import 'gallery_video.dart';
import 'islands.dart';
import 'photo_viewer.dart';
import 'popups.dart';

const chatGalleryGridKey = Key('chat-gallery-grid');
const _galleryTopSlop = 8.0;

Future<Picked?> showChatAttachmentPicker(BuildContext context) {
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
    builder: (_) => const _ChatAttachmentPicker(),
  );
}

class _ChatAttachmentPicker extends StatefulWidget {
  const _ChatAttachmentPicker();

  @override
  State<_ChatAttachmentPicker> createState() => _ChatAttachmentPickerState();
}

class _ChatAttachmentPickerState extends State<_ChatAttachmentPicker>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _attachments = Attachments.instance;
  final _photos = <GalleryPhoto>[];
  final _listedIds = <String>{};
  late final AnimationController _extent;
  late final _GalleryScrollController _scroll;
  final _canGoBack = ValueNotifier(false);
  // In the order picked, which is the order they are sent in. Only a
  // notifier, never this state: a pick rebuilds the tiles whose number
  // changed and the footer, not the grid.
  final _selection = ValueNotifier<List<String>>(const []);
  // Kept in the image cache while the sheet is open, so a photo scrolled
  // back to is drawn at once rather than read from the phone again.
  final _thumbnails = <_GalleryImage>{};
  final _thumbnailReads = _ThumbnailReads();
  final _camera = GalleryCamera();
  bool _cameraInView = false;
  bool _viewing = false;
  GalleryAccess? _access;
  bool _loading = false;
  bool _busy = false;
  bool _more = true;
  bool _closing = false;
  double _maximum = 0;
  double _minimum = 0;
  double _safeTop = 0;
  double _peak = 0;
  double _lowest = 0;
  bool _pulled = false;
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
    _scroll = _GalleryScrollController(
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

  bool get _showCameraTile =>
      _access != null && _access != GalleryAccess.unsupported;

  void _cameraVisibility(bool visible, int generation) {
    if (generation != _generation || visible == _cameraInView) return;
    _cameraInView = visible;
    // Permission and texture changes must happen after the grid's layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) unawaited(_updateCamera());
    });
  }

  Future<void> _refresh() {
    setState(() {
      _generation++;
      _cameraInView = false;
      _offset = 0;
      _more = true;
      _loading = false;
      _photos.clear();
      _listedIds.clear();
      if (_access != GalleryAccess.full) _selection.value = const [];
      _access = null;
    });
    unawaited(_updateCamera());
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
        photo,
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

  double _topInset(double extra) {
    final expanded = _maximum > 0 ? (extra / _maximum).clamp(0, 1) : 0.0;
    return math.max(_safeTop - (_maximum - extra), _safeTop * expanded);
  }

  double _contentRise(double extra) => extra - _topInset(extra);

  double _openingTravel() => _contentRise(_maximum) - _contentRise(_extra);

  void _beginPull() {
    _extent.stop();
    _pulled = false;
  }

  void _pullDown(double delta, {required bool dismissible}) {
    if (_closing) return;
    _extent.stop();
    final before = _extra;
    if (!_pulled) {
      _peak = _lowest = before;
      _pulled = true;
    }
    final next = math.max(dismissible ? _minimum : 0.0, before - delta);
    if (next != before) _extent.value = next;
    _lowest = math.min(_lowest, next);
  }

  double _scrollUp(double delta) {
    if (_closing) return 0;
    if (_extra >= _maximum) return delta;
    // Keep the first row with the sheet. Account for the growing top inset
    // so the photos move by the finger's travel all the way to full height.
    final rise = _contentRise(_extra) - delta;
    final fullRise = _maximum - _safeTop;
    final next = rise >= fullRise
        ? _maximum
        : rise <= 0
        ? rise
        : rise * _maximum / fullRise;
    _extent.value = next;
    if (next >= _peak) _pulled = false;
    return next == _maximum ? fullRise - rise : 0;
  }

  bool _endPull(
    double velocity, {
    bool cancelled = false,
    bool dismissible = false,
  }) {
    if (_closing) return true;
    if (!_pulled) return false;
    _pulled = false;
    final pull = _peak - _extra;
    final turnedUp = velocity > 0 || (velocity >= 0 && _extra - _lowest >= 12);
    if (!cancelled && !turnedUp && !_busy) {
      if (!dismissible) return false;
      if (pull >= 64 || (pull >= 24 && velocity < -650)) {
        _dismiss();
        return true;
      }
    }
    _settle(_peak.clamp(_minimum, _maximum));
    return true;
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
      duration: Duration(
        milliseconds: (220 + distance * 0.45).round().clamp(220, 320),
      ),
      curve: Curves.easeOutCubic,
    );
  }

  void _updateBack() {
    final position = _scroll.hasClients ? _scroll.position : null;
    final scrolled =
        position != null &&
        position.hasContentDimensions &&
        position.pixels > position.minScrollExtent + _galleryTopSlop;
    _canGoBack.value = _extra > _galleryTopSlop || scrolled;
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
    final short = MediaQuery.sizeOf(context).height < 500;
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
          final initial = bounds.maxHeight * (short ? 0.89 : 0.64);
          final gridWidth = math.max(
            0.0,
            bounds.maxWidth - MediaQuery.paddingOf(context).horizontal,
          );
          _maximum = bounds.maxHeight - initial;
          _minimum = -initial * 0.5;
          _safeTop = safeTop;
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
                final inset = _topInset(_extra);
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
                        child: _gallery(p, s, fill, gridWidth),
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
              ValueListenableBuilder(
                valueListenable: _canGoBack,
                builder: (context, visible, child) => AnimatedSize(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 230),
                  alignment: AlignmentDirectional.centerStart,
                  child: visible && !_busy ? child! : const SizedBox.shrink(),
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Material(
                    color: Island.colourOver(context, fill),
                    shape: CircleBorder(side: BorderSide(color: p.border)),
                    child: IconButton(
                      onPressed: _backToCompact,
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      icon: Icon(
                        Icons.arrow_back_rounded,
                        color: p.text,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),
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

  Widget _gallery(AppPalette p, S s, Color fill, double width) {
    const inset = 8.0;
    const spacing = 4.0;
    final gridWidth = math.max(0.0, width - 2 * inset);
    final columns = math.max(1, (gridWidth / (145 + spacing)).ceil());
    final tileWidth = (gridWidth - (columns - 1) * spacing) / columns;
    final stride = tileWidth + spacing;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final pixels = (tileWidth * dpr).ceil().clamp(1, 384);
    final generation = _generation;
    final placeholderColour = GalleryPlaceholder.colourOver(context, fill);
    final grid = SliverGrid.builder(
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
            camera: _camera,
            onTap: _busy ? null : () => _pick(AttachFrom.camera),
          );
        }
        final photo = _photos[index - 1];
        final thumbnail = _GalleryImage(
          photo,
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
        physics: const _GalleryScrollPhysics(),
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
          if (_showCameraTile)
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
                  _cameraVisibility(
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
                if (!_showCameraTile)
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

typedef _FinishGalleryDrag = bool Function(double velocity, {bool cancelled});

class _GalleryScrollController extends ScrollController {
  final VoidCallback beginPull;
  final VoidCallback stopHeight;
  final void Function(double, {required bool dismissible}) pullDown;
  final double Function(double) scrollUp;
  final double Function() openingTravel;
  final bool Function(double, {bool cancelled, bool dismissible}) endPull;
  final double Function() beginReturn;
  final ValueChanged<double> setReturnHeight;
  final bool Function() reduceMotion;

  _GalleryScrollController({
    required this.beginPull,
    required this.stopHeight,
    required this.pullDown,
    required this.scrollUp,
    required this.openingTravel,
    required this.endPull,
    required this.beginReturn,
    required this.setReturnHeight,
    required this.reduceMotion,
  });

  Drag? dragHandle(DragStartDetails details, VoidCallback didCancel) =>
      hasClients ? position.drag(details, didCancel) : null;

  void returnToCompact() {
    if (hasClients) (position as _GalleryScrollPosition).returnToCompact();
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _GalleryScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    controller: this,
  );
}

class _GalleryScrollPosition extends ScrollPositionWithSingleContext {
  static const _returnLimit = Duration(milliseconds: 520);

  final _GalleryScrollController controller;
  bool _startedAtTop = false;
  bool _returnOnRelease = false;
  double? _returnHeight;
  double? _openingSample;

  _GalleryScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required this.controller,
  });

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    controller.stopHeight();
    return super.hold(holdCancelCallback);
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    _startedAtTop = pixels - minScrollExtent <= _galleryTopSlop;
    _returnOnRelease = false;
    controller.beginPull();
    return _GalleryDrag(super.drag(details, dragCancelCallback), (
      velocity, {
      cancelled = false,
    }) {
      final consumed = controller.endPull(
        velocity,
        cancelled: cancelled,
        dismissible: _startedAtTop,
      );
      _returnOnRelease =
          !consumed && !cancelled && !_startedAtTop && velocity <= 0;
      return consumed;
    });
  }

  void returnToCompact() {
    final top = minScrollExtent;
    final height = controller.beginReturn();
    if (pixels - top > viewportDimension * 2 && !controller.reduceMotion()) {
      jumpTo(top + viewportDimension);
    }
    _glideToCompact(height);
  }

  void _glideToCompact(double height, {double velocity = 0}) {
    final top = minScrollExtent;
    final distance = pixels - top + height;
    if (controller.reduceMotion() || distance <= 0.5) {
      jumpTo(top);
      controller.setReturnHeight(0);
      return;
    }
    final Duration duration;
    final Curve curve;
    if (velocity < 0) {
      // Match the release speed and reach compact at rest. Shorten faster
      // returns so the cubic never overshoots, and cap slow flings too.
      final speed = -velocity;
      duration = Duration(
        microseconds: math.min(
          _returnLimit.inMicroseconds,
          (3 * distance / speed * Duration.microsecondsPerSecond).floor(),
        ),
      );
      final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
      curve = _GalleryFlingCurve(speed * seconds / distance);
    } else {
      duration = Duration(
        milliseconds: math.min(
          _returnLimit.inMilliseconds,
          (220 + distance * 0.4).round(),
        ),
      );
      curve = Curves.easeOutCubic;
    }
    beginActivity(
      DrivenScrollActivity(
        this,
        from: pixels,
        to: top - height,
        duration: duration,
        curve: curve,
        vsync: context.vsync,
      ),
    );
    _returnHeight = height;
  }

  @override
  void beginActivity(ScrollActivity? newActivity) {
    _returnHeight = null;
    _openingSample = null;
    super.beginActivity(newActivity);
  }

  bool _flingOpen(double velocity) {
    final travel = controller.openingTravel();
    if (travel <= 0) return false;
    if (controller.reduceMotion()) {
      super.goBallistic(0);
      return true;
    }

    // The available scroll includes room to expand even when the gallery
    // has too few photos to scroll on their own.
    final metrics = copyWith(
      maxScrollExtent: math.max(maxScrollExtent, pixels + travel),
    );
    final natural = physics.createBallisticSimulation(metrics, velocity);
    if (natural == null) return false;
    final simulation = switch (natural) {
      ClampingScrollSimulation() => _limitOpeningFling(natural, travel),
      _ => natural,
    };
    beginActivity(
      DrivenScrollActivity.simulation(this, simulation, vsync: context.vsync),
    );
    _openingSample = pixels;
    return true;
  }

  Simulation _limitOpeningFling(ClampingScrollSimulation fling, double travel) {
    // Let a fast opening flick carry into one full screen of photos.
    // Scale distance and time together to keep its speed at release.
    final limit = travel + (viewportDimension + travel);
    final distance = fling.x(double.infinity) - fling.position;
    return distance > limit
        ? _ShorterGalleryFling(fling, limit / distance)
        : fling;
  }

  @override
  void goBallistic(double velocity) {
    if (_returnHeight != null || _openingSample != null) {
      goIdle();
      return;
    }
    if (!_returnOnRelease) {
      if (velocity > 0 &&
          activity is DragScrollActivity &&
          _flingOpen(velocity)) {
        return;
      }
      super.goBallistic(velocity);
      return;
    }
    _returnOnRelease = false;

    final top = minScrollExtent;
    final natural = physics.createBallisticSimulation(this, velocity);
    final destination = natural?.x(10) ?? pixels;
    if (pixels > top && destination > top) {
      super.goBallistic(velocity);
      return;
    }

    final height = controller.beginReturn();
    if (controller.reduceMotion() || velocity >= 0) {
      _glideToCompact(height);
      return;
    }
    if (height == 0) {
      super.goBallistic(velocity);
      return;
    }

    _glideToCompact(height, velocity: velocity);
  }

  @override
  double setPixels(double newPixels) {
    final opening = _openingSample;
    if (opening != null) {
      _openingSample = newPixels;
      final delta = opening - newPixels;
      final remainder = delta < 0 ? controller.scrollUp(delta) : delta;
      return remainder == 0 ? 0 : super.setPixels(pixels - remainder);
    }
    final height = _returnHeight;
    if (height == null) return super.setPixels(newPixels);
    final top = minScrollExtent;
    if (newPixels >= top) return super.setPixels(newPixels);
    // The part of the scroll past the first row moves the sheet itself.
    // The grid's real offset stays at its bound, without overscroll.
    final overscroll = super.setPixels(top);
    final remaining = height + newPixels - top;
    controller.setReturnHeight(math.max(0, remaining));
    return overscroll + math.min(0, remaining);
  }

  @override
  void applyUserOffset(double delta) {
    if (delta < 0) {
      final remainder = controller.scrollUp(delta);
      if (remainder < 0) super.applyUserOffset(remainder);
      return;
    }

    final toTop = math.max(0.0, pixels - minScrollExtent);
    if (toTop > 0) super.applyUserOffset(math.min(toTop, delta));
    // A return through the photos can fold the sheet down to compact.
    // Only a gesture that began at the top can pull below that height.
    if (delta > toTop) {
      controller.pullDown(delta - toTop, dismissible: _startedAtTop);
    }
  }
}

class _GalleryFlingCurve extends Curve {
  final double initialSlope;

  const _GalleryFlingCurve(this.initialSlope);

  @override
  double transformInternal(double t) {
    final rest = 1 - t;
    // Smoothstep with the starting slope set by the release velocity.
    return t * t * (3 - 2 * t) + initialSlope * t * rest * rest;
  }
}

class _ShorterGalleryFling extends Simulation {
  final ClampingScrollSimulation fling;
  final double scale;

  _ShorterGalleryFling(this.fling, this.scale);

  @override
  double x(double time) =>
      fling.position + (fling.x(time / scale) - fling.position) * scale;

  @override
  double dx(double time) => fling.dx(time / scale);

  @override
  bool isDone(double time) => fling.isDone(time / scale);
}

class _GalleryDrag extends Drag {
  final Drag scroll;
  final _FinishGalleryDrag finish;

  _GalleryDrag(this.scroll, this.finish);

  @override
  void update(DragUpdateDetails details) => scroll.update(details);

  @override
  void end(DragEndDetails details) {
    if (finish(-details.primaryVelocity!)) {
      scroll.cancel();
    } else {
      scroll.end(details);
    }
  }

  @override
  void cancel() {
    finish(0, cancelled: true);
    scroll.cancel();
  }
}

/// Defer new thumbnails during fast flings on high-DPI phones. The grid
/// warms nearby rows below this speed, with visible tiles read first.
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
  final GalleryCamera camera;
  final VoidCallback? onTap;

  const _CameraTile({required this.camera, required this.onTap});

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
  final GalleryPhoto photo;
  final int side;
  final _ThumbnailReads? thumbnails;
  final int gridIndex;

  const _GalleryImage(
    this.photo,
    this.side, {
    this.thumbnails,
    this.gridIndex = 0,
  });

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
  int _firstVisible = 0;
  int _pastVisible = 0;
  bool _scheduled = false;

  void visible(int first, int past) {
    _firstVisible = first;
    _pastVisible = past;
  }

  Future<Uint8List?> read(_GalleryImage image) {
    final result = _waiting.putIfAbsent(image, Completer<Uint8List?>.new);
    if (!_scheduled) {
      _scheduled = true;
      // Start after layout has reported the visible range and queued its tiles.
      scheduleMicrotask(() {
        _scheduled = false;
        _next();
      });
    }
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
      final image = _waiting.keys.reduce(
        (a, b) => _distance(a.gridIndex) <= _distance(b.gridIndex) ? a : b,
      );
      final result = _waiting.remove(image)!;
      _reading++;
      result.complete(
        Attachments.instance.thumbnailOf(image.photo, image.side).whenComplete(
          () {
            // Spread bursts of ready thumbnails across frames so a change
            // of direction cannot hand a whole viewport to the decoder.
            final binding = WidgetsBinding.instance;
            binding.scheduleFrameCallback((_) {
              binding.addPostFrameCallback((_) {
                _reading--;
                _next();
              });
            });
          },
        ),
      );
    }
  }

  int _distance(int index) {
    if (index < _firstVisible) return _firstVisible - index;
    if (index >= _pastVisible) return index - _pastVisible + 1;
    return 0;
  }
}
