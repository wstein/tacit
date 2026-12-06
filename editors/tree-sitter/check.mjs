import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const grammarPath = fileURLToPath(new URL(".", import.meta.url));
const fixtures = JSON.parse(readFileSync(new URL("../../conformance/draft-0.10/d7.json", import.meta.url)));
const cases = fixtures.filter(fixture => fixture.grammar);
const multiline = JSON.parse(readFileSync(new URL("../../conformance/draft-0.10/multiline-containers.json", import.meta.url)));
for (const fixture of multiline) {
  // Semantic ambiguity in scalar values remains the responsibility of the codec.
  if (fixture.grammar) cases.push(fixture);
}
const person = readFileSync(new URL("../../examples/readme/person.multiline.tacit", import.meta.url), "utf8");
cases.push({ name: "Person document", grammar: { source: person.trimEnd(), accept: true } });
cases.push({ name: "indent below an existing block", grammar: { source: "x\n    y 1\n  z 2", accept: false } });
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
  console.log(`Tree-sitter agrees with ${cases.length} Tacit syntax and document fixtures`);
  const personFile = join(directory, "person.tacit");
  writeFileSync(personFile, person);
  for (const query of ["highlights", "folds"]) {
    const path = join(grammarPath, "queries", query + ".scm");
    const result = spawnSync(cli, ["query", "--grammar-path", grammarPath, path, personFile], { encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /capture:/, query);
  }
} finally {
  rmSync(directory, { recursive: true, force: true });
}
