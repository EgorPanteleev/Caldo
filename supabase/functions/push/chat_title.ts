export function chatTitle(chat: {
  title?: string | null;
  prompt?: string | null;
  first_message_excerpt?: string | null;
}): string {
  const title = chat.title?.trim();
  if (title) return title;

  const message = chat.prompt?.trim() || chat.first_message_excerpt || "";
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
