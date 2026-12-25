import 'package:caldo_worker/models/task.dart' show Attachment;

import 'chat_quote.dart';

typedef FailedChatReply = ({
  String text,
  ChatQuote? quote,
  DateTime? at,
  List<Attachment> files,
});

/// A quote or attachment belongs to its original draft. If restoring it would change
/// another draft's meaning, keep the failed reply available on its own.
({String text, ChatQuote? quote})? restoreFailedChatReply(
  FailedChatReply failed, {
  required String draft,
  required ChatQuote? quote,
  required bool busy,
  required bool hasFiles,
}) {
  if (busy ||
      quote != null ||
      hasFiles ||
      (draft.isNotEmpty && (failed.quote != null || failed.files.isNotEmpty))) {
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
