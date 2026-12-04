import assert from "node:assert/strict";
import test from "node:test";
import { runPlayground } from "../dist/playground.js";
import { readFileSync } from "node:fs";
import { FormatConfig, parseJson } from "../dist/codec.js";

const readable = new FormatConfig(parseJson(readFileSync(
  new URL("../../../examples/readable.format.json", import.meta.url), "utf8",
)));
const run = request => runPlayground(request, readable);

const schema = '{"type":"object","properties":{"name":{"type":"string"},"score":{"type":"number"}}}';
const defaults = { schema, preset: "compact", tables: false };
const json = '{"name":"Anna Schmidt","score":9007199254740993}';

test("the playground converts both ways without losing numeric precision", () => {
  const encoded = run({ ...defaults, mode: "encode", input: json });
  assert.equal(encoded, 'name="Anna Schmidt" score=9007199254740993\n');
  const output = run({ ...defaults, mode: "decode", input: encoded });
  assert.equal(output, '{\n  "name": "Anna Schmidt",\n  "score": 9007199254740993\n}\n');
});

test("formatting uses the supplied schema and preserves comments and headers", () => {
  assert.equal(run({
    ...defaults, preset: "default", mode: "format",
    input: "$schema https://example.test/person\n# example\nname: Anna Schmidt\n",
  }), "$schema https://example.test/person\n# example\nname Anna Schmidt\n");
});

test("the playground reports schema and document errors", () => {
  assert.throws(() => run({ ...defaults, mode: "encode", schema: "[]", input: "{}" }), /Schema:/);
  assert.throws(() => run({ ...defaults, mode: "format", input: "score nope\n" }), /line 1/);
});


test("the readable preset keeps root fields unpacked", () => {
  const output = run({ ...defaults, preset: "readable", mode: "encode", input: json });
  assert.equal(output, "name Anna Schmidt\nscore 9007199254740993\n");
});
