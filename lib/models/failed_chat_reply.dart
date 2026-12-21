typedef FailedChatReply = ({String text, String? quote, DateTime? at});

/// A quote belongs to its original draft. If restoring it would change
/// another draft's meaning, keep the failed reply available on its own.
({String text, String? quote})? restoreFailedChatReply(
  FailedChatReply failed, {
  required String draft,
  required String? quote,
  required bool busy,
  required bool hasFiles,
}) {
  if (busy ||
      quote != null ||
      (failed.quote != null && (draft.isNotEmpty || hasFiles))) {
    return null;
  }
  final text = failed.text;
  final restored = draft == text || draft.startsWith('$text\n')
      ? draft
      : draft.isEmpty
      ? text
      : '$text\n$draft';
  return (text: restored, quote: failed.quote);
}
