/// A new inbox command. Delivery claims and acknowledgements belong to the
/// worker's persisted inbox, after this row has been accepted.
final class ChatInput {
  final String chat;
  final String kind;
  final String key;
  final String? data;
  final int? cols;
  final int? rows;
  final List<Map<String, Object?>> files;
  final Map<String, Object?>? sender;

  const ChatInput({
    required this.chat,
    required this.kind,
    required this.key,
    this.data,
    this.cols,
    this.rows,
    this.files = const [],
    this.sender,
  });

  Map<String, Object?> toJson() => {
    'chat_id': chat,
    'kind': kind,
    'key': key,
    'data': ?data,
    'cols': ?cols,
    'rows': ?rows,
    if (files.isNotEmpty) 'files': files,
    'sender': ?sender,
  };
}
