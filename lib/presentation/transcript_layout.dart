import 'package:caldo_worker/caldo_chat.dart' show CarryOn, ChatItem, CutOff;
import 'package:caldo_worker/services/chat_files.dart';

import 'tool_edit.dart';

/// The ends of a group can fall in different slivers of the transcript.
class BubbleGroup {
  final bool first;
  final bool last;

  const BubbleGroup({this.first = true, this.last = true});
}

/// A run of two or more tools used one after another.
class TranscriptRun {
  final int start;
  final int end;
  final bool trailing;
  final bool mustOpen;
  final List<ChatItem> items;

  String get id => items.first.id;
  bool get running =>
      items.any((i) => i.kind == 'tool' && i.body['done'] != true);

  const TranscriptRun({
    required this.start,
    required this.end,
    required this.trailing,
    required this.mustOpen,
    required this.items,
  });

  /// Selection and layout must agree on which rows form a single bubble.
  static List<TranscriptRun?> index(
    List<ChatItem> items,
    Set<int> gapsBefore, {
    bool Function(ChatItem)? mustOpen,
  }) {
    final runOf = List<TranscriptRun?>.filled(items.length, null);
    for (var i = 0; i < items.length; i++) {
      if (!TranscriptLayout.isRunItem(items[i])) continue;
      var j = i;
      while (j + 1 < items.length &&
          !gapsBefore.contains(j + 1) &&
          TranscriptLayout.isRunItem(items[j + 1])) {
        j++;
      }
      final run = items.sublist(i, j + 1);
      // Folded only where there are tools enough to be worth a line.
      if (run.where((item) => item.kind == 'tool').length >= 2) {
        final r = TranscriptRun(
          start: i,
          end: j,
          trailing: j == items.length - 1,
          mustOpen: mustOpen != null && run.any(mustOpen),
          items: run,
        );
        for (var k = i; k <= j; k++) {
          runOf[k] = r;
        }
      }
      i = j;
    }
    return runOf;
  }
}

/// What a chat's items are laid out with, besides themselves: their runs
/// of tools, folded into a line each; the day each day begins with; and
/// where what came while the chat was left begins.
class TranscriptLayout<Mark> {
  final List<ChatItem> items;
  final bool working;
  final Set<String> openRuns;
  final Set<String> shutRuns;
  final Set<int> gapsBefore;

  /// Each item in a run, by its index.
  final List<TranscriptRun?> runOf;

  /// The day an item begins, for its pill.
  final Map<int, DateTime> dayAt;

  // Only decode patches when the reply that links to them is on screen.
  final Map<int, int> _toolsFrom;

  List<ToolEdit> editsAt(int reply) {
    final start = _toolsFrom[reply];
    if (start == null) return const [];
    return [
      for (var i = start; i < reply; i++)
        if (items[i].kind == 'tool') ...ToolEdit.of(items[i].body),
    ];
  }

  /// The first item come since the chat was left, and how many came.
  final int? newAt;
  final int newCount;

  /// The marks above each item, and those after them all.
  final Map<int, List<Mark>> marksAt;
  final List<Mark> footMarks;

  TranscriptLayout._(
    this.items, {
    required this.working,
    required this.openRuns,
    required this.shutRuns,
    required this.gapsBefore,
    required this.runOf,
    required this.dayAt,
    required Map<int, int> toolsFrom,
    required this.newAt,
    required this.newCount,
    required this.marksAt,
    required this.footMarks,
  }) : _toolsFrom = toolsFrom;

