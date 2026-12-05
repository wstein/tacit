import { readFileSync, readdirSync } from "node:fs";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const { generate } = createRequire(new URL("../spec/grammar/package.json", import.meta.url))("peggy");

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const grammar = read("../spec/grammar/tacit.peggy").trimEnd();
const spec = read("../spec/tacit-0.10.md");
const block = spec.match(/<!-- BEGIN TACIT PEG -->\n```peg\n([\s\S]*?)\n```\n<!-- END TACIT PEG -->/);
assert.equal(block?.[1], grammar, "The normative PEG and tacit.peggy must match");
const parser = generate(grammar, { cache: true, allowedStartRules: ["Document", "List", "Map", "Key"] });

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

function canOpenTextBlock(body) {
  if (body === "-") return false;
  const key = body.length > 1 && body.endsWith(":") ? body.slice(0, -1) : body;
  try {
    parser.parse(key, { startRule: "Key" });
    return true;
  } catch (error) {
    if (!(error instanceof parser.SyntaxError)) throw error;
    return false;
  }
}

function tokenizeLines(source, textBlockIndents = new Map()) {
  const indentation = [0];
  const markerIndents = new Set();
  const textCandidates = new Set();
  const output = [];
  let previous;

  for (const [index, physicalLine] of source.replaceAll("\r\n", "\n").split("\n").entries()) {
    // Escape the two in-band marker characters wherever they appear in input data.
    const line = physicalLine.replace(/[\uE000\uE001]/gu, "\uE002").replace(/ +$/, "");
    const physicalIndent = line.match(/^ */)[0].length;
    // A caller that has selected a text block can project its content onto
    // the block's base indent. Relative indentation stays in the line body.
    const textIndent = textBlockIndents.get(index + 1);
    const depth = textIndent ?? physicalIndent;
    const located = `line ${index + 1}: ${JSON.stringify(physicalLine)}`;

    if (textIndent !== undefined && line && physicalIndent < textIndent) {
      throw new SyntaxError(`text line is less indented than its block at ${located}`);
    }
    const body = line.slice(depth);
    if (!body || (textIndent === undefined && body.startsWith("#"))) {
      output.push(body, "\n");
      continue;
    }
    // A deeper line can start with a content tab in a text block. Without
    // the selected form this lexer only rejects unambiguous indentation tabs.
    if (textIndent === undefined && body.startsWith("\t") && (depth === 0 || !previous)) {
      throw new SyntaxError(`tab in indentation at ${located}`);
    }

    for (const markerIndent of markerIndents) {
      if (depth <= markerIndent) markerIndents.delete(markerIndent);
    }

    for (const base of textCandidates) {
      if (depth < base) textCandidates.delete(base);
    }

    const dedented = depth < indentation.at(-1);
    while (depth < indentation.at(-1)) {
      indentation.pop();
      output.push("\uE001");
    }
    const parentDepth = indentation.at(-1);
    const markerContinuation = depth === parentDepth + 2 && markerIndents.has(parentDepth);
    if (dedented && depth > parentDepth && !markerContinuation && !textCandidates.size) {
      throw new SyntaxError(`dedent to ${depth} does not reach an enclosing indent at ${located}`);
    }

    if (textIndent === undefined && body.startsWith("- ")) markerIndents.add(depth);
    if (depth > parentDepth) {
      if (!dedented && previous?.depth === parentDepth && previous.textIndent === undefined &&
          canOpenTextBlock(previous.body)) {
        textCandidates.add(depth);
      }
      indentation.push(depth);
      output.push("\uE000");
    }
    output.push(body, "\n");
    previous = { depth, body, textIndent };
  }
  output.push("\uE001".repeat(indentation.length - 1));
  return output.join("");
}

for (const value of ["\tinner x", "  \tinner x", "outer\n\tinner x"]) {
  assert.throws(() => tokenizeLines(value), /tab in indentation/, value);
}
for (const value of [
  "x\n    y 1\n  z 2",
  "-\n    y 1\n  z 2",
  "- first\n    child\nsibling\n    y 1\n  z 2",
  "outer a=1\n  - first\n      child\n  sibling\n      y 1\n    z 2",
]) {
  assert.throws(() => tokenizeLines(value), /does not reach an enclosing indent/, value);
}

const marker = "- tags\n    a=[\n# comment between fields\n  ] x";
assert.doesNotThrow(() => parser.parse(tokenizeLines(marker)), marker);
for (const key of ["text", '"text block":']) {
  const relativeText = `${key}\n  a\n      b\n    c\n`;
  assert.doesNotThrow(() => parser.parse(tokenizeLines(relativeText)), relativeText);
}
assert.throws(
  () => tokenizeLines("root id=1\n  text\n    a\n      b\n   c\n"),
  /does not reach an enclosing indent/,
);

const text = "text\n  \ta\n      b\n    c\n  # data";
const textIndents = new Map([[2, 2], [3, 2], [4, 2], [5, 2]]);
const tokenizedText = tokenizeLines(text, textIndents);
assert.ok(tokenizedText.includes("\ta\n    b\n  c\n# data"), tokenizedText);
assert.doesNotThrow(() => parser.parse(tokenizedText), text);
assert.throws(
  () => tokenizeLines("text\n x", new Map([[2, 2]])),
  /text line is less indented than its block/,
);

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
