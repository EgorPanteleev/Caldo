import 'dart:collection';
import 'dart:math' show max;

/// A terminal's output put in order from the two ways it comes: rows of
/// `chat_out`, the record, a few times a second and heard through Postgres
/// changes a quarter of a second or so late; and pieces broadcast as the
/// worker reads them, heard within milliseconds. A piece says where in
/// the worker's run of output it starts and where its row does, so
/// whichever brings a stretch first draws it and the other is passed over.
class TermOrder {
  final void Function(String data) onData;

  TermOrder(this.onData);

  /// The last row taken.
  int last = -1;

  /// The worker's run the places below count in: a worker started again
  /// counts from nothing.
  Object? _life;

  /// Where rows not yet taken start in the run, as pieces and rows tell.
  final _starts = <int, int>{};

  /// How far into the run is drawn; null until a piece has placed it.
  int? _drawn;

  /// Pieces not drawn yet, by where they start.
  final _held = SplayTreeMap<int, String>();

  /// A row, in order. The first may be a snapshot, which draws the screen
  /// from nothing ([snapsToo]); one after it is a picture of what is drawn
  /// already.
  void row(int seq, String data, {bool snap = false, bool snapsToo = false}) {
    if (seq <= last) return;
    final start = seq == last + 1 ? _starts[seq] : null;
    last = seq;
    _starts.removeWhere((s, _) => s <= seq);
    if (snap) {
      // A worker taken up again snaps first, counting afresh.
      _forget();
      if (snapsToo) onData(data);
      return;
    }
    final drawn = _drawn;
    if (start == null || drawn == null) {
      onData(data);
    } else if (start + data.length > drawn) {
      onData(data.substring(max(0, drawn - start)));
    }
    if (start == null) {
      _drawn = null;
    } else {
      _drawn = max(drawn ?? 0, start + data.length);
      _starts[seq + 1] = start + data.length;
    }
    _drain();
  }

  /// A broadcast piece: `life`, `seq` and `start` of its row, `at` where
  /// it starts itself, and its `data`.
  void piece(Map<String, dynamic> p) {
    final seq = p['seq'], start = p['start'], at = p['at'], data = p['data'];
    if (seq is! int || start is! int || at is! int || data is! String) return;
    if (p['life'] != _life) {
      _forget();
      _life = p['life'];
    }
    if (seq > last) _starts[seq] ??= start;
    if (data.isNotEmpty) {
      _held.update(
        at,
        (had) => had.length >= data.length ? had : data,
        ifAbsent: () => data,
      );
    }
    _drain();
  }

  /// Draws the held pieces that carry on from what is drawn. Until a piece
  /// has said where the next row starts, there is nothing to carry on from.
  void _drain() {
    final placed = _drawn ??= _starts[last + 1];
    if (placed == null) {
      while (_held.length > 500) {
        _held.remove(_held.firstKey());
      }
      return;
    }
    var drawn = placed;
    while (_held.isNotEmpty && _held.firstKey()! <= drawn) {
      final at = _held.firstKey()!;
      final data = _held.remove(at)!;
      if (at + data.length > drawn) {
        onData(data.substring(drawn - at));
        drawn = at + data.length;
      }
    }
    _drawn = drawn;
  }

  void _forget() {
    _drawn = null;
    _starts.clear();
    _held.clear();
  }
}