  factory TranscriptLayout.of(
    List<ChatItem> items, {
    required bool working,
    required int? seen,
    required int end,
    required Set<String> openRuns,
    required Set<String> shutRuns,
    Set<int> gapsBefore = const {},
    required List<Mark> marks,
    required DateTime Function(Mark) markTime,
    required bool Function(ChatItem) mustOpen,
  }) {
    final runOf = TranscriptRun.index(items, gapsBefore, mustOpen: mustOpen);
    final layout = TranscriptLayout<Mark>._(
      items,
      working: working,
      openRuns: openRuns,
      shutRuns: shutRuns,
      gapsBefore: gapsBefore,
      runOf: runOf,
      dayAt: {},
      toolsFrom: {},
      newAt: null,
      newCount: 0,
      marksAt: {},
      footMarks: const [],
    );
    // A pill where a day begins, among what is shown.
    final days = <int, DateTime>{};
    final toolsFrom = <int, int>{};
    int? firstTool;
    int? reply;
    DateTime? last;
    for (var i = 0; i < items.length; i++) {
      // Progress messages split tool runs. Collect them at the latest
      // reply to each request, without reaching across missing history.
      final item = items[i];
      if (gapsBefore.contains(i) || (item.kind == 'user' && !carriedOn(item))) {
        firstTool = reply = null;
      }
      if (item.kind == 'tool') firstTool ??= i;
      if (item.kind == 'text' && firstTool != null) {
        if (reply != null) toolsFrom.remove(reply);
        toolsFrom[i] = firstTool;
        reply = i;
      }
      final at = items[i].at;
      if (at == null || layout.hidden(i)) continue;
      if (last == null ||
          last.year != at.year ||
          last.month != at.month ||
          last.day != at.day) {
        days[i] = at;
      }
      last = at;
    }
    // What came between the last read and the chat's opening, the agent's
    // words and questions counted; nothing for a chat not read here before.
    int? newAt;
    var newCount = 0;
    if (seen != null) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item.seq <= seen || item.seq > end) continue;
        if (item.kind != 'user') newAt ??= runOf[i]?.start ?? i;
        if (item.countsAsUnread) newCount++;
      }
      if (newAt == null) newCount = 0;
    }
    // Each mark above the first item said after it: one walk of both in
    // time, as the items are in order. Above a folded run, its head.
    final marksAt = <int, List<Mark>>{};
    final byTime = [...marks]
      ..sort((a, b) => markTime(a).compareTo(markTime(b)));
    var m = 0;
    for (var i = 0; i < items.length && m < byTime.length; i++) {
      final at = items[i].at;
      if (at == null) continue;
      final shownAt = layout.hidden(i) ? runOf[i]!.start : i;
      while (m < byTime.length && markTime(byTime[m]).isBefore(at)) {
        (marksAt[shownAt] ??= []).add(byTime[m++]);
      }
    }
    return TranscriptLayout<Mark>._(
      items,
      working: working,
      openRuns: openRuns,
      shutRuns: shutRuns,
      gapsBefore: gapsBefore,
      runOf: runOf,
      dayAt: days,
      toolsFrom: toolsFrom,
      newAt: newAt,
      newCount: newCount,
      marksAt: marksAt,
      footMarks: byTime.sublist(m),
    );
  }

  static bool carriedOn(ChatItem item) =>
      item.kind == 'user' &&
      item.body['sender'] is! Map &&
      (item.text.trim() == CarryOn.words || item.text.trim() == CutOff.words);

  static bool isMessage(ChatItem item) =>
      (item.kind == 'text' || item.kind == 'user') &&
      !carriedOn(item) &&
      item.body['edit'] == null;

  // A reaction sits below its bubble. A day, unread line, mark or gap
  // sits above the next. Neither leaves a shared edge between the two.
  bool _joins(int i) {
    if (i == 0) return false;
    final above = items[i - 1];
    if ((runOf[i - 1] == null && !isMessage(above)) ||
        above.reaction?.emoji != null) {
      return false;
    }
    final outgoing = above.kind == 'user';
    if (i == items.length) return footMarks.isEmpty && !outgoing;
    final item = items[i];
    if (outgoing != (item.kind == 'user') ||
        (runOf[i] == null && !isMessage(item)) ||
        dayAt.containsKey(i) ||
        (newAt == i && newCount > 0) ||
        marksAt.containsKey(i) ||
        gapsBefore.contains(i)) {
      return false;
    }
    // A standalone attachment stack may start with a plain file label.
    final files = item.body['files'];
    if (files is List &&
        files.isNotEmpty &&
        ChatFiles.isPhotoReference(files.last) &&
        !ChatFiles.isPhotoReference(files.first)) {
      return false;
    }
    // Messages from other chats and events have their own labelled cards.
    return above.body['sender'] is! Map && item.body['sender'] is! Map;
  }

  BubbleGroup groupAt(int i, {required bool streaming}) {
    final run = runOf[i];
    final after = (run?.end ?? i) + 1;
    return BubbleGroup(
      first: !_joins(run?.start ?? i),
      last: (after == items.length && !streaming) || !_joins(after),
    );
  }

  BubbleGroup streamGroup(int index, int count) => BubbleGroup(
    first: index == 0 && !_joins(items.length),
    last: index == count - 1,
  );

  /// Thinking and tool items can share a collapsed run.
  static bool isRunItem(ChatItem item) =>
      item.kind == 'tool' || item.kind == 'thinking';

  /// A run is open when tapped open, when one of its tools wants the user,
  /// and while it is the one under way, unless tapped shut.
  bool open(TranscriptRun run) =>
      run.mustOpen ||
      openRuns.contains(run.id) ||
      (run.trailing && working && !shutRuns.contains(run.id));

  /// Slivers need only the header of a folded run. Keep its other rows
  /// until the closing animation has finished.
  List<int> rowIndices({required bool Function(String) moving}) {
    final rows = <int>[];
    for (var i = 0; i < items.length; i++) {
      rows.add(i);
      final run = runOf[i];
      if (run != null && i == run.start && !open(run) && !moving(run.id)) {
        i = run.end;
      }
    }
    return rows;
  }

  bool hidden(int i) {
    final run = runOf[i];
    return run != null && run.start != i && !open(run);
  }

  /// Whether the agent said or did anything after the user's [i]th item.
  bool answered(int i) => i < _lastAgent;

  late final int _lastAgent = items.lastIndexWhere(
    (item) => item.kind != 'user',
  );
}
