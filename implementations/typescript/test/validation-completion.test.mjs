import assert from "node:assert/strict";
import test from "node:test";
import { FormatConfig, parseJson, validate } from "../dist/index.js";
import { createPlayground } from "../dist/playground.js";

const definition = JSON.stringify({
  type: "object",
  required: ["status"],
  properties: { status: { enum: ["new", "in review"] }, address: { $ref: "#/$defs/address" } },
  $defs: { address: { type: "object", properties: { zip: { type: "string", pattern: "^\\d{5}$" } } } },
});
const playground = createPlayground(new FormatConfig(new Map()), true);
const request = { mode: "decode", schema: definition, preset: "readable", tables: false };

test("validation checks enum, references, patterns and required fields", () => {
  const schema = parseJson(definition);
  assert.deepEqual(validate(parseJson('{"status":"open","address":{"zip":"bad"}}'), schema).map(x => x.path), ["/status", "/address/zip"]);
  assert.match(validate(parseJson("{}"), schema)[0].message, /required/);
  assert.deepEqual(validate(parseJson('{"status":"new","address":{"zip":"01219"}}'), schema), []);
});

test("validation compares exact numbers and JSON enum values", () => {
  const bound = parseJson('{"minimum":9007199254740993}');
  assert.equal(validate(parseJson("9007199254740992"), bound).length, 1);
  assert.deepEqual(validate(parseJson("9007199254740993.0"), bound), []);
  const enumeration = parseJson('{"enum":[{"a":1e400,"b":-0}]}');
  assert.deepEqual(validate(parseJson('{"b":0,"a":10e399}'), enumeration), []);
  assert.equal(validate(parseJson('{"b":0,"a":9e399}'), enumeration).length, 1);
});

test("Playground validation is opt-in and reports paths", () => {
  assert.match(playground({ ...request, input: "status open\n" }), /open/);
  assert.throws(() => playground({ ...request, input: "status open\n", validate: true }), /\/status: must match an enum value/);
  assert.throws(() => playground({ ...request, mode: "encode", input: '{"status":"new","address":{"zip":"bad"}}', validate: true }), /\/address\/zip/);
});

test("completion works on incomplete keys and enum values with local references", () => {
  const suggest = input => playground.complete({ ...request, input }, input.length);
  assert.deepEqual(suggest("st"), [{ label: "status", text: "status ", start: 0, end: 2 }]);
  assert.deepEqual(suggest("address\n  z").map(x => x.text), ["zip "]);
  assert.deepEqual(suggest("status in"), [{ label: '"in review"', text: "in review", start: 7, end: 9 }]);
  assert.deepEqual(suggest("# st"), []);
});

test("completion edits only the active packed assignment", () => {
  const input = 'status=n address=unchanged';
  const [candidate] = playground.complete({ ...request, input }, "status=n".length);
  assert.deepEqual(candidate, { label: '"new"', text: "new", start: 7, end: 8 });
  assert.equal(input.slice(0, candidate.start) + candidate.text + input.slice(candidate.end), "status=new address=unchanged");
  const second = 'address=unchanged st';
  assert.deepEqual(playground.complete({ ...request, input: second }, second.length).map(x => x.text), ["status="]);
});

const structured = JSON.stringify({
  type: "object",
  properties: {
    address: {
      type: "object", "x-tacit-positional": ["zip", "city"],
      properties: { zip: { enum: ["10115"] }, city: { enum: ["New York", "Berlin"] }, state: { enum: ["active"] } },
    },
    orders: {
      type: "array", items: { type: "object", properties: { id: { type: "integer" }, status: { enum: ["new", "in review"] }, note: { type: "string" } } },
    },
  },
});

test("completion uses positional order and named continuations", () => {
  const suggest = input => playground.complete({ ...request, schema: structured, preset: "compact-positional", input }, input.length);
  assert.deepEqual(suggest("address 10").map(x => x.text), ["10115"]);
  assert.deepEqual(suggest("address 10115 N").map(x => x.text), ['"New York"']);
  assert.deepEqual(suggest("address 10115 Berlin st").map(x => x.text), ["state="]);
  assert.deepEqual(suggest("address zip=10115 city=N").map(x => x.text), ['"New York"']);
  assert.deepEqual(suggest("address 10115 state=a").map(x => x.text), ["active"]);
});

test("completion maps table cells to schema properties and suggests column headings", () => {
  const suggest = (input, cursor = input.length) => playground.complete({ ...request, schema: structured, tables: true, input }, cursor);
  const input = "orders\n  id  status\n  1   in rev\n  2   new";
  const cursor = input.indexOf("rev") + 1;
  const [candidate] = suggest(input, cursor);
  assert.equal(candidate.text, "in review");
  assert.equal(input.slice(0, candidate.start) + candidate.text + input.slice(candidate.end),
    "orders\n  id  status\n  1   in review\n  2   new");
  assert.deepEqual(suggest("orders\n  id  st").map(x => x.text), ["status  "]);
  const nested = "orders\n  id  status\n  1 in\n    note details";
  assert.deepEqual(suggest(nested, nested.indexOf("in") + 2).map(x => x.text), ['"in review"']);
  assert.deepEqual(suggest("orders\n  id  status\n  1 new\n    no").map(x => x.text), ["note "]);
});
