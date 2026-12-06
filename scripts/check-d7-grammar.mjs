import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const { generate } = createRequire(new URL("../spec/grammar/package.json", import.meta.url))("peggy");
const read = (file) => readFileSync(new URL(file, import.meta.url), "utf8");
const parser = generate(read("../spec/grammar/tacit.peggy"), {
  cache: true, allowedStartRules: ["Container"],
});
const fixtures = JSON.parse(read("../conformance/draft-0.10/d7.json"));
let assertions = 0;
for (const { name, grammar } of fixtures) {
  if (!grammar) continue;
  const parse = () => parser.parse(grammar.source, { startRule: "Container" });
  if (grammar.accept) assert.doesNotThrow(parse, name);
  else assert.throws(parse, parser.SyntaxError, name);
  assertions++;
}
assert.ok(assertions > 0);
console.log(`D7: ${assertions} explicit-container grammar assertions passed`);
