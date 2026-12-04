import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import test from "node:test";

test("the introduction matches the checked-in, unpacked person example", () => {
  const example = "../../examples/person.intro.tacit";
  const text = readFileSync(example, "utf8");
  const readme = readFileSync("../../README.md", "utf8");
  assert.equal(readme.match(/```tacit\n([\s\S]*?)```/)?.[1], text);
  assert.doesNotMatch(text, /=/);
  const decoded = execFileSync(process.execPath, ["dist/cli.js", "decode", example], { encoding: "utf8" });
  assert.equal(JSON.stringify(JSON.parse(decoded)),
    '{"name":"Anna Schmidt","age":34,"tags":["admin","dev","on call"],"address":{"zip":"10115","city":"Berlin"}}');
});
