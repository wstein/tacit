import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { decode, displayWidth, encode, parseJson, stringifyJson, TacitError, validate } from "../dist/index.js";

const normalize = text => stringifyJson(parseJson(text));
const schema = parseJson('{"type":"object","properties":{"$schema":{"type":"string"}}}');

test("JSON parsing preserves numeric spellings, digit-key order and own keys", () => {
  const json = '{"2":1.0,"1":-0,"__proto__":900719925474099300001,"huge":1e999,"tiny":0.1e-999}';
  assert.equal(stringifyJson(parseJson(json)), json);
  assert.throws(() => parseJson('{"a":1,"a":2}'), SyntaxError);
  assert.throws(() => parseJson("[1,]"), SyntaxError);
});

test("rejects unpaired UTF-16 code units at the codec boundary", () => {
  for (const surrogate of ["\ud800", "\udc00"]) {
    assert.throws(() => decode("note " + surrogate + "\n"), /line 1: unpaired Unicode surrogate/);
    assert.throws(() => encode(new Map([[surrogate, "value"]])), /unpaired Unicode surrogate/);
    assert.throws(() => encode(new Map([["name", surrogate]])), /unpaired Unicode surrogate/);
    assert.throws(() => stringifyJson(surrogate), /unpaired Unicode surrogate/);
    assert.throws(() => parseJson(JSON.stringify(surrogate)), /unpaired Unicode surrogate/);
  }
  assert.equal(encode("😀", parseJson('{"type":"string"}')), "😀\n");
});

