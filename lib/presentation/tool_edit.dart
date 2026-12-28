import 'dart:convert';

class LineChanges {
  final int added;
  final int removed;

  const LineChanges(this.added, this.removed);

  factory LineChanges.total(Iterable<ToolEdit> edits) =>
      edits.fold(const LineChanges(0, 0), (sum, edit) => sum + edit.changes);

  bool get empty => added == 0 && removed == 0;

  LineChanges operator +(LineChanges other) =>
      LineChanges(added + other.added, removed + other.removed);
}

typedef PatchLine = ({int? number, String sign, String text});

/// A tool may edit several files. The worker counts before clipping, so
/// folding the run never needs to lay out or parse the new previews.
class ToolEdit {
  final String path;
  final LineChanges changes;
  final String patch;

  const ToolEdit._(this.path, this.changes, this.patch);

  static List<ToolEdit> of(Map body) {
    if (body['done'] != true ||
        body['failed'] == true ||
        (body['name'] != 'Edit' && body['name'] != 'Write')) {
      return const [];
    }
    if (body['edits'] case final List files when files.isNotEmpty) {
      final edits = <ToolEdit>[];
      for (final file in files) {
        if (file case {
          'path': String path,
          'patch': String patch,
          'added': int added,
          'removed': int removed,
        } when added >= 0 && removed >= 0) {
          edits.add(ToolEdit._(path, LineChanges(added, removed), patch));
        } else {
          return const [];
        }
      }
      return edits;
    }
    if (body['name'] != 'Edit' || body['detail'] is! String) return const [];
    final patch = body['detail'] as String;
    final path = '${body['line'] ?? ''}';
    // Older workers joined files without boundaries. Keep the original
    // display where we cannot associate the lines with a file.
    if (path.contains(', ')) return const [];
    final lines = _lines(patch).toList();
    if (lines.isEmpty) return const [];
    final counts = patch.endsWith('\n…')
        ? const LineChanges(0, 0)
        : LineChanges(
            lines.where((l) => l.sign == '+').length,
            lines.where((l) => l.sign == '-').length,
          );
    return [ToolEdit._(path, counts, patch)];
  }

  List<PatchLine> get lines {
    final rows = _lines(patch).toList();
    // Even the hunk header can be clipped on a very large multi-file edit.
    return rows.isEmpty ? [(number: null, sign: '', text: patch)] : rows;
  }

  static final _header = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');

  static Iterable<PatchLine> _lines(String patch) sync* {
    final rows = const LineSplitter().convert(patch);
    if (!rows.any(_header.hasMatch)) {
      yield* _replacement(rows);
      return;
    }
    int? old;
    int? next;
    for (final row in rows) {
      final header = _header.firstMatch(row);
      if (header != null) {
        if (next != null) yield (number: null, sign: '', text: '…');
        old = int.tryParse(header[1]!);
        next = int.tryParse(header[2]!);
        continue;
      }
      if (next == null || row.isEmpty) continue;
      final sign = row[0];
      if (sign != '+' && sign != '-' && sign != ' ') {
        yield (number: null, sign: '', text: row);
        continue;
      }
      yield (
        number: sign == '-' ? old : next,
        sign: sign,
        text: row.substring(1),
      );
      if (old != null && sign != '+') old++;
      if (sign != '-') next++;
    }
  }

  // Older Claude edits repeat surrounding lines on both sides. Show
  // shared context once and leave the unknown line numbers blank.
  static Iterable<PatchLine> _replacement(List<String> rows) sync* {
    final split = rows.indexWhere((s) => s.startsWith('+ '));
    if (split < 1 ||
        !rows.take(split).every((s) => s.startsWith('- ')) ||
        !rows.skip(split).every((s) => s.startsWith('+ '))) {
      return;
    }
    List<String> content(Iterable<String> side) {
      final lines = side.map((s) => s.substring(2)).toList();
      if (lines.last.isEmpty) lines.removeLast();
      return lines;
    }

    final before = content(rows.take(split));
    final after = content(rows.skip(split));
    var start = 0;
    while (start < before.length &&
        start < after.length &&
        before[start] == after[start]) {
      yield (number: null, sign: ' ', text: before[start++]);
    }
    var end = before.length;
    var to = after.length;
    while (end > start && to > start && before[end - 1] == after[to - 1]) {
      end--;
      to--;
    }
    for (final line in before.getRange(start, end)) {
      yield (number: null, sign: '-', text: line);
    }
    for (final line in after.getRange(start, to)) {
      yield (number: null, sign: '+', text: line);
    }
    for (final line in after.skip(to)) {
      yield (number: null, sign: ' ', text: line);
    }
  }
}
