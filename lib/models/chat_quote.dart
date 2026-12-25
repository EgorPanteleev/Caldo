import 'dart:convert';

import 'package:caldo_worker/caldo_chat.dart' show ChatItem, ChatTranscript;
import 'package:flutter/widgets.dart' show StringCharacters;

typedef ChatQuote = ({String text, ReplyTarget target});

String messageText(ChatItem item) {
  final files = item.body['files'];
  if (item.text.trim().isNotEmpty || files is! List) return item.text;
  return files
      .whereType<Map>()
      .map((file) => file['name'])
      .whereType<String>()
      .where((name) => name.isNotEmpty)
      .join(', ');
}

String replyExcerpt(ChatItem item) {
  final text = messageText(item).trim();
  final excerpt = text.characters.take(600).toString();
  return excerpt == text ? excerpt : '${excerpt.trimRight()}…';
}

/// The inbox key survives scheduling, edits, optimistic display and the
/// worker echo as `u<key>`. Keep the reference there so the agent still gets
/// ordinary Markdown. A reply to a reply needs only its random ID, never
/// the whole chain. A queued source has no durable sequence yet.
class ReplyTarget {
  final String id;
  final int? seq;

  const ReplyTarget(this.id, this.seq);

  static final _reply = RegExp(r'^(u[a-z0-9]{12})\.r(\d*)\.([\w-]+)$');

  static String _identity(String id) => _reply.firstMatch(id)?[1] ?? id;

  factory ReplyTarget.of(ChatItem item) => ReplyTarget(
    _identity(item.id),
    ChatTranscript.pending(item) ? null : item.seq,
  );

  bool matches(ChatItem item) => _identity(item.id) == id;

  String key(String random) {
    final token = base64Url.encode(utf8.encode(id)).replaceAll('=', '');
    return '$random.r${seq ?? ''}.$token';
  }

  static ReplyTarget? fromId(String id) {
    final match = _reply.firstMatch(id);
    if (match == null) return null;
    try {
      final token = match[3]!;
      return ReplyTarget(
        utf8.decode(base64Url.decode(base64Url.normalize(token))),
        int.tryParse(match[2]!),
      );
    } on FormatException {
      return null;
    }
  }
}
