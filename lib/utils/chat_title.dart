import 'package:supabase/supabase.dart';

final _word = RegExp(r'\S+', unicode: true);

/// A short title using the sender's own words, even for multiline messages.
String chatTitleFromMessage(String message) {
  final words = <String>[];
  var remaining = 60;
  for (final match in _word.allMatches(message).take(6)) {
    final word = match[0]!;
    final clipped = String.fromCharCodes(word.runes.take(remaining));
    if (clipped.length < word.length) {
      if (words.isEmpty) return clipped;
      break;
    }
    words.add(word);
    remaining -= word.runes.length + 1;
    if (remaining <= 0) break;
  }
  return words.join(' ');
}

String chatTitleFromRow(Map chat) {
  final title = (chat['title'] as String?)?.trim() ?? '';
  if (title.isNotEmpty) return title;
  final prompt = (chat['prompt'] as String?)?.trim() ?? '';
  return chatTitleFromMessage(
    prompt.isEmpty ? (chat['first_message_excerpt'] as String? ?? '') : prompt,
  );
}

/// Read the bounded excerpt when the server has the title migration.
Future<T> readWithFirstMessage<T>(Future<T> Function(String) read) async {
  try {
    return await read(', first_message_excerpt');
  } on PostgrestException catch (error) {
    if (error.code != '42703' ||
        !error.message.contains('first_message_excerpt')) {
      rethrow;
    }
    return read('');
  }
}
