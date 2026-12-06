import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import test from "node:test";

const dir = "../../examples/readme";
const read = name => readFileSync(`${dir}/${name}`, "utf8");
const cli = (...args) => execFileSync(process.execPath, ["dist/cli.js", ...args], { encoding: "utf8" });

test("the README shows the checked-in JSON, Tacit and schema files", () => {
  const readme = readFileSync("../../README.md", "utf8");
  const blocks = [...readme.matchAll(/```(json|tacit)\n([\s\S]*?)```/g)].map(match => match[2]);
  assert.equal(blocks[0], read("person.json"));
  assert.equal(blocks[1], read("person.tacit"));
  assert.equal(blocks[2], read("person.schema.tacit"));
});

test("the README Tacit is the formatter's output for the README JSON", () => {
  const encoded = cli("encode", `${dir}/person.schema.tacit`, `${dir}/person.json`,
    "--schema-format", "--header", "person.schema.tacit");
  assert.equal(encoded, read("person.tacit"));
});

test("the README Tacit decodes back to the README JSON", () => {
  assert.deepEqual(JSON.parse(cli("decode", `${dir}/person.tacit`)), JSON.parse(read("person.json")));
});
