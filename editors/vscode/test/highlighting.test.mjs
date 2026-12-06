import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import oniguruma from "vscode-oniguruma";
import textmate from "vscode-textmate";
import { compilePatterns, tokenizeTacit } from "../../../site/static/js/tacit-highlight.mjs";

const source = await readFile(new URL("../syntaxes/tacit.tmLanguage.json", import.meta.url), "utf8");
const manifest = JSON.parse(await readFile(new URL("../package.json", import.meta.url), "utf8"));
const grammar = JSON.parse(source);
const rules = compilePatterns(grammar);
const wasm = await readFile(new URL("../node_modules/vscode-oniguruma/release/onig.wasm", import.meta.url));
await oniguruma.loadWASM(Uint8Array.from(wasm).buffer);
const registry = new textmate.Registry({
  onigLib: Promise.resolve({
    createOnigScanner: patterns => new oniguruma.OnigScanner(patterns),
    createOnigString: text => new oniguruma.OnigString(text),
  }),
  loadGrammar: async scope => scope === grammar.scopeName ? textmate.parseRawGrammar(source, "tacit.tmLanguage.json") : null,
});
const editorGrammar = await registry.loadGrammar(manifest.contributes.grammars[0].scopeName);
const scopes = {
  "comment.line.number-sign.tacit": "comment",
  "entity.name.tag.tacit": "key",
  "keyword.control.schema.tacit": "header",
  "punctuation.definition.list.tacit": "marker",
  "punctuation.definition.container.tacit": "bracket",
  "punctuation.separator.key-value.tacit": "separator",
  "punctuation.separator.sequence.tacit": "separator",
  "string.quoted.double.tacit": "string",
};
const cases = [
  ["$schema person.schema.tacit", [["$schema", "header"]]],
  ["  # comment with x=y and \"quotes\"", [["# comment with x=y and \"quotes\"", "comment"]]],
  ['  $ref "#/$defs/line" # local', [["$ref", "key"], ['"#/$defs/line"', "string"], ["# local", "comment"]]],
  ["  - # list item", [["-", "marker"], ["# list item", "comment"]]],
  ["tags #rust #go # languages", [["tags", "key"], ["# languages", "comment"]]],
  ["note C #sharp", [["note", "key"]]],
  ["  #whole-line", [["#whole-line", "comment"]]],
  ["  - 42", [["-", "marker"]]],
  ["zip 10115", [["zip", "key"]]],
  ["straße 5", [["straße", "key"]]],
  ["größe: 10", [["größe:", "key"]]],
  ["cafe\u0301 open", [["cafe\u0301", "key"]]],
  ["𐐀rea 5", [["𐐀rea", "key"]]],
  ['"pt br" Olá', [['"pt br"', "key"]]],
  ['"pt br": Olá', [['"pt br":', "key"]]],
  ['"pt br"', [['"pt br"', "string"]]],
  ["qty: 1", [["qty:", "key"]]],
  ["名前 value", [["名前", "key"]]],
  ["2fa on", []],
  ["2024-01 ok", []],
  ['"2fa" enabled', [['"2fa"', "key"]]],
  ["@type value", []],
  ['"@type" value', [['"@type"', "key"]]],
  ["  -1  2", []],
  ['labels "pt br"=Olá', [["labels", "key"], ['"pt br"', "key"]]],
  ['note "a \\"quote\\" # value=x"', [["note", "key"], ['"a \\"quote\\" # value=x"', "string"]]],
  ['url=https://example.com/#part', [["url", "key"]]],
  ['tag "<em> & text"', [["tag", "key"], ['"<em> & text"', "string"]]],
  ["  - sku A", [["-", "marker"], ["sku", "key"]]],
  ['  - "pt br" Olá', [["-", "marker"], ['"pt br"', "key"]]],
  ["  - city: Berlin", [["-", "marker"], ["city:", "key"]]],
  ["  - city:", [["-", "marker"], ["city:", "key"]]],
  ["  - meta/core", [["-", "marker"]]],
  ["  - true", [["-", "marker"]]],
  ['  - "single item"', [["-", "marker"], ['"single item"', "string"]]],
  ["  - qty=2", [["-", "marker"], ["qty", "key"]]],
  ["  - 𐐀rea 5", [["-", "marker"], ["𐐀rea", "key"]]],
  ["  paths /bio=block", [["paths", "key"], ["/bio", "key"]]],
  ["address (10115, Berlin, country=DE)", [["address", "key"], ["(", "bracket"], [",", "separator"], [",", "separator"], ["country", "key"], ["=", "separator"], [")", "bracket"]]],
  ["data [{a: 1} {b: 2}]", [["data", "key"], ["[", "bracket"], ["{", "bracket"], ["a", "key"], [":", "separator"], ["}", "bracket"], ["{", "bracket"], ["b", "key"], [":", "separator"], ["}", "bracket"], ["]", "bracket"]]],
  ['data {"pt br": Olá zip: 10115}', [["data", "key"], ["{", "bracket"], ['"pt br"', "key"], [":", "separator"], ["zip", "key"], [":", "separator"], ["}", "bracket"]]],
  ['{zip : 10115, "city name"  : Berlin}', [["{", "bracket"], ["zip", "key"], [":", "separator"], [",", "separator"], ['"city name"', "key"], [":", "separator"], ["}", "bracket"]]],
  ["{url: https://example.com/?q=test&id=4, city: Berlin}", [["{", "bracket"], ["url", "key"], [":", "separator"], [",", "separator"], ["city", "key"], [":", "separator"], ["}", "bracket"]]],
  ['(point={lat: 1, lon: 2} label="(Berlin)")', [["(", "bracket"], ["point", "key"], ["=", "separator"], ["{", "bracket"], ["lat", "key"], [":", "separator"], [",", "separator"], ["lon", "key"], [":", "separator"], ["}", "bracket"], ["label", "key"], ["=", "separator"], ['"(Berlin)"', "string"], [")", "bracket"]]],
  ["url https://example.com/a(b)?q=test&id=4", [["url", "key"]]],
  ["(url=https://example.com/?q=test&id=4 country=DE)", [["(", "bracket"], ["url", "key"], ["=", "separator"], ["country", "key"], ["=", "separator"], [")", "bracket"]]],
  ["  url https://example.com/?q=test&id=4", [["url", "key"]]],
  ["url=https://example.com/?q=test&id=4", [["url", "key"]]],
  ["  links https://example.com/?q=test&id=4 title=Learn", [["links", "key"], ["title", "key"]]],
  ["  R&D=true ref#id=4 key?flag=on", [["R&D", "key"], ["ref#id", "key"], ["key?flag", "key"]]],
  ["data (R&D=true ref#id=4)", [["data", "key"], ["(", "bracket"], ["R&D", "key"], ["=", "separator"], ["ref#id", "key"], ["=", "separator"], [")", "bracket"]]],
  ["url //example.com/?q=test&id=4", [["url", "key"]]],
  ["url https://example.com/?q=test&id=4 R&D=true", [["url", "key"], ["R&D", "key"]]],
  ["    größe: 10", [["größe:", "key"]]],
  ['    "pt br" Olá', [['"pt br"', "key"]]],
  ["partial (", [["partial", "key"], ["(", "bracket"]]],
];

