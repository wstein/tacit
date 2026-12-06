import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const grammarPath = fileURLToPath(new URL(".", import.meta.url));
const fixtures = JSON.parse(readFileSync(new URL("../../conformance/draft-0.10/d7.json", import.meta.url)));
const cases = fixtures.filter(fixture => fixture.grammar);
assert.ok(cases.length > 0);
const cli = process.argv[2] ?? "tree-sitter";
const directory = mkdtempSync(join(tmpdir(), "tacit-tree-sitter-"));
try {
  for (const { name, grammar: { source, accept } } of cases) {
    const file = join(directory, "fixture.tacit");
    writeFileSync(file, source + "\n");
    const result = spawnSync(cli, ["parse", "--grammar-path", grammarPath, file], { encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.signal, null, name);
    if (accept) assert.equal(result.status, 0, name + "\n" + result.stdout + result.stderr);
    else assert.match(result.stdout, /\((?:ERROR|MISSING)\b/, name);
  }
  console.log(`Tree-sitter agrees with ${cases.length} D7 syntax fixtures`);
} finally {
  rmSync(directory, { recursive: true, force: true });
}
