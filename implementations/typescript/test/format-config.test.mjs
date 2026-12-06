import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { decode, encode, FormatConfig, format, loadFormatConfig, parseJson, stringifyJson } from "../dist/index.js";

const read = file => readFileSync(new URL("../../../examples/" + file, import.meta.url), "utf8");
const config = value => new FormatConfig(parseJson(JSON.stringify(value)));

test("person sidecar selects layouts independently across fields", () => {
  const formatConfig = new FormatConfig(parseJson(read("person.format.json")));
  const schema = parseJson(read("person.schema.json"));
  const value = parseJson(read("person.json"));
  const output = encode(value, schema, { formatConfig });
  assert.match(output, /orders\n  id  total  note\n  1   19\.9   "gift wrap"\n    items/);
  assert.match(output, /points\n  sku +qty\n  X-1 +10\n  "Y 2" +3/);
  assert.match(output, /matrix\n  1  2  3\n  4  5  6/);
  assert.equal(stringifyJson(decode(output, schema)), stringifyJson(value));
  assert.equal(format(output, schema, { formatConfig }), output);
});

test("supports exact escaped pointers and explicit key and assignment separators", () => {
  const schema = parseJson('{"type":"object","properties":{"a/b~c":{"type":"object"},"items":{"type":"array"}}}');
  const value = parseJson('{"a/b~c":{"name":"Old Town","id":2},"items":[],"extra":[]}');
  const formatConfig = config({
    defaults: { assignmentSeparator: "equals", keyColon: "prefer", emptyCollections: "implicit-when-safe" },
    paths: { "/a~1b~0c": "inline" },
  });
  const result = 'a/b~c: name="Old Town" id=2\nitems:\nextra: []\n';
  assert.equal(encode(value, schema, { formatConfig }), result);
  assert.equal(stringifyJson(decode(result, schema)), stringifyJson(value));
});

test("path styles beat profile defaults and preserve an ineligible table as groups", () => {
  const schema = parseJson('{"type":"array","items":{"type":"object","properties":{"tags":{"type":"array","items":{"type":"string"}}}}}');
  const value = parseJson('[{"id":1,"tags":["one","two"]},{"id":2,"tags":["one"]}]');
  const formatConfig = config({ profile: "compact", paths: { "": "table", "/0/tags": "block" } });
  const result = encode(value, schema, { formatConfig, markers: true });
  assert.match(result, /^id 1\ntags\n  one\n  two\n\nid 2\ntags one\n$/);
  assert.equal(stringifyJson(decode(result, schema)), stringifyJson(value));
});

test("reports invalid pointers, layouts and preference values", () => {
  assert.throws(() => config({ paths: { "/a~2": "rows" } }), /invalid JSON Pointer/);
  assert.throws(() => config({ paths: { "/a": "abbreviate" } }), /invalid layout/);
  assert.throws(() => config({ defaults: { keyColon: true } }), /keyColon must be one of/);
  assert.throws(() => config({ omitNulls: true }), /unknown root key/);
  assert.equal(loadFormatConfig(fileURLToPath(new URL("../../../examples/person.format.json", import.meta.url))).profile, "compact");
});

test("schema hints are opt-in and sidecars override only specified settings", () => {
  const schema = parseJson('{"type":"object","properties":{"a":{"type":"object"},"items":{"type":"array"}},"x-tacit-format":{"profile":"compact","defaults":{"keyColon":"prefer","assignmentSeparator":"equals"},"paths":{"/a":"inline"}}}');
  const value = parseJson('{"a":{"first":1,"second":2},"items":[]}');
  assert.equal(encode(value, schema), "a\n  first 1\n  second 2\nitems\n");
  assert.equal(encode(value, schema, { schemaFormat: true }), "a: first=1 second=2\nitems: []\n");
  const sidecar = config({ defaults: { emptyCollections: "implicit-when-safe" }, paths: { "/a": "block" } });
  assert.equal(encode(value, schema, { schemaFormat: true, formatConfig: sidecar }), "a:\n  first: 1\n  second: 2\nitems:\n");
});

