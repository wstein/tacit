import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import test from "node:test";
import { parseJson, stringifyJson } from "../dist/index.js";

test("the Draft 2020-12 meta-schema example matches its source JSON", () => {
  const dir = "../../examples/json-schema-2020-12/";
  const decoded = execFileSync(process.execPath, ["dist/cli.js", "decode", dir + "schema.tacit"], { encoding: "utf8" });
  assert.equal(stringifyJson(parseJson(decoded)),
    stringifyJson(parseJson(readFileSync(dir + "schema.json", "utf8"))));
});
