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
  "string.quoted.double.tacit": "string",
};
const cases = [
  ["$schema person.schema.tacit", [["$schema", "header"]]],
  ["  # comment with x=y and \"quotes\"", [["# comment with x=y and \"quotes\"", "comment"]]],
  ["  $ref #/$defs/line", [["$ref", "key"]]],
  ["  - #/$defs/line", [["-", "marker"]]],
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
  ["@type value", []],
  ['"@type" value', [['"@type"', "key"]]],
  ["  -1  2", []],
  ['labels "pt br"=Olá', [["labels", "key"], ['"pt br"', "key"]]],
  ['note "a \\"quote\\" # value=x"', [["note", "key"], ['"a \\"quote\\" # value=x"', "string"]]],
  ['url=https://example.com/#part', [["url", "key"]]],
  ['tag "<em> & text"', [["tag", "key"], ['"<em> & text"', "string"]]],
];

for (const [line, expected] of cases) {
  test(line.trim(), () => {
    const web = [...tokenizeTacit(line, rules)];
    assert.equal(web.map(token => token.text).join(""), line);
    assert.deepEqual(web.filter(token => token.style).map(token => [token.text.trim(), token.style]), expected);
    const editor = editorGrammar.tokenizeLine(line).tokens.flatMap(token => {
      const style = scopes[token.scopes.at(-1)];
      return style ? [[line.slice(token.startIndex, token.endIndex).trim(), style]] : [];
    });
    assert.deepEqual(editor, expected);
  });
}

test("line boundaries do not change the result", () => {
  const multiline = cases.map(([line]) => line).join("\r\n") + "\r\n";
  const tokens = [...tokenizeTacit(multiline, rules)];
  assert.equal(tokens.map(token => token.text).join(""), multiline);
  assert.deepEqual(tokens.filter(token => token.style).map(token => [token.text.trim(), token.style]),
    cases.flatMap(([, expected]) => expected));
});
