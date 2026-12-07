import assert from "node:assert/strict";
import { test } from "node:test";
import { parseJson, parseJsonForDisplay } from "../../implementations/typescript/src/json.ts";
import { renderCases, visible } from "../generate-fixture-docs.ts";

test("distinguishes significant spacing, controls and absent final LF", () => {
  assert.equal(visible("  a  b \t\r\n\u00a0\u0001\u200b\ud800"), "␠␠a␠␠b ␉␍\n⍽[U+0001][U+200B][U+D800]⏎̸");
  assert.equal(visible("a b \r\n"), "a b␠␍");
  assert.equal(visible("😀\n\n"), "😀\n");
  assert.equal(visible(""), "⏎̸");
});

test("renders diagnostics, options and Core output", () => {
  const page = renderCases("sample", [
    { name: "First", diagnostic: parseJson('{"kind":"syntax","line":2,"column":5}'), options: new Map([["mode", "a|b"]]) },
    { name: "Second", diagnostic: parseJson('{"kind":"type","line":7}'), baseText: "  a\n", baseTextReason: "Uses Core." },
  ], "conformance/cases/sample.json");
  assert.match(page, /syntax, line 2, column 5/);
  assert.match(page, /type, line 7`/);
  assert.match(page, /a\\\|b/);
  assert.match(page, /\*\*Core output\*\*\n\n```tacit\n␠␠a\n```/);
  assert.match(page, /Uses Core\./);
});

test("uses a longer fence when Tacit contains backticks", () => {
  const page = renderCases("sample", [{ name: "A", input: "```\n## looks like a heading\n" }], "conformance/cases/sample.json");
  assert.match(page, /````tacit\n```\n## looks like a heading\n````/);
});

test("rejects duplicate stable anchors", () => {
  assert.throws(() => renderCases("sample", [{ name: "A case" }, { name: "A case!" }], "sample.json"), /duplicate.*a-case/);
});


test("preserves source key order, numeric spelling and lone surrogates", () => {
  const fixture = Object.fromEntries(parseJsonForDisplay(
    String.raw`{"name":"Ordered","input":"a \ud800","value":{"2":1.0,"1":900719925474099300001}}`));
  const page = renderCases("sample", [fixture], "conformance/cases/sample.json");
  assert.match(page, /"2": 1\.0,\n  "1": 900719925474099300001/);
  assert.match(page, /a \[U\+D800\]⏎̸/);
});

test("escapes invisible characters in JSON keys and values", () => {
  const invisibles = "\u007f\u0085\u00a0\u180e\u2028\ufeff\u{e0100}";
  const value = new Map([[invisibles, "visible " + invisibles]]);
  const page = renderCases("sample", [{ name: "One", value }], "conformance/cases/sample.json");
  const block = /```json\n([\s\S]*?)\n```/.exec(page)[1];
  assert.ok([...invisibles].every(character => !block.includes(character)));
  assert.match(block, /\\u007f\\u0085\\u00a0\\u180e\\u2028\\ufeff\\udb40\\udd00/);
  assert.deepEqual(JSON.parse(block), Object.fromEntries(value));
  assert.match(page, /\n1 case ·/);
});
