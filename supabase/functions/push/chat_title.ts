// Dart's String.trim also treats the Unicode next-line character as whitespace.
const titleWhitespace = /[\s\u0085]/u;

function trimTitleField(value: string | null | undefined): string {
  const text = value ?? "";
  if (!text.includes("\u0085")) return text.trim();

  let start = 0;
  let end = text.length;
  while (start < end && titleWhitespace.test(text[start])) start++;
  while (end > start && titleWhitespace.test(text[end - 1])) end--;
  return text.slice(start, end);
}

export function chatTitle(chat: {
  title?: string | null;
  prompt?: string | null;
  first_message_excerpt?: string | null;
}): string {
  const title = trimTitleField(chat.title);
  if (title) return title;

  const message = trimTitleField(chat.prompt) || chat.first_message_excerpt ||
    "";
  const words: string[] = [];
  let remaining = 60;
  for (const word of (message.match(/\S+/gu) ?? []).slice(0, 6)) {
    const characters = Array.from(word);
    if (characters.length > remaining) {
      if (!words.length) return characters.slice(0, remaining).join("");
      break;
    }
    words.push(word);
    remaining -= characters.length + 1;
    if (remaining <= 0) break;
  }
  return words.join(" ") || "Chat";
}
