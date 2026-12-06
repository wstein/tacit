import { readFileSync, readdirSync } from "node:fs";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { Decoder } from "../implementations/typescript/dist/decoder.js";
import { parseJson } from "../implementations/typescript/dist/json.js";
import { Resolver } from "../implementations/typescript/dist/schema.js";
import { metaLight } from "../implementations/typescript/dist/schema-files.js";

import { lineCommentOffset } from "../implementations/typescript/dist/syntax.js";

const { generate } = createRequire(new URL("../spec/grammar/package.json", import.meta.url))("peggy");

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const grammar = read("../spec/grammar/tacit.peggy").trimEnd();
const spec = read("../spec/tacit-0.10.md");
const block = spec.match(/<!-- BEGIN GENERATED TACIT PEG -->\n```peg\n([\s\S]*?)\n```\n<!-- END GENERATED TACIT PEG -->/);
assert.equal(block?.[1], grammar, "The normative PEG and tacit.peggy must match");
const parser = generate(grammar, { cache: true, allowedStartRules: ["Document", "Container", "List", "Map", "Assignment", "Key"] });

// Exercise bracket syntax directly, where a raw text interpretation is
// impossible. A document-level acceptance check alone cannot test that.
for (const value of ['["x,y" z]', "[[1, 2] 3]", "[[1 2], 3 4]", "[1,2]", '["a: 1", b]', "[".repeat(32) + "1" + "]".repeat(32)]) {
  assert.doesNotThrow(() => parser.parse(value, { startRule: "List" }), value);
}
for (const value of ["[a,]", "[a, ]", "[a: 1, b]", "[a: 1]", "[1,\t2]", "[a\x00b]", "[a\x1fb]", "[a\x7fb]", "[a\u00a0b]", "[a\u0085b]"]) {
  assert.throws(() => parser.parse(value, { startRule: "List" }), parser.SyntaxError, value);
}
for (const value of ['{a: 1 b: 2}', '{a: 1, b: x y}', '{url: http://x}', '{"a: b": 1}', '{a: x, b: y}', '{xml:lang: de}', '{a,b: x}']) {
  assert.doesNotThrow(() => parser.parse(value, { startRule: "Map" }), value);
}
for (const value of ['{a:1}', '{"a":1}', '{a = 1}', '{a= 1}', '{a =1}', '{a:}', '{a: 1,b: 2}', '{a, x}', '{a x,}', '{a\x1fb x}', '{a x\x7f}']) {
  assert.throws(() => parser.parse(value, { startRule: "Map" }), parser.SyntaxError, value);
}

for (const char of ["\u00a0", "\ufeff"]) {
  const key = `a${char}b`;
  assert.throws(() => parser.parse(`${key}=value`, { startRule: "Assignment" }), parser.SyntaxError);
  assert.doesNotThrow(() => parser.parse(`"${key}"=value`, { startRule: "Assignment" }));
  assert.doesNotThrow(() => parser.parse(key, { startRule: "Key" }));
}

assert.doesNotThrow(() => parser.parse(String.raw`["\uD83D\uDE00"]`, { startRule: "List" }));
for (const value of [String.raw`["\uD83D"]`, String.raw`["\uDE00"]`]) {
  assert.throws(() => parser.parse(value, { startRule: "List" }), parser.SyntaxError);
}

function fixtureTextIndents(source, value) {
  const values = new Map();
  function collect(node) {
    if (typeof node === "string" && /[\n\t]/.test(node)) {
      const lines = node.split("\n");
      if (!lines[0]) return;
      const candidates = values.get(lines[0]) ?? [];
      candidates.push(lines);
      values.set(lines[0], candidates);
    } else if (node && typeof node === "object") {
      Object.values(node).forEach(collect);
    }
  }
  collect(value);
  for (const candidates of values.values()) candidates.sort((a, b) => b.length - a.length);

  const lines = source.replaceAll("\r\n", "\n").split("\n").map(line => line.replace(/ +$/, ""));
  const indents = new Map();
  for (let index = 0; index < lines.length; index++) {
    if (indents.has(index + 1)) continue;
    const line = lines[index];
    const indent = line.match(/^ */)[0];
    const candidates = values.get(line.slice(indent.length)) ?? [];
    const match = candidates.find(parts => {
      if (parts.length === 1 && !indent.length) return false;
      return parts.every((part, offset) => {
        const physicalLine = lines[index + offset];
        return (part === "" && physicalLine === "") ||
          (physicalLine?.startsWith(indent) && physicalLine.slice(indent.length) === part);
      });
    });
    if (match) match.forEach((_, offset) => indents.set(index + offset + 1, indent.length));
  }
  return indents;
}

function tokenizeFixture(fixture) {
  const source = fixture.input ?? fixture.text;
  assert.equal(typeof source, "string", fixture.name);
  return tokenizeLines(source, fixtureTextIndents(source, fixture.value));
}

