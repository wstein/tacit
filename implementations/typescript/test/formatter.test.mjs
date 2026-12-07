import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";
import test from "node:test";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decode, format, parseJson, stringifyJson } from "../dist/index.js";
import { displayWidth } from "../dist/codec.js";

test("shared Unicode display width", () => {
  const fixtures = new URL("../../../conformance/display-width.json", import.meta.url);
  for (const { name, text, width } of JSON.parse(readFileSync(fixtures, "utf8"))) {
    assert.equal(displayWidth(text), width, name);
  }
});

const schema = parseJson('{"type":"object","properties":{"address":{"type":"object"},"bio":{"type":"string"}}}');
const input = '$schema: "person.schema.json"\n# draft\naddress:\n    city: Berlin  \nweight: 1.0\nbio:\n    Intro\n    # literal text\n    End\n';
const expected = '$schema person.schema.json\naddress\n  city Berlin\nweight 1.0\nbio\n  Intro\n  # literal text\n  End\n';

test("formats indentation and retains schema references, order and data", () => {
  assert.equal(format(input, schema), expected);
  assert.equal(format(expected, schema), expected);
  assert.equal(stringifyJson(decode(input, schema)), stringifyJson(decode(expected, schema)));
});

test("an explicit Tacit scalar schema controls bare root values", () => {
  const shape = parseJson('{"type":"string"}');
  assert.equal(decode("42", shape), "42");
  assert.equal(stringifyJson(decode("42")), "42");
  assert.equal(decode("$schema string.schema.tacit\n42", shape), "42");
});

test("CLI rejects a standalone JSON file and suggests conversion", () => {
  const result = spawnSync(process.execPath, ["dist/cli.js", "decode", "../fixtures/standalone-data.json"], {
    encoding: "utf8", input: "",
  });
  assert.equal(result.status, 1);
  assert.equal(result.stdout, "");
  assert.match(result.stderr, /JSON input is not supported; convert with `tacit encode SCHEMA data\.json`/);
});

