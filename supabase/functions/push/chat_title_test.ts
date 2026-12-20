import { chatTitle } from "./chat_title.ts";

Deno.test("notifications use the manual title or the chat's first words", () => {
  const chat = {
    first_message_excerpt: "One two three\n four five six seven",
  };
  if (chatTitle({ ...chat, title: "  Manual  " }) !== "Manual") {
    throw new Error("Expected the manual title");
  }
  if (chatTitle(chat) !== "One two three four five six") {
    throw new Error("Expected six words from the first message");
  }
  if (chatTitle({ ...chat, prompt: "Opening prompt" }) !== "Opening prompt") {
    throw new Error("Expected the opening prompt");
  }
  if (chatTitle({}) !== "Chat") {
    throw new Error("Expected the empty-chat title");
  }
});
