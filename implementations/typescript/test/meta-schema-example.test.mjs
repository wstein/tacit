import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { parseJson, stringifyJson } from "../dist/index.js";
import { loadReference, loadRegistry } from "../dist/schema-files.js";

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

test("registry headers resolve across filenames and normalize empty fragments", () => {
  const temp = mkdtempSync(join(tmpdir(), "tacit-registry-order-"));
  try {
    writeFileSync(join(temp, "a.tacit"), "$schema https://example.test/meta#\n$id https://example.test/entry\nlabel 42\n");
    writeFileSync(join(temp, "z.tacit"), "$schema https://example.test/meta#\n$id https://example.test/meta\nproperties\n  label string\n");
    const entry = loadRegistry(temp).find(schema => schema.get("$id") === "https://example.test/entry");
    assert.equal(entry.get("label"), "42");

    writeFileSync(join(temp, "b.tacit"), "$schema https://example.test/missing\n$id https://example.test/b\n");
    writeFileSync(join(temp, "c.tacit"), "$schema https://example.test/other\n$id https://example.test/c\n");
    assert.throws(() => loadRegistry(temp), error =>
      /Unresolved registry schema headers/.test(error.message) &&
      /b\.tacit: Schema https:\/\/example\.test\/missing/.test(error.message) &&
      /c\.tacit: Schema https:\/\/example\.test\/other/.test(error.message) &&
      /URLs are not fetched. Use --registry or a local path/.test(error.message));
    assert.throws(() => loadReference("https://example.test/missing", join(temp, "b.tacit"), {}),
      /URLs are not fetched. Use --registry or a local path/);

    writeFileSync(join(temp, "b.tacit"), "$schema https://example.test/c\n$id https://example.test/b\n");
    writeFileSync(join(temp, "c.tacit"), "$schema https://example.test/b\n$id https://example.test/c\n");
    assert.throws(() => loadRegistry(temp), /Unresolved registry schema headers/);
  } finally { rmSync(temp, { recursive: true, force: true }); }
});
