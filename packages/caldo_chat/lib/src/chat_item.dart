import 'package:meta/meta.dart';

import 'wire.dart';

typedef ChatReaction = ({String? emoji, int version});

/// One thing said in a chat: the user's words, the agent's, its thinking, a
/// tool it used (and what came of it), a question for the user, a note.
@immutable
class ChatItem {
  final String id;
  final int seq;
  final String kind;
  final Map<String, dynamic> body;
  static const reactionChoices = ['👍', '👎', '❤️', '😂', '🎉'];

  /// Absent on worker broadcasts and on servers without reaction support.
  final ChatReaction? reaction;

  /// When it was first said, in local time: the server's stamp, or until
  /// the row brings one, when this device first heard it. Null for items
  /// from before chats kept times.
  final DateTime? at;

  const ChatItem({
    required this.id,
    required this.seq,
    required this.kind,
    required this.body,
    this.at,
    this.reaction,
  });

  String get text => body['text'] as String? ?? '';

  bool get countsAsUnread => Wire.unreadItemKinds.contains(kind);

  static ChatReaction? reactionFromJson(Map row) {
    final version = row['reaction_version'];
    if (version is! int) return null;
    return (emoji: row['reaction'] as String?, version: version);
  }

  factory ChatItem.fromJson(Map json) => ChatItem(
    id: json['id'] as String,
    seq: json['seq'] as int,
    kind: json['kind'] as String,
    body: Map<String, dynamic>.from(json['body'] as Map? ?? const {}),
    at: DateTime.tryParse('${json['at']}')?.toLocal(),
    reaction: reactionFromJson(json),
  );

  /// The row used for worker writes and live item broadcasts. The server
  /// supplies the timestamp and reaction fields on persisted rows.
  static Map<String, Object?> workerRow({
    required String chatId,
    required String id,
    required int seq,
    required String kind,
    required Map body,
  }) => {'chat_id': chatId, 'id': id, 'seq': seq, 'kind': kind, 'body': body};
}
