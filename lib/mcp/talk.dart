import 'agents.dart';
import 'claude_talk.dart';
import 'codex_talk.dart';
import 'talk_base.dart';

export 'claude_talk.dart';
export 'codex_talk.dart';
export 'talk_base.dart';
export 'tool_words.dart';

/// The talk for [spec], or null for one only run in a terminal; [given]
/// is where the files sent to it are kept, [promptFile] where Claude's
/// appended prompt is written.
Talk? talkFor(
  AgentSpec spec,
  ChatAsk ask,
  TalkSink sink,
  String dir, {
  String? given,
  String? promptFile,
}) => switch (spec.id) {
  'claude' => ClaudeTalk(
    spec,
    ask,
    sink,
    dir: dir,
    given: given,
    promptFile: promptFile,
  ),
  'codex' => CodexTalk(ask, sink, dir: dir),
  _ => null,
};
