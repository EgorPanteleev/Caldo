const _waiting = '[caldo:needs-input]';
const _finished = '[caldo:finished]';

const turnStatusInstructions =
    'Caldo reads the first line of your final reply to set the chat status. '
    'Start that reply with exactly one status line, followed by your reply. '
    'Use $_waiting only if the user must answer, decide, approve, or '
    'provide something before the requested work can continue. Say what '
    'you need in the reply. Use $_finished if no user action is required, '
    'including when you mention an optional follow-up or are waiting on '
    'something that does not require the user. Do not put a status line '
    'in progress updates or quote it in your reply.';

/// Read the optional status from the first line of a chat reply.
({String text, bool? needsInput}) turnReply(String reply) {
  final newline = reply.indexOf('\n');
  var first = newline == -1 ? reply : reply.substring(0, newline);
  if (first.endsWith('\r')) first = first.substring(0, first.length - 1);
  if (first != _waiting && first != _finished) {
    return (text: reply, needsInput: null);
  }
  return (
    text: newline == -1 ? '' : reply.substring(newline + 1),
    needsInput: first == _waiting,
  );
}

/// A streamed prefix may arrive in pieces. Hold it until the first line
/// is recognized or the text can no longer be a status line.
bool couldBeTurnStatus(String prefix) =>
    '$_waiting\r'.startsWith(prefix) || '$_finished\r'.startsWith(prefix);

/// Whether an older reply's last words at a turn's end leave something for the
/// user to answer: a question ("Want me to open a PR?"), or an offer ("Let
/// me know if you'd like the tests too."). Such a chat isn't done but waits
/// for the user, and says so rather than "Finished".
///
/// Read from the last paragraph — with the one before, if the last is a list of choices
/// it introduced — so a question quoted halfway through a report is not
/// taken for one put to the user.
bool asksBack(String text) {
  final tail = _tail(text);
  if (tail.isEmpty) return false;
  if (_question.hasMatch(tail)) return true;
  final lower = tail.toLowerCase();
  return _offers.any(lower.contains);
}

/// The paragraphs read: code, links and markup taken out, as a `?` in a
/// URL or a snippet asks nothing.
String _tail(String text) {
  final plain = text
      .replaceAll(RegExp(r'```[\s\S]*?(```|$)'), '\n\n')
      .replaceAll(RegExp(r'`[^`\n]*`'), '')
      .replaceAll(RegExp(r'\]\([^)\s]*\)'), ']')
      .replaceAll(RegExp(r'https?://\S+'), '')
      .replaceAll(RegExp(r'\*\*|__'), '');
  final paragraphs = [
    for (final p in plain.split(RegExp(r'\n\s*\n')))
      if (p.trim().isNotEmpty) p.trim(),
  ];
  if (paragraphs.isEmpty) return '';
  final last = paragraphs.last;
  final listed = last
      .split('\n')
      .every((line) => _item.hasMatch(line) || line.startsWith(' '));
  return listed && paragraphs.length > 1
      ? '${paragraphs[paragraphs.length - 2]}\n$last'
      : last;
}

/// A line of a list: `- a`, `* a`, `1. a`, `2) a`.
final _item = RegExp(r'^\s*([-*•]|\d+[.)])\s');

/// A sentence ending in a question mark, or the full-width one.
final _question = RegExp('[?？]["\'»”)\\]]*(\\s|\$)');

/// What an offer is said with, in the languages Caldo is used in, lower
/// case. Questions need none of these: their mark tells them.
const _offers = [
  // English
  'let me know',
  'if you\'d like',
  'if you would like',
  'if you want',
  'if you prefer',
  'if you need',
  'want me to',
  'would you like',
  'should i ',
  'shall i ',
  'i can also',
  'happy to',
  'say the word',
  'just say',
  'say so',
  'if you\'d rather',
  'if you would rather',
  'once you allow',
  'if you allow',
  'once you approve',
  'if you approve',
  'your call',
  'up to you',
  'waiting for your',
  'awaiting your',
  'permission rule',
  // Russian
  'если хотите',
  'если хочешь',
  'если нужно',
  'если надо',
  'если скажете',
  'если скажешь',
  'дайте знать',
  'дай знать',
  'могу также',
  'могу ещё',
  'могу еще',
  'могу сразу',
  'скажите, ',
  'скажи, ',
  'если разрешите',
  'если разрешишь',
  'как разрешите',
  'как разрешишь',
  'жду вашего',
  'жду твоего',
  'решать вам',
  'решать тебе',
  // Ukrainian, Belarusian
  'якщо хочете',
  'якщо потрібно',
  'калі хочаце',
  // German
  'soll ich',
  'möchtest du',
  'möchten sie',
  'wenn du willst',
  'sag bescheid',
  // French, Spanish, Italian
  'si vous voulez',
  'si tu veux',
  'voulez-vous',
  'si quieres',
  'si lo deseas',
  'se vuoi',
  // Polish, Dutch, Turkish
  'jeśli chcesz',
  'czy mam',
  'als je wilt',
  'zal ik',
  'istersen',
];
