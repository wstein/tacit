import grammar from "./tacit-grammar.mjs";
import { compilePatterns, tokenizeTacit } from "./tacit-highlight.mjs";

const rules = compilePatterns(grammar);
for (const block of document.querySelectorAll("pre code.language-tacit")) {
  const fragment = document.createDocumentFragment();
  for (const { text, style } of tokenizeTacit(block.textContent, rules)) {
    if (!style) {
      fragment.append(text);
      continue;
    }
    const token = document.createElement("span");
    token.className = "tacit-" + style;
    token.textContent = text;
    fragment.append(token);
  }
  block.replaceChildren(fragment);
}
