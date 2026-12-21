import 'dart:async';

/// The tile left the viewport cache before its read began.
class GalleryThumbnailDiscarded implements Exception {
  const GalleryThumbnailDiscarded();
}

/// Prioritizes visible tiles and lets in-flight reads finish. The host chooses
/// when a freed slot can start a new read so decoding can follow layout.
class GalleryThumbnailQueue<Tile, Bytes> {
  GalleryThumbnailQueue({
    required this.indexOf,
    required this.load,
    required this.afterLayout,
  });

  final int Function(Tile image) indexOf;
  final Future<Bytes> Function(Tile image) load;
  final void Function(void Function() retry) afterLayout;

  final _waiting = <Tile, Completer<Bytes>>{};
  int _reading = 0;
  int _firstVisible = 0;
  int _pastVisible = 0;
  bool _scheduled = false;

  void visible(int first, int past) {
    _firstVisible = first;
    _pastVisible = past;
  }

  Future<Bytes> read(Tile image) {
    final result = _waiting.putIfAbsent(image, Completer<Bytes>.new);
    if (!_scheduled) {
      _scheduled = true;
      // The visible range and nearby tiles are reported together during layout.
      scheduleMicrotask(() {
        _scheduled = false;
        _next();
      });
    }
    return result.future;
  }

  bool discard(Tile image) {
    final queued = _waiting.remove(image);
    if (queued == null) return false;
    queued.completeError(const GalleryThumbnailDiscarded());
    return true;
  }

  void _next() {
    while (_reading < 2 && _waiting.isNotEmpty) {
      final image = _waiting.keys.reduce(
        (a, b) => _distance(indexOf(a)) <= _distance(indexOf(b)) ? a : b,
      );
      final result = _waiting.remove(image)!;
      _reading++;
      result.complete(
        Future<Bytes>.sync(() => load(image)).whenComplete(() {
          afterLayout(() {
            _reading--;
            _next();
          });
        }),
      );
    }
  }

  int _distance(int index) {
    if (index < _firstVisible) return _firstVisible - index;
    if (index >= _pastVisible) return index - _pastVisible + 1;
    return 0;
  }
}
