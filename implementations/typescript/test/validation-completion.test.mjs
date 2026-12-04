import assert from "node:assert/strict";
import test from "node:test";
import { FormatConfig, parseJson, validate, validationCoverage } from "../dist/index.js";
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
  const decoded = playground.inspect({ ...request, input: "status open\n", validate: true });
  assert.match(decoded.result, /open/);
  assert.deepEqual(decoded.validation.issues, [{ path: "/status", message: "must match an enum value" }]);
  const encoded = playground.inspect({
    ...request, mode: "encode", input: '{"status":"new","address":{"zip":"bad"}}', validate: true,
  });
  assert.match(encoded.result, /zip bad/);
  assert.equal(encoded.validation.issues[0].path, "/address/zip");
});

test("completion works on incomplete keys and enum values with local references", () => {
  const suggest = input => playground.complete({ ...request, input }, input.length);
  assert.deepEqual(suggest("st"), [{ label: "status", text: "status ", start: 0, end: 2 }]);
  assert.deepEqual(suggest("address\n  z").map(x => x.text), ["zip "]);
  assert.deepEqual(suggest("status in"), [{ label: '"in review"', text: "in review", start: 7, end: 9 }]);
  assert.deepEqual(suggest("# st"), []);
  assert.deepEqual(suggest('"sta').map(x => x.text), ['"status" ']);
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
  assert.deepEqual(suggest("address 10115 Berlin\n  state active\n  ").map(x => x.label), []);
  assert.deepEqual(suggest('address 10115 "New York" state=active\n  ').map(x => x.label), []);
  assert.deepEqual(suggest("address 10115\n  ").map(x => x.label), ["city", "state"]);
  assert.deepEqual(suggest("address zip=10115 city=Berlin\n  ").map(x => x.label), ["state"]);
});

test("completion skips fields already supplied in the same object", () => {
  const schema = JSON.stringify({ type: "object", properties: {
    age: { type: "integer" }, active: { type: "boolean" },
    address: { type: "object", properties: { age: { type: "integer" } } },
  } });
  const suggest = input => playground.complete({ ...request, schema, input }, input.length).map(x => x.label);
  assert.deepEqual(suggest("age 34\naddress\n  age 32\na"), ["active"]);
  assert.deepEqual(suggest("age=34\na"), ["active", "address"]);
  assert.deepEqual(suggest("age 34\naddress\n  a"), ["age"]);
  assert.deepEqual(suggest("age 34\naddress\n  age 32\nactive t"), ["true"]);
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

test("validation checks the reviewed assertions", () => {
  const cases = [
    [5, { not: { type: "integer" } }, /not/],
    [7, { multipleOf: 2 }, /multipleOf/],
    [{ a: 1 }, { if: { required: ["a"] }, then: { required: ["b"] } }, /required/],
    [{}, { if: { required: ["a"] }, else: { required: ["b"] } }, /required/],
    [[1, 2], { contains: { type: "string" } }, /too few/],
    [[1, 2], { contains: { type: "integer" }, maxContains: 1 }, /too many/],
    [{ a: 1 }, { dependentRequired: { a: ["b"] } }, /requires/],
    [{ a: 1 }, { dependentSchemas: { a: { required: ["b"] } } }, /required/],
    [{ x: 1 }, { propertyNames: { pattern: "^a" } }, /pattern/],
  ];
  for (const [data, schema, error] of cases) {
    const issues = validate(parseJson(JSON.stringify(data)), parseJson(JSON.stringify(schema)));
    assert.match(issues[0]?.message ?? "", error);
  }
  assert.deepEqual(validate(parseJson("1e400"), parseJson('{"multipleOf":0.0005}')), []);
  assert.equal(validate(parseJson("0.30000000000000001"), parseJson('{"multipleOf":0.1}')).length, 1);
  assert.deepEqual(validate(parseJson("[1,2]"), parseJson('{"contains":{"type":"string"},"minContains":0}')), []);
});

test("validation reports unchecked rules and avoids false negatives inside negations", () => {
  const schema = parseJson('{"not":{"format":"email"},"allOf":[{"$ref":"urn:remote"}],"unevaluatedProperties":false,"default":{"bogus":true}}');
  assert.deepEqual(validationCoverage(schema), ["$ref urn:remote", "format", "unevaluatedProperties"]);
  assert.deepEqual(validate(parseJson('"example"'), schema), []);
  const checked = playground.inspect({
    ...request, schema: '{"properties":{"status":{"type":"string","format":"email"}}}', input: "status open", validate: true,
  });
  assert.deepEqual(checked.validation, { issues: [], unchecked: ["format"] });
});
