import assert from "node:assert/strict";
import test from "node:test";
import { createPlayground } from "../dist/playground.js";
import { readFileSync } from "node:fs";
import { FormatConfig, parseJson } from "../dist/codec.js";
import { metaLight } from "../dist/schema-files.js";

const readable = new FormatConfig(parseJson(readFileSync(
  new URL("../../../examples/readable.format.json", import.meta.url), "utf8",
)));
const run = createPlayground(readable, metaLight());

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

test("Tacit schema shorthand drives every playground operation", () => {
  const request = {
    ...defaults, schemaSyntax: "tacit", schema: "type object\nproperties\n  score: number\n",
  };
  const doc = "score 9007199254740993\n";
  const encoded = run({ ...request, mode: "encode", input: '{"score":9007199254740993}' });
  assert.equal(encoded, doc);
  assert.equal(run({ ...request, mode: "format", input: "# keep\n" + doc }), "# keep\n" + doc);
  assert.equal(run({ ...request, mode: "decode", input: doc }), '{\n  "score": 9007199254740993\n}\n');
  assert.throws(() => run({ ...request, mode: "decode", input: "score nope\n" }), /line 1/);
  assert.throws(() => run({
    ...request, mode: "decode", schema: "properties\n  score: strng minimum=1\n", input: doc,
  }), /Schema:.*line 2/i);
});

test("schema changes invalidate the playground schema cache", () => {
  const request = { ...defaults, mode: "decode", schemaSyntax: "tacit", schema: "type object\nproperties\n  score: number\n" };
  assert.match(run({ ...request, input: "score 1\n" }), /"score": 1/);
  assert.throws(() => run({ ...request, schemaSyntax: "json", input: "score 2\n" }), /Schema:/);
  assert.match(run({ ...request, input: "score 2\n" }), /"score": 2/);
  assert.match(run({ ...request, schema: request.schema.replace("number", "string"), input: "score 2\n" }), /"score": "2"/);
});

test("schema comments are added without losing or duplicating existing comments", () => {
  const request = {
    ...defaults, mode: "format", preset: "readable", comments: true,
    schema: '{"type":"object","title":"Person","properties":{"name":{"type":"string","description":"Full name"}}}',
    input: "$schema person.schema.tacit\n# local note\nname Anna\n",
  };
  const formatted = run(request);
  assert.match(formatted, /^\$schema person.schema.tacit\n# Person\n/);
  assert.match(formatted, /# Full name\n# local note\nname Anna\n$/);
  assert.equal(run({ ...request, input: formatted }), formatted);
  assert.equal(run({ ...request, mode: "encode", input: '{"name":"Anna"}' }), "# Person\n# Full name\nname Anna\n");
});
