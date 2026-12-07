import assert from "node:assert/strict";
import test from "node:test";
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { conformanceSlug, createPlayground, loadConformanceCase } from "../dist/playground.js";
import { FormatConfig, parseJson, SchemaError, stringifyJson, TacitError } from "../dist/index.js";
import { metaLight } from "../dist/schema-files.js";

const readable = new FormatConfig(parseJson(readFileSync(
  new URL("../../../examples/readable.format.json", import.meta.url), "utf8",
)));
const run = createPlayground(readable, metaLight());

const schema = '{"type":"object","properties":{"name":{"type":"string"},"score":{"type":"number"}}}';
const defaults = { schema, preset: "compact", tables: false };
const json = '{"name":"Anna Schmidt","score":9007199254740993}';

test("the playground converts both ways without losing numeric precision", () => {
  const encoded = run({ ...defaults, mode: "encode", input: json });
  assert.equal(encoded, 'name="Anna Schmidt" score=9007199254740993\n');
  const output = run({ ...defaults, mode: "decode", input: encoded });
  assert.equal(output, '{\n  "name": "Anna Schmidt",\n  "score": 9007199254740993\n}\n');
});

test("formatting uses the supplied schema and preserves comments and headers", () => {
  assert.equal(run({
    ...defaults, preset: "default", mode: "format",
    input: "$schema https://example.test/person\n# example\nname: Anna Schmidt\n",
  }), "$schema https://example.test/person\n# example\nname Anna Schmidt\n");
});

test("the playground reports schema and document errors", () => {
  assert.throws(() => run({ ...defaults, mode: "encode", schema: "[]", input: "{}" }), /Schema:/);
  assert.throws(() => run({ ...defaults, mode: "format", input: "score nope\n" }), /line 1/);
});


test("the readable preset keeps root fields unpacked", () => {
  const output = run({ ...defaults, preset: "readable", mode: "encode", input: json });
  assert.equal(output, "name Anna Schmidt\nscore 9007199254740993\n");
});

test("Tacit schema shorthand drives every playground operation", () => {
  const request = {
    ...defaults, schemaSyntax: "tacit", schema: "type object\nproperties\n  score: number\n",
  };
  const doc = "score 9007199254740993\n";
  const encoded = run({ ...request, mode: "encode", input: '{"score":9007199254740993}' });
  assert.equal(encoded, doc);
  assert.equal(run({ ...request, mode: "format", input: "# keep\n" + doc }), "# keep\n" + doc);
  assert.equal(run({ ...request, mode: "decode", input: doc }), '{\n  "score": 9007199254740993\n}\n');
  assert.throws(() => run({ ...request, mode: "decode", input: "score nope\n" }), /line 1/);
  assert.throws(() => run({
    ...request, mode: "decode", schema: "properties\n  score: strng minimum=1\n", input: doc,
  }), /Schema:.*line 2/i);
});

test("schema changes invalidate the playground schema cache", () => {
  const request = { ...defaults, mode: "decode", schemaSyntax: "tacit", schema: "type object\nproperties\n  score: number\n" };
  assert.match(run({ ...request, input: "score 1\n" }), /"score": 1/);
  assert.throws(() => run({ ...request, schemaSyntax: "json", input: "score 2\n" }), /Schema:/);
  assert.match(run({ ...request, input: "score 2\n" }), /"score": 2/);
  assert.match(run({ ...request, schema: request.schema.replace("number", "string"), input: "score 2\n" }), /"score": "2"/);
});

