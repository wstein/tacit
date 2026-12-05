import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import test from "node:test";
import { format, getFileInfo } from "prettier";
import plugin from "@tacit-format/reference-typescript/prettier";

const prettify = (source, options) => format(source, { plugins: [plugin], ...options });

test("infers Tacit from its extension", async () => {
  const info = await getFileInfo("../../examples/person.a.tacit", { plugins: [plugin] });
  assert.equal(info.inferredParser, "tacit");
});

test("resolves the header relative to the document and preserves comments", async () => {
  const input = [
    "# document",
    '$schema: "person.schema.tacit"',
    "# address",
    "address:",
    "    # city",
    "    city: Berlin  ",
    "bio:",
    "    Intro",
    "    # part of the bio",
    "    End",
    "# footer",
    "",
  ].join("\n");
  const expected = [
    "# document",
    "$schema person.schema.tacit",
    "# address",
    "address",
    "  # city",
    "  city Berlin",
    "bio",
    "  Intro",
    "  # part of the bio",
    "  End",
    "# footer",
    "",
  ].join("\n");
  const options = { filepath: "../../examples/sample.tacit" };
  assert.equal(await prettify(input, options), expected);
  assert.equal(await prettify(expected, options), expected);
});

test("schema hints enable positional output unless the Prettier option overrides them", async () => {
  const filepath = "../../examples/person-positional/person.tacit";
  const source = readFileSync(filepath, "utf8");
  const options = { filepath, tacitSchemaFormat: true };
  assert.equal(await prettify(source, options), source);
  assert.match(await prettify(source, { ...options, tacitPositional: false }), /^address:\n  zip: 10115\n  city: Berlin$/m);
});

test("sidecar inline settings honor print width and explicit Prettier overrides", async () => {
  const source = "tags admin dev\nlabels en=Hello de=Hallo\n";
  const options = {
    filepath: "stdin.tacit",
    tacitSchema: "../../examples/person.schema.json",
    tacitFormatConfig: "../fixtures/inline-defaults.format.json",
  };
  const block = "tags\n  admin\n  dev\nlabels\n  en Hello\n  de Hallo\n";
  assert.equal(await prettify(source, options), "tags admin dev\nlabels en Hello de Hallo\n");
  assert.equal(await prettify(source, { ...options, printWidth: 10 }), block);
  assert.equal(await prettify(source, { ...options, tacitCompact: true, tacitInlineLists: false, tacitInlineMaps: false }), block);
});

test("the Prettier marker option overrides the sidecar default", async () => {
  const source = "points\n  sku A\n  qty 2\n\n  sku B\n  qty 4\n";
  const options = {
    filepath: "stdin.tacit",
    tacitSchema: "../../examples/person.schema.json",
    tacitFormatConfig: "../fixtures/marker-defaults.format.json",
  };
  assert.equal(await prettify(source, options), "points\n  - sku A\n    qty 2\n  - sku B\n    qty 4\n");
  assert.equal(await prettify(source, { ...options, tacitMarkers: false }), source);
});

test("retains row comments when changing groups into a table", async () => {
  const input = "points:\n  # first\n  sku A\n  qty 1\n\n  # second\n  sku B\n  qty 2\n";
  const expected = "points\n  sku  qty\n  # first\n  A    1\n  # second\n  B    2\n";
  const options = { filepath: "stdin.tacit", tacitSchema: "../../examples/person.schema.json", tacitTables: true };
  assert.equal(await prettify(input, options), expected);
  assert.equal(await prettify(expected, options), expected);
});

test("supports a headerless schema document and both compact options", async () => {
  const sample = readFileSync("../../examples/inline.schema.tacit", "utf8").split("\n").slice(1).join("\n");
  const expanded = await prettify(sample, { filepath: "sample.schema.tacit" });
  assert.match(expanded, /required\n  id\n  name/);
  const output = await prettify(expanded, {
    filepath: "sample.schema.tacit", tacitInlineLists: true, tacitInlineMaps: true,
  });
  assert.equal(output, "type object\nrequired id name\nproperties\n  id type integer minimum 1\n  name type string maxLength 80\n");
});

test("requires a schema for an ordinary headerless document", async () => {
  await assert.rejects(prettify("age 34\n", { filepath: "sample.tacit" }), /\$schema header or the tacitSchema option/);
});

test("validates malformed input even when it contains comments", async () => {
  await assert.rejects(prettify("# ages\nage 1\nage 2\n", {
    filepath: "sample.tacit", tacitSchema: "../../examples/person.schema.json",
  }), /line 3: duplicate key/);
});

test("CLI auto-detects document type with --stdin-filepath", () => {
  const result = spawnSync(process.execPath, [
    "node_modules/prettier/bin/prettier.cjs", "--plugin", "./dist/prettier.js", "--stdin-filepath",
    "../../examples/sample.tacit",
  ], { encoding: "utf8", input: "$schema person.schema.json\n# age\nage: 34\n" });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, "$schema person.schema.json\n# age\nage 34\n");
});

test("wraps flat numeric lists and keeps comments attached to their next item", async () => {
  const input = "$schema person-edge.schema.json\nnums:\n    1\n    2\n    # next pair\n    3 4\n";
  const expected = "$schema person-edge.schema.json\nnums\n  1 2\n  # next pair\n  3 4\n";
  const options = { filepath: "../fixtures/sample.tacit", tacitListWidth: 5 };
  assert.equal(await prettify(input, options), expected);
  assert.equal(await prettify(expected, options), expected);
});

test("the schema preset preserves the inline schema example in Prettier", async () => {
  const filepath = "../../examples/inline.schema.tacit";
  const sample = readFileSync(filepath, "utf8");
  assert.equal(await prettify(sample, {
    filepath, tacitFormatConfig: "../../examples/schema.format.json",
  }), sample);
});
