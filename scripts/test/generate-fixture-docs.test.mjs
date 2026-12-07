import assert from "node:assert/strict";
import { test } from "node:test";
import { renderCases, visible } from "../generate-fixture-docs.ts";

test("distinguishes significant spacing, controls and absent final LF", () => {
  assert.equal(visible("  a  b \t\r\n\u00a0\u0001\u200b\ud800"), "␠␠a␠␠b ␉␍\n⍽[U+0001][U+200B][U+D800]⏎̸");
  assert.equal(visible("a b \r\n"), "a b␠␍");
  assert.equal(visible("😀\n\n"), "😀\n");
  assert.equal(visible(""), "⏎̸");
});

test("renders diagnostics, options and Core output", () => {
  const page = renderCases("sample", [
    { name: "First", diagnostic: { kind: "syntax", line: 2, column: 5 }, options: { mode: "a|b" } },
    { name: "Second", diagnostic: { kind: "type", line: 7 }, baseText: "  a\n", baseTextReason: "Uses Core." },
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
