import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const { generate } = createRequire(new URL("../spec/grammar/package.json", import.meta.url))("peggy");
const read = (file) => readFileSync(new URL(file, import.meta.url), "utf8");
const whiteSpace = read("../spec/grammar/tacit.peggy").match(/^WhiteSpace = .+$/m)?.[0];
assert.ok(whiteSpace, "the current grammar defines the shared whitespace class");
const parser = generate(read("../spec/grammar/d7.peggy") + "\n" + whiteSpace, { cache: true });
const fixtures = JSON.parse(read("../conformance/proposed/d7/cases.json"));
let assertions = 0;
for (const { name, grammar } of fixtures) {
  if (!grammar) continue;
  const parse = () => parser.parse(grammar.source);
  if (grammar.accept) assert.doesNotThrow(parse, name);
  else assert.throws(parse, parser.SyntaxError, name);
  assertions++;
}
assert.ok(assertions > 0);
console.log(`D7: ${assertions} explicit-container grammar assertions passed`);
