import { readFileSync, readdirSync } from "node:fs";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const { generate } = createRequire(new URL("../spec/grammar/package.json", import.meta.url))("peggy");

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const grammar = read("../spec/grammar/tacit.peggy").trimEnd();
const spec = read("../spec/tacit-0.10.md");
const block = spec.match(/<!-- BEGIN TACIT PEG -->\n```peg\n([\s\S]*?)\n```\n<!-- END TACIT PEG -->/);
assert.equal(block?.[1], grammar, "The normative PEG and tacit.peggy must match");
const parser = generate(grammar, { cache: true, allowedStartRules: ["Document", "List", "Map"] });

// Exercise bracket syntax directly, where a raw text interpretation is
// impossible. A document-level acceptance check alone cannot test that.
for (const value of ['["x,y" z]', "[[1, 2] 3]", "[[1 2], 3 4]", "[1,2]", '["a: 1", b]', "[".repeat(32) + "1" + "]".repeat(32)]) {
  assert.doesNotThrow(() => parser.parse(value, { startRule: "List" }), value);
}
for (const value of ["[a,]", "[a, ]", "[a: 1, b]", "[a: 1]", "[1,\t2]", "[a\x00b]", "[a\x1fb]", "[a\x7fb]"]) {
  assert.throws(() => parser.parse(value, { startRule: "List" }), parser.SyntaxError, value);
}
for (const value of ['{a: 1 b: 2}', '{a: 1, b: x y}', '{url: http://x}', '{"a: b"=1}', '{a x, b y}', '{xml:lang de}', '{a,b x}']) {
  assert.doesNotThrow(() => parser.parse(value, { startRule: "Map" }), value);
}
for (const value of ['{a:1}', '{"a":1}', '{a = 1}', '{a= 1}', '{a =1}', '{a:}', '{a: 1,b: 2}', '{a, x}', '{a x,}', '{a\x1fb x}', '{a x\x7f}']) {
  assert.throws(() => parser.parse(value, { startRule: "Map" }), parser.SyntaxError, value);
}

function tokenizeLines(source) {
  const indentation = [0];
  const output = [];
  for (const physicalLine of source.replaceAll("\r\n", "\n").split("\n")) {
    // Escape the two in-band marker characters wherever they appear in input data.
    const line = physicalLine.replace(/[\uE000\uE001]/gu, "\uE002").replace(/ +$/, "");
    const depth = line.match(/^ */)[0].length;
    const body = line.slice(depth);
    if (!body || body.startsWith("#")) {
      output.push(body, "\n");
      continue;
    }
    while (depth < indentation.at(-1)) {
      indentation.pop();
      output.push("\uE001");
    }
    if (depth > indentation.at(-1)) {
      indentation.push(depth);
      output.push("\uE000");
    }
    output.push(body, "\n");
  }
  output.push("\uE001".repeat(indentation.length - 1));
  return output.join("");
}

let count = 0;
for (const path of ["../conformance/cases/", "../conformance/draft-0.10/"]) {
  const directory = new URL(path, import.meta.url);
  for (const file of readdirSync(directory).filter(name => name.endsWith(".json")).sort()) {
    for (const fixture of JSON.parse(read(new URL(file, directory)))) {
      if (!Object.hasOwn(fixture, "value")) continue;
      const source = fixture.input ?? fixture.text;
      assert.equal(typeof source, "string", fixture.name);
      assert.doesNotThrow(() => parser.parse(tokenizeLines(source)), fixture.name);
      count++;
    }
  }
}
assert.ok(count > 0);
console.log(`Accepted ${count} successful Tacit fixtures`);