test("keyColon maps marks keys that the schema does not declare", () => {
  const schema = parseJson('{"type":"object","properties":{"shop":{"type":"string"},"names":{"type":"object","additionalProperties":{"type":"string"}}}}');
  const value = parseJson('{"shop":"Nordlicht","names":{"de":"Jacke","en":"Jacket"}}');
  const formatConfig = config({ defaults: { keyColon: "maps" } });
  const result = "shop Nordlicht\nnames\n  de: Jacke\n  en: Jacket\n";
  assert.equal(encode(value, schema, { formatConfig }), result);
  assert.equal(stringifyJson(decode(result, schema)), stringifyJson(value));
});

test("record-only packing preserves root key lines and measures width in code points", () => {
  const schema = parseJson('{"type":"object","properties":{"a":{"type":"string"},"b":{"type":"integer"},"rows":{"type":"array","items":{"type":"object","properties":{"a":{"type":"string"},"b":{"type":"integer"}}}}}}');
  const data = parseJson('{"a":"Hello world","b":1,"rows":[{"a":"😀","b":2},{"a":"😀😀","b":3}]}');
  const formatConfig = config({ profile: "compact", defaults: { packing: "records", lineWidth: 9 } });
  const result = 'a Hello world\nb 1\nrows\n  a=😀 b=2\n\n  a 😀😀\n  b 3\n';
  assert.equal(encode(data, schema, { formatConfig }), result);
  assert.equal(stringifyJson(decode(result, schema)), stringifyJson(data));
  assert.equal(format(result, schema, { formatConfig }), result);
  assert.throws(() => config({ defaults: { lineWidth: 0 } }), /positive integer/);
});

test("nested positional settings are validated only when schema formatting is enabled", () => {
  const value = parseJson('{"one":{"a":"x","b":"y"}}');
  const input = "one x y\n";
  const cases = [
    [{ tables: true }, /unknown nested x-tacit-format key "tables"/],
    [{ defaults: { bogus: 1 } }, /unknown nested x-tacit-format defaults key "bogus"/],
    [{ positional: "yes" }, /positional must be a boolean/],
    [{ defaults: { positionalSeparator: "invalid" } }, /positionalSeparator must be one of/],
    [{ positional: true, defaults: {} }, /must use either direct settings or defaults/],
  ];
  for (const [hint, error] of cases) {
    const schema = parseJson(JSON.stringify({ type: "object", properties: {
      one: { type: "object", properties: { a: { type: "string" }, b: { type: "string" } },
        "x-tacit-positional": ["a", "b"], "x-tacit-format": hint },
    } }));
    assert.equal(stringifyJson(decode(input, schema)), stringifyJson(value));
    assert.equal(encode(value, schema), "one\n  a x\n  b y\n");
    assert.throws(() => encode(value, schema, { schemaFormat: true }), error);
    assert.throws(() => format(input, schema, { schemaFormat: true }), error);
  }
});

test("invalid reused positional hints identify the data path and skip unused schemas", () => {
  const schema = parseJson(JSON.stringify({
    type: "object",
    properties: {
      unused: { $ref: "#/$defs/position" },
      "a/~": { type: "array", items: { allOf: [{ $ref: "#/$defs/position" }] } },
    },
    $defs: { position: { type: "object", "x-tacit-format": { positionalSeparator: "invalid" } } },
  }));
  const options = { schemaFormat: true };
  const error = /positionalSeparator must be one of auto, space, comma at data JSON Pointer "\/a~1~0\/0"/;
  const data = parseJson('{"a/~":[{}]}');
  const empty = parseJson('{"a/~":[]}');
  assert.equal(encode(empty, schema, options), encode(empty, schema));
  assert.doesNotThrow(() => encode(data, schema));
  assert.throws(() => encode(data, schema, options), error);
  assert.throws(() => format('{"a/~": [{}]}', schema, options), error);
});
