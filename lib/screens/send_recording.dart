import 'package:flutter/material.dart';

import '../services/agents.dart';
import '../services/attachments.dart';
import '../services/recording.dart';
import '../widgets/choice_sheet.dart';
import 'agents_screen.dart';

/// Where a recording goes, asked on stop or from the Recordings folder.
/// Choose a new chat, one of the latest that take files — opened with the
/// video and the log in its field, for the user to say what went wrong —
/// or another app through the share sheet. Signed out, the share sheet
/// alone. False when there was nothing to send.
Future<bool> sendRecording(
  BuildContext context,
  SavedRecording recording,
) async {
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
      Option(
        newChat,
        'New chat',
        icon: Icons.add_comment_outlined,
        detail: recording.log == null
            ? 'Video attached'
            : 'Video and log attached',
      ),
      for (final c in chats)
        Option(
          c.id,
          c.name.isEmpty ? 'Chat' : c.name,
          icon: Icons.chat_bubble_outline_rounded,
          detail: agents.project(c.projectId)?.name ?? c.projectName,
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
  if (!context.mounted ||
      made.attached.length + made.tooBig.length != recording.files.length) {
    // The cache may have been cleared while the chooser was open.
    made.attached.forEach(Attachments.instance.discardChatCopy);
    return false;
  }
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
    draft: made.attached.length == 2
        ? Recording.sentWith
        : made.attached.single.name.endsWith('.mp4')
        ? 'A video of Caldo from Settings › Debug. '
        : 'A recording log from Settings › Debug (tool/recording.py reads it). ',
  );
  return true;
}
