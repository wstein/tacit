import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const grammarPath = fileURLToPath(new URL(".", import.meta.url));
const fixtures = JSON.parse(readFileSync(new URL("../../conformance/draft-0.10/d7.json", import.meta.url)));
const cases = fixtures.filter(fixture => fixture.grammar);
for (const file of ["multiline-containers.json", "line-comments.json"]) {
  const fixtures = JSON.parse(readFileSync(new URL("../../conformance/draft-0.10/" + file, import.meta.url)));
  // Semantic ambiguity in scalar values remains the responsibility of the codec.
  cases.push(...fixtures.filter(fixture => fixture.grammar));
}
const examplePath = file => fileURLToPath(new URL("../../examples/" + file, import.meta.url));
for (const file of [
  "readme/person.multiline.tacit",
  "person.schema.tacit",
  "catalog/catalog.schema.tacit",
  "json-schema-2020-12/meta/core.tacit",
]) {
  const source = readFileSync(examplePath(file), "utf8").trimEnd();
  cases.push({ name: file, grammar: { source, accept: true } });
}
cases.push({ name: "delimiters inside bare regex values", grammar: {
  source: "pattern ^[A-Z]{2}(DE)$\npattern=^[A-Z]{2}(DE)$", accept: true,
} });
cases.push({ name: "indent below an existing block", grammar: { source: "x\n    y 1\n  z 2", accept: false } });
assert.ok(cases.length > 0);
const cli = process.argv[2] ?? "tree-sitter";
const directory = mkdtempSync(join(tmpdir(), "tacit-tree-sitter-"));
try {
  for (const { name, grammar: { source, accept, inlineComments } } of cases) {
    const file = join(directory, "fixture.tacit");
    writeFileSync(file, source + "\n");
    const result = spawnSync(cli, ["parse", "--grammar-path", grammarPath, file], { encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.signal, null, name);
    if (accept) assert.equal(result.status, 0, name + "\n" + result.stdout + result.stderr);
    else assert.match(result.stdout, /\((?:ERROR|MISSING)\b/, name);
    if (inlineComments !== undefined) {
      assert.equal([...result.stdout.matchAll(/\(inline_comment\b/g)].length, inlineComments, name);
    }
  }
  console.log(`Tree-sitter agrees with ${cases.length} Tacit syntax and document fixtures`);
  const personFile = examplePath("readme/person.multiline.tacit");
  for (const query of ["highlights", "folds"]) {
    const path = join(grammarPath, "queries", query + ".scm");
    const files = query === "highlights"
      ? [personFile, examplePath("json-schema-2020-12/meta/core.tacit")] : [personFile];
    const result = spawnSync(cli, ["query", "--grammar-path", grammarPath, path, ...files], { encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.status, 0, result.stderr);
    if (query === "highlights") {
      const directives = [...result.stdout.matchAll(/capture: \d+ - keyword\.directive,[^\n]*text: `(\$schema:?)`/g)]
        .map(([, text]) => text);
      assert.deepEqual(directives, ["$schema:", "$schema"]);
    } else assert.match(result.stdout, /capture:/, query);
  }
} finally {
  rmSync(directory, { recursive: true, force: true });
}
