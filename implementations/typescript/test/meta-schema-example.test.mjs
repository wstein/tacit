import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { parseJson, stringifyJson } from "../dist/index.js";
import { loadRegistry } from "../dist/schema-files.js";

const dir = "../../examples/json-schema-2020-12";
const files = [
  "schema", "meta/core", "meta/applicator", "meta/unevaluated", "meta/validation",
  "meta/meta-data", "meta/format-annotation", "meta/content",
];
const normalize = text => stringifyJson(parseJson(text));

test("all eight Draft 2020-12 meta-schemas match their source JSON", () => {
  for (const file of files) {
    const decoded = execFileSync(process.execPath, ["dist/cli.js", "decode", join(dir, file + ".tacit")], { encoding: "utf8" });
    assert.equal(normalize(decoded), normalize(readFileSync(join(dir, file + ".json"), "utf8")), file);
  }
  assert.equal(loadRegistry(dir).length, files.length);
});

test("a Tacit-only registry resolves the official relative and dynamic references", () => {
  const temp = mkdtempSync(join(tmpdir(), "tacit-meta-registry-"));
  try {
    const registryDir = join(temp, "registry");
    for (const file of files) {
      const target = join(registryDir, file + ".tacit");
      mkdirSync(dirname(target), { recursive: true });
      copyFileSync(join(dir, file + ".tacit"), target);
    }
    assert.equal(loadRegistry(registryDir).length, files.length);
    const ref = "https://json-schema.org/draft/2020-12/schema";
    const input = join(temp, "probe.tacit");
    writeFileSync(input, `$schema ${ref}\n$id 42\nnot\n  $id 43\n`);
    const decoded = execFileSync(process.execPath, ["dist/cli.js", "decode", input, "--registry", registryDir], {
      encoding: "utf8",
    });
    assert.equal(normalize(decoded), JSON.stringify({ $schema: ref, $id: "42", not: { $id: "43" } }));

    writeFileSync(join(registryDir, "duplicate.json"), JSON.stringify({ $id: ref, type: "string" }));
    assert.throws(() => loadRegistry(registryDir), /Conflicting registry schema/);
  } finally { rmSync(temp, { recursive: true, force: true }); }
});
