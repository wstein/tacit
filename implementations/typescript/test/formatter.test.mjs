import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";
import test from "node:test";
import { decode, format, parseJson, stringifyJson } from "../dist/index.js";

const schema = parseJson('{"type":"object","properties":{"address":{"type":"object"},"bio":{"type":"string"}}}');
const input = '$schema: "person.schema.json"\n# draft\naddress:\n    city: Berlin  \nweight: 1.0\nbio:\n    Intro\n    # literal text\n    End\n';
const expected = '$schema person.schema.json\naddress\n  city Berlin\nweight 1.0\nbio\n  Intro\n  # literal text\n  End\n';

test("formats indentation and retains schema references, order and data", () => {
  assert.equal(format(input, schema), expected);
  assert.equal(format(expected, schema), expected);
  assert.equal(stringifyJson(decode(input, schema)), stringifyJson(decode(expected, schema)));
});

test("CLI derives the meta-schema and applies both inline options", () => {
  const path = "../../examples/inline.schema.tacit";
  const expected = '$schema https://json-schema.org/draft/2020-12/schema\ntype object\nrequired id name\nproperties\n  id type integer minimum 1\n  name type string maxLength 80\n';
  const result = spawnSync(process.execPath, ["dist/cli.js", "format", path, "--inline-lists", "--inline-maps"], {
    encoding: "utf8", input: "",
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, expected);
});

test("CLI reads stdin and reports syntax errors without emitting output", () => {
  const result = spawnSync(process.execPath, [
    "dist/cli.js", "format", "../../examples/person.schema.json", "-",
  ], { encoding: "utf8", input: "age 1\nage 2\n" });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /line 2: duplicate key/);
  assert.equal(result.stdout, "");
});

test("the compact schema preset reproduces the inline schema example", () => {
  const path = "../../examples/inline.schema.tacit";
  const result = spawnSync(process.execPath, ["dist/cli.js", "format", path,
    "--format-config", "../../examples/schema.format.json"], { encoding: "utf8", input: "" });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, readFileSync(path, "utf8"));
});