function expectedSpans(source, tokens) {
  let cursor = 0;
  return tokens.map(([text, style]) => {
    const start = source.indexOf(text, cursor);
    assert.ok(start >= cursor, `Missing expected token ${text}`);
    cursor = start + text.length;
    return { start, end: cursor, text, style };
  });
}

function webSpans(source) {
  let offset = 0;
  const tokens = [...tokenizeTacit(source, rules)];
  assert.equal(tokens.map(token => token.text).join(""), source);
  return tokens.flatMap(({ text, style }) => {
    const start = offset;
    offset += text.length;
    return style ? [{ start, end: offset, text, style }] : [];
  });
}

function editorSpans(line, tokens = editorGrammar.tokenizeLine(line).tokens) {
  return tokens.flatMap(token => {
    const style = scopes[token.scopes.at(-1)];
    const { startIndex: start, endIndex: end } = token;
    return style ? [{ start, end, text: line.slice(start, end), style }] : [];
  });
}

for (const [line, tokens] of cases) {
  test(line.trim(), () => {
    const expected = expectedSpans(line, tokens);
    assert.deepEqual(webSpans(line), expected);
    assert.deepEqual(editorSpans(line), expected);
  });
}

test("line boundaries do not change spans in either engine", () => {
  const multiline = cases.map(([line]) => line).join("\r\n") + "\r\n";
  let offset = 0;
  const expected = cases.flatMap(([line, tokens]) => {
    const spans = expectedSpans(line, tokens).map(token => ({
      ...token, start: token.start + offset, end: token.end + offset,
    }));
    offset += line.length + 2;
    return spans;
  });
  assert.deepEqual(webSpans(multiline), expected);

  let stack;
  offset = 0;
  const editor = cases.flatMap(([line]) => {
    const result = editorGrammar.tokenizeLine(line, stack);
    stack = result.ruleStack;
    const spans = editorSpans(line, result.tokens).map(token => ({
      ...token, start: token.start + offset, end: token.end + offset,
    }));
    offset += line.length + 2;
    return spans;
  });
  assert.deepEqual(editor, expected);
});