function tokenizeLines(source, textBlockIndents = new Map()) {
  const indentation = [0];
  const markerIndents = new Set();
  const output = [];

  for (const [index, physicalLine] of source.replaceAll("\r\n", "\n").split("\n").entries()) {
    if (/[\u0000-\u0008\u000B-\u001F\u007F]/u.test(physicalLine)) {
      throw new SyntaxError(`raw control character at line ${index + 1}`);
    }
    // Escape the two in-band marker characters wherever they appear in input data.
    const offset = textBlockIndents.has(index + 1) || /^ *#/.test(physicalLine)
      ? undefined : lineCommentOffset(physicalLine);
    const line = physicalLine.slice(0, offset).replace(/[\uE000\uE001]/gu, "\uE002").replace(/ +$/, "");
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
    if (textIndent === undefined && body.includes("\t")) {
      throw new SyntaxError(`tab outside comment or text block content at ${located}`);
    }

    for (const markerIndent of markerIndents) {
      if (depth <= markerIndent) markerIndents.delete(markerIndent);
    }

    const dedented = depth < indentation.at(-1);
    while (depth < indentation.at(-1)) {
      indentation.pop();
      output.push("\uE001");
    }
    const parentDepth = indentation.at(-1);
    const markerContinuation = depth === parentDepth + 2 && markerIndents.has(parentDepth);
    if (dedented && depth > parentDepth && !markerContinuation) {
      throw new SyntaxError(`dedent to ${depth} does not reach an enclosing indent at ${located}`);
    }

    if (textIndent === undefined && body.startsWith("- ")) markerIndents.add(depth);
    if (depth > parentDepth) {
      indentation.push(depth);
      output.push("\uE000");
    }
    output.push(body, "\n");
  }
  output.push("\uE001".repeat(indentation.length - 1));
  return output.join("");
}

for (const value of ["\tinner x", "  \tinner x", "outer\n\tinner x", "outer\n    a\tb"]) {
  assert.throws(() => tokenizeLines(value), /tab outside comment or text block content/, value);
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
const relativeTextFixtures = [
  { input: "text\n  a\n      b\n    c\n", value: { text: "a\n    b\n  c" } },
  { input: '"text block":\n  a\n      b\n    c\n', value: { "text block": "a\n    b\n  c" } },
  { input: "hello world\n    b\n  c\n", value: "hello world\n    b\n  c" },
  { input: "-\n  hello world\n      b\n    c\n", value: ["hello world\n    b\n  c"] },
  { input: "a\n  \tb\n", value: { a: "\tb" } },
  { input: "\ta\nb\n", value: "\ta\nb" },
];
for (const fixture of relativeTextFixtures) {
  assert.doesNotThrow(() => parser.parse(tokenizeFixture(fixture)), fixture.input);
}

assert.throws(
  () => tokenizeFixture({ input: "\ta\n", value: "\ta" }),
  /tab outside comment or text block content/,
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

for (const source of ["x\u0001y", "# comment\u007f", "text\n  a\u000bb", "a\rb"]) {
  assert.throws(() => tokenizeLines(source), /raw control character/, JSON.stringify(source));
}
assert.doesNotThrow(() => tokenizeLines("x 1\r\n# a\tb\r\n"));

let count = 0;
let brackets = 0;
for (const path of ["../conformance/cases/", "../conformance/draft-0.10/"]) {
  const directory = new URL(path, import.meta.url);
  for (const file of readdirSync(directory).filter(name => name.endsWith(".json")).sort()) {
    const data = read(new URL(file, directory));
    const referenceFixtures = parseJson(data);
    for (const [index, fixture] of JSON.parse(data).entries()) {
      if (fixture.grammar?.startRule === "Document") {
        const { source, accept } = fixture.grammar;
        const parse = () => parser.parse(source + "\n");
        if (accept) assert.doesNotThrow(parse, fixture.name);
        else assert.throws(parse, parser.SyntaxError, fixture.name);
      }
      if (!Object.hasOwn(fixture, "value")) continue;
      assert.doesNotThrow(() => parser.parse(tokenizeFixture(fixture)), fixture.name);
      const reference = referenceFixtures[index];
      const schema = reference.get("schema") === "meta-light" ? metaLight() : reference.get("schema");
      const options = reference.get("options");
      const resolver = new Resolver(schema, options?.get("registry"), options?.get("draft"));
      new Decoder(fixture.input ?? fixture.text, resolver, false, (span, line) => {
        const startRule = "Container";
        assert.doesNotThrow(() => parser.parse(span, { startRule }), `${fixture.name}, line ${line}: ${span}`);
        brackets++;
      }).decode();
      count++;
    }
  }
}
assert.ok(count > 0);
assert.ok(brackets > 0, "the corpus did not exercise any bracketed values");
console.log(`Accepted ${count} successful Tacit fixtures and checked ${brackets} bracketed values`);
