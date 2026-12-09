import 'package:flutter/material.dart';

import '../services/agents.dart';
import '../services/recording.dart';
import '../widgets/choice_sheet.dart';
import 'agents_screen.dart';

/// Where Debug's last recording goes, asked as it stops and from Debug's
/// row: a new chat, one of the latest that take files — opened with the
/// video and the log in its field, for the user to say what went wrong —
/// or another app, through the share sheet. Signed out, or with no agents,
/// the share sheet alone. False when there was nothing to send.
Future<bool> sendRecording(BuildContext context) async {
  final recording = Recording.instance;
  if (recording.kept.value.isEmpty) return false;
  final agents = Agents.instance;
  if (!agents.signedIn) return recording.share();
  if (!agents.loaded) {
    try {
      await agents.load();
    } catch (_) {
      // Offline: a new chat can still be asked for, and waits.
    }
  }
  if (!context.mounted) return false;
  final chats = chatsTakingFiles();
  const newChat = '', elsewhere = '\u0000';
  final to = await choose<String>(
    context,
    title: 'Send the recording',
    selected: null,
    options: [
      const Option(
        newChat,
        'New chat',
        icon: Icons.add_comment_outlined,
        detail: 'The video and its log attached',
      ),
      for (final c in chats)
        Option(
          c.id,
          c.name.isEmpty ? 'Chat' : c.name,
          icon: Icons.chat_bubble_outline_rounded,
          detail: c.projectName,
        ),
      const Option(
        elsewhere,
        'Another app',
        icon: Icons.ios_share_rounded,
        detail: 'The share sheet',
      ),
    ],
  );
  if (to == null || !context.mounted) return true;
  if (to == elsewhere) return recording.share();
  final made = await recording.attachments(limit: Agents.largestFile);
  if (!context.mounted) return true;
  if (made.tooBig.isNotEmpty) {
    // A long recording outgrows the bucket; its log still says a lot.
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          'Over 50 MB, left out: ${made.tooBig.join(', ')}. '
          'Another app can take it.',
        ),
      ),
    );
  }
  if (made.attached.isEmpty) return false;
  await sendToAgent(
    context,
    to == newChat ? null : to,
    made.attached,
    draft: Recording.sentWith,
  );
  return true;
}