test("schema comments are added without losing or duplicating existing comments", () => {
  const request = {
    ...defaults, mode: "format", preset: "readable", comments: true,
    schema: '{"type":"object","title":"Person","properties":{"name":{"type":"string","description":"Full name"}}}',
    input: "$schema person.schema.tacit\n# local note\nname Anna\n",
  };
  const formatted = run(request);
  assert.match(formatted, /^\$schema person.schema.tacit\n# Person\n/);
  assert.match(formatted, /# Full name\n# local note\nname Anna\n$/);
  assert.equal(run({ ...request, input: formatted }), formatted);
  assert.equal(run({ ...request, mode: "encode", input: '{"name":"Anna"}' }), "# Person\n# Full name\nname Anna\n");
});

test("the playground supports schemaless, meta-light, registry, strict, and formatConfig options", () => {
  assert.equal(run({ mode: "decode", schema: "", input: "name Anna\ncount 2\n" }), '{\n  "name": "Anna",\n  "count": 2\n}\n');
  assert.equal(
    run({
      mode: "encode",
      schema: '"meta-light"',
      input: '{"type":"object","properties":{"name":{"type":"string"}}}',
      formatConfig: '{"defaults":{"keyColon":"prefer"}}',
    }),
    "type: object\nproperties:\n  name:\n    type: string\n",
  );
  assert.throws(
    () => run({
      mode: "decode",
      schema: '{"type":"object","properties":{"name":{"type":"string","x-tacit-postional":["a"]}}}',
      input: "name Anna\n",
      strict: true,
    }),
    error => error instanceof SchemaError && error.schemaPointer === "/properties/name/x-tacit-postional",
  );
  assert.equal(
    run({
      mode: "decode",
      schema: '{"type":"object","properties":{"p":{"$ref":"urn:alias#/custom/field"}}}',
      registry: '[{"$id":"urn:remote","custom":{"field":{"$ref":"#text"}},"$defs":{"text":{"$anchor":"text","type":"string"}}},["urn:alias","urn:remote"]]',
      strict: true,
      input: "p 42\n",
    }),
    '{\n  "p": "42"\n}\n',
  );
  assert.equal(
    run({
      mode: "encode",
      schema: '{"type":"object","properties":{"tags":{"type":"array","items":{"type":"string"}},"note":{"type":"string"}}}',
      input: '{"tags":["a","b"],"note":"ok"}',
      inlineLists: true,
      inlineMaps: true,
      markers: true,
      listWidth: 40,
      schemaRef: "tags.schema.tacit",
      schemaFormat: false,
    }),
    "$schema tags.schema.tacit\ntags a b\nnote ok\n",
  );
  assert.throws(
    () => run({ mode: "decode", schema: "{}", registry: "{}", input: "a 1\n" }),
    /Schema registry: expected a JSON array/,
  );
  assert.throws(
    () => run({ mode: "encode", schema: "{}", formatConfig: "{", input: "{}" }),
    /Format config:/,
  );

  const loaded = loadConformanceCase(
    '[{"name":"Sample!","schema":{"type":"object"},"input":"a 1\\n","options":{"strict":true,"listWidth":12}}]',
    "sample",
  );
  assert.equal(loaded.slug, "sample");
  assert.equal(loaded.options.strict, true);
  assert.equal(loaded.options.listWidth, 12);
  assert.throws(() => loadConformanceCase("[]", "missing"), /Unknown conformance case/);
});

test("all conformance corpus cases load and run faithfully through the playground", () => {
  const draftPath = new URL("../../../conformance/draft-0.10/", import.meta.url);
  const files = [
    new URL("../../../conformance/cases/core.json", import.meta.url),
    ...readdirSync(draftPath).filter(name => name.endsWith(".json")).sort().map(name => new URL(name, draftPath)),
  ];
  let count = 0;
  for (const file of files) {
    const raw = readFileSync(file, "utf8");
    const fixtures = parseJson(raw);
    for (const fixture of fixtures) {
      count++;
      const name = fixture.get("name");
      const loaded = loadConformanceCase(raw, conformanceSlug(name));
      const request = { schema: loaded.schema, schemaSyntax: "json", ...loaded.options };
      const diagnostic = fixture.get("diagnostic");
      if (loaded.hasDiagnostic) {
        const kind = diagnostic.get("kind");
        if (kind === "schema") {
          assert.throws(
            () => run({ ...request, mode: "decode", input: loaded.input }),
            error => error instanceof SchemaError && error.schemaPointer === diagnostic.get("schemaPointer"),
            name,
          );
        } else {
          const line = Number(diagnostic.get("line").source);
          assert.throws(
            () => run({ ...request, mode: "decode", input: loaded.input }),
            error => error instanceof TacitError
              && error.kind === kind
              && error.line === line
              && (!diagnostic.has("column") || error.column === Number(diagnostic.get("column").source)),
            name,
          );
        }
        continue;
      }
      const expectedJson = stringifyJson(fixture.get("value"), 2) + "\n";
      const decoded = run({ ...request, mode: "decode", input: loaded.input });
      assert.equal(decoded, expectedJson, name);
      if (fixture.get("readerOnly") === true) continue;
      if (loaded.text !== undefined) {
        assert.equal(run({ ...request, mode: "encode", input: loaded.value }), loaded.text, name);
      } else {
        const encoded = run({ ...request, mode: "encode", input: decoded });
        assert.equal(run({ ...request, mode: "decode", input: encoded }), expectedJson, name);
      }
    }
  }
  assert.ok(count >= 763, `expected at least 763 conformance cases, checked ${count}`);
});

test("printWidth validation and comment boundary formatting work via the playground", () => {
  assert.throws(
    () => run({ mode: "format", schema: "{}", input: "name Anna\n", printWidth: 0 }),
    error => error instanceof TacitError && /print width must be a positive integer/.test(error.message),
  );
  assert.throws(
    () => run({ mode: "encode", schema: "{}", input: "{}", printWidth: 12.5 }),
    error => error instanceof TacitError && /print width must be a positive integer/.test(error.message),
  );
  const edgeSchema = readFileSync(new URL("../../../implementations/fixtures/person-edge.schema.json", import.meta.url), "utf8");
  assert.equal(
    run({
      mode: "format",
      schema: edgeSchema,
      input: "nums\n  1\n  2\n  # Group two\n  3\n  4\n",
      inlineLists: true,
      listWidth: 20,
      printWidth: 20,
    }),
    "nums\n  1 2\n  # Group two\n  3 4\n",
  );
});

test("all Prettier formatting fixtures produce identical results through createPlayground", () => {
  const repository = fileURLToPath(new URL("../../../", import.meta.url));
  const tsRoot = fileURLToPath(new URL("../", import.meta.url));
  const fixturesDir = fileURLToPath(new URL("./fixtures/", import.meta.url));
  const files = readdirSync(fixturesDir, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name.endsWith(".md"))
    .map(entry => join(entry.parentPath, entry.name)).sort();
  assert.equal(files.length, 18);

  for (const file of files) {
    const text = readFileSync(file, "utf8").replace(/\r\n/g, "\n");
    const match = /^---\n([\s\S]+?)\n---\n/.exec(text);
    assert.ok(match, file);
    const metadata = JSON.parse(match[1]);
    const status = metadata.status ?? "pass";
    const sectionName = status === "error" ? "Diagnostic" : "Output";
    const language = status === "error" ? "text" : "tacit";
    const pattern = new RegExp(
      "^## Input\\n\\n```tacit\\n([\\s\\S]*?)\\n```\\n\\n## " + sectionName + "\\n\\n```" + language + "\\n([\\s\\S]*?)\\n```$",
    );
    const blocks = pattern.exec(text.slice(match[0].length).trim());
    assert.ok(blocks, file);
    const input = blocks[1] + "\n";
    const expected = blocks[2] + "\n";
    const schemaText = readFileSync(resolve(repository, metadata.schema), "utf8");

    const opts = metadata.options ?? {};
    const formatConfig = opts.tacitFormatConfig
      ? readFileSync(resolve(tsRoot, opts.tacitFormatConfig), "utf8")
      : undefined;
    const formatConfigObj = formatConfig ? JSON.parse(formatConfig) : undefined;
    const compact = opts.tacitCompact ?? (formatConfigObj?.profile === "compact" ? true : undefined);
    const inlineLists = opts.tacitInlineLists;
    const printWidth = opts.printWidth;
    const listWidth = opts.tacitListWidth ??
      (printWidth !== undefined && ((inlineLists ?? formatConfigObj?.inlineLists) || compact) ? printWidth : undefined);

    const request = {
      mode: "format",
      schema: schemaText,
      schemaSyntax: "json",
      input,
      ...(compact !== undefined && { compact }),
      ...(opts.tacitPositional !== undefined && { positional: opts.tacitPositional }),
      ...(opts.tacitTables !== undefined && { tables: opts.tacitTables }),
      ...(opts.tacitComments !== undefined && { comments: opts.tacitComments }),
      ...(opts.tacitMarkers !== undefined && { markers: opts.tacitMarkers }),
      ...(inlineLists !== undefined && { inlineLists }),
      ...(opts.tacitInlineMaps !== undefined && { inlineMaps: opts.tacitInlineMaps }),
      ...(listWidth !== undefined && { listWidth }),
      ...(printWidth !== undefined && { printWidth }),
      ...(opts.tacitSchemaFormat !== undefined && { schemaFormat: opts.tacitSchemaFormat }),
      ...(opts.tacitDraft !== undefined && { draft: opts.tacitDraft }),
      ...(formatConfig !== undefined && { formatConfig }),
    };

    if (status === "error") {
      assert.throws(() => run(request), error => error.message.includes(expected.trimEnd()), file);
    } else if (status === "todo") {
      const actual = run(request);
      assert.notEqual(actual, expected, file);
    } else {
      assert.equal(run(request), expected, file);
    }
  }
});
