import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/agents.dart';
import '../services/chat_message_search.dart';
import '../theme/app_theme.dart';
import '../utils/dates.dart';
import 'agent_chat_widgets.dart';

/// Appended to the same lazy list as the chats, outside chat selection.
class ChatMessageResults {
  final ChatMessageSearch search;
  final ValueChanged<MessageHit> onOpen;

  const ChatMessageResults(this.search, this.onOpen);

  int get count {
    final n = search.hits.length;
    return (n == 0 ? 0 : n + 1) +
        (search.loading || search.failed || search.more ? 1 : 0);
  }

  Widget row(BuildContext context, int index) {
    final p = AppTheme.of(context);
    final s = S.of(context);
    if (search.hits.isNotEmpty) {
      if (index == 0) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Text(
            s.messageResults,
            style: TextStyle(
              color: p.muted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      }
      if (index <= search.hits.length) {
        final hit = search.hits[index - 1];
        final chat =
            Agents.instance.chat(hit.chat['id']) ?? Chat.fromJson(hit.chat);
        final item = hit.item;
        return Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () => onOpen(hit),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          chat.name.isEmpty
                              ? unnamedChatLabel(chat)
                              : chat.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (item.at case final at?)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: Text(
                            DateUtils.isSameDay(at, DateTime.now())
                                ? Dates.time(at)
                                : Dates.shortDay(at),
                            style: TextStyle(color: p.faint, fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text.rich(
                    _excerpt(context, item.text),
                    style: TextStyle(color: p.muted, fontSize: 13),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }
    return Center(
      child: search.loading
          ? const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : TextButton.icon(
              onPressed: search.loadMore,
              icon: Icon(search.failed ? Icons.refresh : Icons.expand_more),
              label: Text(search.failed ? s.retryMessageSearch : s.chatMore),
            ),
    );
  }

  TextSpan _excerpt(BuildContext context, String text) {
    final match = RegExp(
      RegExp.escape(search.query),
      caseSensitive: false,
      unicode: true,
    ).firstMatch(text);
    if (match == null) return TextSpan(text: text);
    final before = text
        .substring(0, match.start)
        .characters
        .takeLast(18)
        .toString();
    final after = text.substring(match.end).characters.take(100).toString();
    String line(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
    return TextSpan(
      children: [
        if (before.length < match.start) const TextSpan(text: '…'),
        TextSpan(text: line(before)),
        TextSpan(
          text: line(match[0]!),
          style: TextStyle(
            color: AppTheme.of(context).text,
            fontWeight: FontWeight.w600,
            backgroundColor: AppTheme.accentOf(
              context,
            ).color.withValues(alpha: .24),
          ),
        ),
        TextSpan(text: line(after)),
        if (match.end + after.length < text.length) const TextSpan(text: '…'),
      ],
    );
  }
}
