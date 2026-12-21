import fixtures from "../../../test/fixtures/chat_titles.json" with {
  type: "json",
};
import { chatTitle } from "./chat_title.ts";

for (const { name, row, expected, pushExpected } of fixtures) {
  Deno.test(name, () => {
    const actual = chatTitle(row);
    const title = pushExpected ?? expected;
    if (actual !== title) {
      throw new Error(
        `Expected ${JSON.stringify(title)}, got ${JSON.stringify(actual)}`,
      );
    }
  });
}