test("container scopes carry across physical lines", () => {
  const multiline = [
    ["address (", [["address", "key"], ["(", "bracket"]]],
    ["  10115,", [[",", "separator"]]],
    ["# address comment", [["# address comment", "comment"]]],
    ["  Berlin, # city", [[",", "separator"], ["# city", "comment"]]],
    ["  geo={", [["geo", "key"], ["=", "separator"], ["{", "bracket"]]],
    ["    lat: 52.53, lon: 13.38", [["lat", "key"], [":", "separator"], [",", "separator"], ["lon", "key"], [":", "separator"]]],
    ["  }", [["}", "bracket"]]],
    [")", [[")", "bracket"]]],
    ["age 34", [["age", "key"]]],
  ];
  let stack;
  let offset = 0;
  const expected = [];
  for (const [line, tokens] of multiline) {
    const actual = editorGrammar.tokenizeLine(line, stack);
    stack = actual.ruleStack;
    const spans = expectedSpans(line, tokens);
    assert.deepEqual(editorSpans(line, actual.tokens), spans);
    expected.push(...spans.map(span => ({ ...span, start: span.start + offset, end: span.end + offset })));
    offset += line.length + 1;
  }
  assert.deepEqual(webSpans(multiline.map(([line]) => line).join("\n")), expected);
});

test("capture scopes are ordered and non-overlapping", () => {
  const multiline = cases.map(([line]) => line).join("\r\n");
  for (const { pattern, captures } of rules.root) {
    const scoped = captures.filter(([, style]) => style);
    const exercised = new Set();
    for (const match of multiline.matchAll(new RegExp(pattern))) {
      const [matchStart, matchEnd] = match.indices[0];
      let previousEnd = matchStart;
      for (const [group] of scoped) {
        const range = match.indices[group];
        if (!range) continue;
        const [start, end] = range;
        assert.ok(start >= previousEnd && end <= matchEnd,
          `Unordered or overlapping capture ${group} in ${pattern}`);
        previousEnd = end;
        exercised.add(group);
      }
    }
    assert.deepEqual(exercised, new Set(scoped.map(([group]) => group)),
      `Add input covering all scoped captures in ${pattern}`);
  }
});

test("indentation defaults apply only to Tacit", () => {
  assert.deepEqual(manifest.contributes.configurationDefaults, {
    "[tacit]": {
      "editor.tabSize": 2,
      "editor.insertSpaces": true,
    },
  });
});