test("rejects unpaired surrogates in generated schema comments", () => {
  const titleSchema = new Map([["type", "string"], ["title", "\ud800"]]);
  const checkError = error => error instanceof TacitError && /unpaired Unicode surrogate/.test(error.message);
  assert.throws(() => encode("value", titleSchema, { comments: true }), checkError);
  assert.equal(encode("value", titleSchema), "value\n");

  const tableSchema = parseJson('{"type":"array","items":{"type":"object","properties":{"name":{"type":"string"},"place":{"type":"string"}}}}');
  const column = tableSchema.get("items").get("properties").get("name");
  const rows = parseJson('[{"name":"Anna","place":"Berlin"}]');
  column.set("description", "Person 😀");
  assert.match(encode(rows, tableSchema, { comments: true, tables: true }), /^# name: Person 😀\n/);
  column.set("description", "Person \udc00");
  assert.throws(() => encode(rows, tableSchema, { comments: true, tables: true }), checkError);
});

test("uses ECMAScript anchors in patternProperties", () => {
  const pattern = parseJson('{"type":"object","patternProperties":{"^tag$":{"type":"integer"}}}');
  assert.equal(stringifyJson(decode('tag 42\n"tag\\nextra" hello\n', pattern)), '{"tag":42,"tag\\nextra":"hello"}');
});

test("keeps integral floats and rejects fractional tokens under integer", () => {
  const integer = parseJson('{"type":"integer"}');
  const json = "900719925474099300001.0";
  assert.equal(encode(parseJson(json), integer), json + "\n");
  assert.equal(stringifyJson(decode(json, integer)), json);
  assert.throws(() => decode("$schema integer.schema.tacit\n1e-999", integer), /line 2: .*not a valid integer/);
});

test("quotes schema data when a header would otherwise consume it", () => {
  assert.equal(stringifyJson(decode("$schema local.json\n", schema)), '{"$schema":"local.json"}');
  assert.equal(encode(parseJson('{"$schema":"local.json"}')), '"$schema" local.json\n');
});

test("row separators strip only ASCII spaces", () => {
  const rows = parseJson('{"type":"array","items":{"type":"array","items":{"type":"string"}}}');
  assert.throws(() => decode("A   \vB  \fC  \rD\n", rows), /U\+000B/);
  assert.deepEqual(decode('A   "\\u000bB"  "\\fC"  "\\rD"\n', rows), [["A", "\vB", "\fC", "\rD"]]);
});

test("keeps key order when rows would require different table column orders", () => {
  const schema = parseJson('{"type":"array","items":{"type":"object"}}');
  const json = '[{"2":1,"1":2},{"1":3,"2":4}]';
  const text = encode(parseJson(json), schema, { tables: true });
  assert.equal(text, "2 1\n1 2\n\n1 3\n2 4\n");
  assert.equal(stringifyJson(decode(text, schema)), json);
});

test("display width follows Unicode grapheme boundaries", () => {
  assert.equal(displayWidth("東京"), 4);
  assert.equal(displayWidth("Ko\u0308ln"), 4);
  assert.equal(displayWidth("👩‍💻"), 2);
  assert.equal(displayWidth("1️⃣"), 2);
});

test("CLI reproduces both compact person examples and resolves their schema headers", () => {
  const run = (...args) => execFileSync(process.execPath, ["dist/cli.js", ...args], { encoding: "utf8" });
  const dir = "../../examples/";
  const source = normalize(readFileSync(dir + "person.json", "utf8"));
  assert.equal(normalize(run("decode", dir + "person.schema.tacit")),
    normalize(readFileSync(dir + "person.schema.json", "utf8")));
  for (const [variant, layout] of [["a", []], ["b", ["--tables", "--positional"]]]) {
    const file = dir + `person.${variant}.tacit`;
    const text = run("encode", dir + "person.schema.tacit", dir + "person.json",
      "--header", "person.schema.tacit", "--compact", ...layout);
    assert.equal(text, readFileSync(file, "utf8"));
    assert.equal(normalize(run("decode", file)), source);
  }
});

test("the Person schema rejects invalid fields at every object level", () => {
  const schema = parseJson(readFileSync("../../examples/person.schema.json", "utf8"));
  const person = parseJson(readFileSync("../../examples/person.json", "utf8"));
  const labels = person.get("labels");
  labels.set("es", "Hola");
  labels.set("pt-BR", "Olá");
  assert.deepEqual(validate(person, schema), []);
  person.set("extra", true);
  const address = person.get("address");
  address.set("extra", true);
  address.get("geo").set("extra", true);
  const order = person.get("orders")[0];
  order.set("extra", true);
  order.get("items")[0].set("extra", true);
  person.get("labels").set("not a tag", "Translation");
  person.get("meta").set("extra", true);
  assert.deepEqual(validate(person, schema).map(issue => issue.path), [
    "/address/geo/extra", "/address/extra", "/orders/0/items/0/extra", "/orders/0/extra",
    "/labels/not a tag", "/meta/extra", "/extra",
  ]);
});

test("the Playground examples exercise required, pattern, and numeric validation", () => {
  const personSchema = parseJson(readFileSync("../../examples/person.schema.json", "utf8"));
  const positional = execFileSync(process.execPath, ["dist/cli.js", "decode", "../../examples/address.positional.tacit"], { encoding: "utf8" });
  assert.deepEqual(validate(parseJson(positional), personSchema), []);
  const catalogSchema = parseJson(readFileSync("../../examples/catalog/catalog.schema.json", "utf8"));
  const catalog = parseJson(readFileSync("../../examples/catalog/catalog.json", "utf8"));
  assert.deepEqual(validate(catalog, catalogSchema), []);
  const person = parseJson('{"name":"Anna","age":-1,"address":{"zip":"bad","city":"Berlin"}}');
  assert.deepEqual(validate(person, personSchema).map(issue => issue.path), ["/age", "/address/zip"]);
  assert.match(validate(parseJson('{"name":"Anna"}'), personSchema)[0].message, /required.*age/);
  const product = catalog.get("products")[0];
  product.set("discount", parseJson("1.1"));
  product.get("names").set("invalid key", "Translation");
  product.get("variants")[0].delete("stock");
  assert.deepEqual(validate(catalog, catalogSchema).map(issue => issue.path), [
    "/products/0/discount", "/products/0/names/invalid key", "/products/0/variants/0",
  ]);
});

test("the person edge-case schema fixture preserves its JSON representation", () => {
  const dir = "../fixtures/";
  const decoded = execFileSync(process.execPath, ["dist/cli.js", "decode", dir + "person-edge.schema.tacit"], { encoding: "utf8" });
  assert.equal(normalize(decoded), normalize(readFileSync(dir + "person-edge.schema.json", "utf8")));
});

test("CLI uses inline lists and maps together under the bundled meta-schema", () => {
  const run = (...args) => execFileSync(process.execPath, ["dist/cli.js", ...args], { encoding: "utf8" });
  const path = "../../examples/inline.schema.tacit";
  const decoded = run("decode", path);
  assert.equal(normalize(decoded),
    '{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["id","name"],"properties":{"id":{"type":"integer","minimum":1},"name":{"type":"string","maxLength":80}}}');
  const text = execFileSync(process.execPath, [
    "dist/cli.js", "encode", "assets/meta_light.schema.json", "--inline-lists", "--inline-maps",
  ], { encoding: "utf8", input: decoded });
  const meta = parseJson(readFileSync("assets/meta_light.schema.json", "utf8"));
  assert.equal(stringifyJson(decode(text, meta)), normalize(decoded));
});

test("compact JSON Schema syntax is scoped to annotated meta-schema positions", () => {
  const schema = readFileSync("assets/meta_light.schema.json", "utf8");
  const meta = parseJson(schema);
  const input = 'properties\n  name string\n  nick\n    type string "null"\n  tags array\n    items string\n';
  const expected = '{"properties":{"name":{"type":"string"},"nick":{"type":["string","null"]},"tags":{"type":"array","items":{"type":"string"}}}}';
  const data = decode(input, meta);
  assert.equal(stringifyJson(data), expected);
  const compact = input.replace('  nick\n    type', '  nick');
  assert.equal(encode(data, meta, { compact: true }), compact);
  assert.equal(stringifyJson(decode(compact, meta)), expected);
  assert.equal(stringifyJson(decode(compact.replace('nick ', 'nick: '), meta)), expected);
  const positional = 'properties\n  address object\n    x-tacit-positional zip city\n';
  assert.equal(encode(decode(positional, meta), meta, { compact: true }), positional);
  assert.equal(stringifyJson(decode("properties\n  kind type string array\n    items string\n", meta)),
    '{"properties":{"kind":{"type":["string","array"],"items":{"type":"string"}}}}');
  assert.throws(() => decode("properties\n  name string\n    type boolean\n", meta), /duplicate key/);
  assert.equal(stringifyJson(decode('name string\ntype string "null"\n')), '{"name":"string","type":"string \\"null\\""}');
});

test("schema enums can share the subschema header and preserve scalar types", () => {
  const meta = parseJson(readFileSync("assets/meta_light.schema.json", "utf8"));
  const text = 'properties\n  currency enum EUR CHF 0 "0" null "null" true "true" "Other currency"\n    default EUR\n';
  const json = '{"properties":{"currency":{"enum":["EUR","CHF",0,"0",null,"null",true,"true","Other currency"],"default":"EUR"}}}';
  assert.equal(stringifyJson(decode(text, meta)), json);
  assert.equal(encode(parseJson(json), meta, { compact: true }), text);
  assert.equal(stringifyJson(decode('properties\n  currency: enum [EUR CHF]\n', meta)),
    '{"properties":{"currency":{"enum":["EUR","CHF"]}}}');
  assert.equal(stringifyJson(decode('enum [{code: EUR}]\n', meta)), '{"enum":[{"code":"EUR"}]}');
});
