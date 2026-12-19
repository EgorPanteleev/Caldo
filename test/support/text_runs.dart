import 'package:flutter/material.dart';

/// Text leaves with their effective styles after inheriting from parent spans.
Iterable<(String, TextStyle)> textRuns(
  InlineSpan? span, [
  TextStyle inherited = const TextStyle(),
]) sync* {
  if (span is! TextSpan) return;
  final style = inherited.merge(span.style);
  if (span.text case final words?) yield (words, style);
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* textRuns(child, style);
  }
}