test("CLI applies an explicit schema to scalar roots and rejects JSON containers", t => {
  const directory = mkdtempSync(join(tmpdir(), "tacit-json-schema-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const schema = join(directory, "schema.json");
  const args = ["dist/cli.js", "decode", schema, "-"];
  writeFileSync(schema, '{"type":"string"}');
  const scalar = spawnSync(process.execPath, args, { encoding: "utf8", input: "42" });
  assert.equal(scalar.status, 0, scalar.stderr);
  assert.equal(scalar.stdout, '"42"\n');

  writeFileSync(schema, '{"type":"object","properties":{"zip":{"type":"string"}}}');
  const invalid = spawnSync(process.execPath, args, { encoding: "utf8", input: '{"zip":10115}' });
  assert.equal(invalid.status, 1);
  assert.equal(invalid.stdout, "");
  assert.match(invalid.stderr, /use `\{a: 1\}` or `\(a=1\)`/);
});

test("CLI keeps leading comments above a native root value", t => {
  const directory = mkdtempSync(join(tmpdir(), "tacit-root-comments-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const schema = join(directory, "schema.json");
  const args = ["dist/cli.js", "format", schema, "-", "--compact"];
  for (const [type, source, expected] of [
    ["integer", "# answer\n42\n", "# answer\n42\n"],
    ["object", "# empty\n{}\n", "# empty\n{}\n"],
    ["string", "# code\n42\n", '# code\n"42"\n'],
  ]) {
    writeFileSync(schema, JSON.stringify({ type }));
    for (const input of [source, expected]) {
      const result = spawnSync(process.execPath, args, { encoding: "utf8", input });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, expected);
      assert.equal(result.stderr, "");
    }
  }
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

test("the positional person example is stable with its schema formatting hints", () => {
  const path = "../../examples/person-positional/person.tacit";
  const result = spawnSync(process.execPath, ["dist/cli.js", "format", path, "--schema-format"]);
  assert.equal(result.status, 0, result.stderr.toString("utf8"));
  assert.deepEqual(result.stdout, readFileSync(path));
  assert.equal(result.stderr.toString("utf8"), "");
});

test("the last positional CLI flag overrides the example schema hints", () => {
  const path = "../../examples/person-positional/person.tacit";
  const args = ["dist/cli.js", "format", path, "--schema-format"];
  const named = spawnSync(process.execPath, [...args, "--positional", "--no-positional"], { encoding: "utf8" });
  assert.equal(named.status, 0, named.stderr);
  assert.match(named.stdout, /^address:\n  zip: 10115\n  city: Berlin$/m);
  const positional = spawnSync(process.execPath, [...args, "--no-positional", "--positional"], { encoding: "utf8" });
  assert.equal(positional.status, 0, positional.stderr);
  assert.equal(positional.stdout, readFileSync(path, "utf8"));
});

test("the last table and comment CLI flags override sidecar defaults", () => {
  const input = '{"points":[{"sku":"A","qty":2},{"sku":"B","qty":4}]}';
  const args = ["dist/cli.js", "encode", "../../examples/person.schema.json", "-",
    "--format-config", "../fixtures/table-comment-defaults.format.json"];
  const annotated = "# Person\n# A person with contact details, orders, and preferences.\npoints\n  sku  qty\n  A    2\n  B    4\n";
  const grouped = "points\n  sku A\n  qty 2\n\n  sku B\n  qty 4\n";
  for (const [flags, expected] of [
    [[], annotated],
    [["--tables", "--no-tables", "--comments", "--no-comments"], grouped],
    [["--no-tables", "--tables", "--no-comments", "--comments"], annotated],
  ]) {
    const result = spawnSync(process.execPath, [...args, ...flags], { encoding: "utf8", input });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, expected);
  }
});

test("the last inline CLI flags override sidecar defaults and compact rendering", () => {
  const input = "tags admin dev\nlabels en=Hello de=Hallo\n";
  const args = ["dist/cli.js", "format", "../../examples/person.schema.json", "-", "--compact",
    "--format-config", "../fixtures/inline-defaults.format.json"];
  const inline = "tags admin dev\nlabels en Hello de Hallo\n";
  const block = "tags\n  admin\n  dev\nlabels\n  en Hello\n  de Hallo\n";
  for (const [flags, expected] of [
    [[], inline],
    [["--inline-lists", "--no-inline-lists", "--inline-maps", "--no-inline-maps"], block],
    [["--no-inline-lists", "--inline-lists", "--no-inline-maps", "--inline-maps"], inline],
  ]) {
    const result = spawnSync(process.execPath, [...args, ...flags], { encoding: "utf8", input });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, expected);
  }
});

test("the last marker CLI flag overrides the sidecar default", () => {
  const input = '{"points":[{"sku":"A","qty":2},{"sku":"B","qty":4}]}';
  const args = ["dist/cli.js", "encode", "../../examples/person.schema.json", "-",
    "--format-config", "../fixtures/marker-defaults.format.json"];
  const marked = "points\n  - sku A\n    qty 2\n  - sku B\n    qty 4\n";
  const grouped = "points\n  sku A\n  qty 2\n\n  sku B\n  qty 4\n";
  for (const [flags, expected] of [
    [[], marked],
    [["--markers", "--no-markers"], grouped],
    [["--no-markers", "--markers"], marked],
  ]) {
    const result = spawnSync(process.execPath, [...args, ...flags], { encoding: "utf8", input });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, expected);
  }
});

test("CLI formatting preserves document comments and literal hashes", () => {
  const fixture = JSON.parse(readFileSync(new URL("../../fixtures/format-comments.json", import.meta.url), "utf8"));
  const schemaFile = "../../examples/person.schema.json";
  const args = ["dist/cli.js", "format", schemaFile, "-"];
  for (const [input, text] of [
    [fixture.input, fixture.text], [fixture.text, fixture.text],
    [fixture.multilineInput, fixture.multilineText], [fixture.multilineText, fixture.multilineText],
    [fixture.scalarRowsInput, fixture.scalarRowsText], [fixture.scalarRowsText, fixture.scalarRowsText],
  ]) {
    const result = spawnSync(process.execPath, args, { encoding: "utf8", input });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, text);
    assert.equal(result.stderr, "");
  }

  const argsWithComments = [...args, "--comments"];
  const annotated = spawnSync(process.execPath, argsWithComments, { encoding: "utf8", input: fixture.input });
  assert.equal(annotated.status, 0, annotated.stderr);
  assert.match(annotated.stdout, /^# Person$/m);
  assert.match(annotated.stdout, /^# draft$/m);
  const repeated = spawnSync(process.execPath, argsWithComments, { encoding: "utf8", input: annotated.stdout });
  assert.equal(repeated.status, 0, repeated.stderr);
  assert.equal(repeated.stdout, annotated.stdout);
});

test("CLI warns and returns unchanged bytes when comment restoration is unsafe", () => {
  const fixture = JSON.parse(readFileSync(new URL("../../fixtures/format-comments.json", import.meta.url), "utf8"));
  const input = Buffer.from(fixture.fallbackInput, "utf8");
  const codec = new URL("../dist/codec.js", import.meta.url).href;
  const failingRestore = "data:text/javascript,export function commentBoundaries() {} export function restoreComments() {}";
  const preload = `
    import { registerHooks } from "node:module";
    registerHooks({
      resolve(specifier, context, nextResolve) {
        if (specifier === "./format-comments.js" && context.parentURL === ${JSON.stringify(codec)}) {
          return { url: ${JSON.stringify(failingRestore)}, shortCircuit: true };
        }
        return nextResolve(specifier, context);
      },
    });
  `;
  const result = spawnSync(process.execPath, [
    "--import", "data:text/javascript," + encodeURIComponent(preload),
    "dist/cli.js", "format", "../../examples/person.schema.json", "-",
  ], { input });
  assert.equal(result.status, 0, result.stderr.toString("utf8"));
  assert.deepEqual(result.stdout, input);
  assert.equal(result.stderr.toString("utf8"), "warning: comments prevented reformatting, output unchanged\n");
});
