import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { format } from "prettier";
import { Decoder } from "../dist/decoder.js";
import { stringifyJson } from "../dist/index.js";
import plugin from "../dist/prettier.js";
import { Resolver } from "../dist/schema.js";
import { loadSchema } from "../dist/schema-files.js";

const repository = fileURLToPath(new URL("../../../", import.meta.url));
const fixtures = fileURLToPath(new URL("./fixtures/", import.meta.url));
const files = readdirSync(fixtures, { recursive: true, withFileTypes: true })
  .filter(entry => entry.isFile() && entry.name.endsWith(".md"))
  .map(entry => join(entry.parentPath, entry.name)).sort();

assert.ok(files.length, "No Markdown formatting fixtures found");

function section(language, content) {
  return "```" + language + "\n" + content + "\n```";
}

function parseFixture(path) {
  const text = readFileSync(path, "utf8").replace(/\r\n/g, "\n");
  const metadata = /^---\n([\s\S]+?)\n---\n/.exec(text);
  assert.ok(metadata, `Missing fixture metadata in ${path}`);
  const fixture = JSON.parse(metadata[1]);
  const status = fixture.status ?? "pass";
  assert.ok(["pass", "error", "todo"].includes(status), `Unknown fixture status in ${path}`);
  assert.equal(typeof fixture.title, "string", path);
  assert.equal(typeof fixture.schema, "string", path);
  if (status === "todo") assert.ok(fixture.reason, `Missing todo reason in ${path}`);
  const output = status === "error" ? "Diagnostic" : "Output";
  const language = status === "error" ? "text" : "tacit";
  // A fixed two-section Markdown format keeps examples readable in GitHub.
  const body = text.slice(metadata[0].length).trim();
  const pattern = new RegExp(
    "^## Input\\n\\n" + section("tacit", "([\\s\\S]*?)") +
    "\\n\\n## " + output + "\\n\\n" + section(language, "([\\s\\S]*?)") + "$",
  );
  const blocks = pattern.exec(body);
  assert.ok(blocks, `Invalid fixture blocks in ${path}`);
  return { ...fixture, status, input: blocks[1] + "\n", expected: blocks[2] + "\n" };
}

function signature(source, schema, draft) {
  const decoder = new Decoder(source, new Resolver(schema, [], draft), true);
  const data = stringifyJson(decoder.decode());
  const comments = [...decoder.layout.comments.values()].map(line => line.raw.slice(line.indent));
  return { data, comments };
}

for (const path of files) {
  const fixture = parseFixture(path);
  test(`Markdown fixture: ${fixture.title}`, async () => {
    const schemaPath = resolve(repository, fixture.schema);
    const options = {
      ...fixture.options,
      plugins: [plugin],
      filepath: resolve(repository, fixture.filepath ?? "fixture.tacit"),
      tacitSchema: fixture.filepath === undefined ? schemaPath : undefined,
    };
    if (fixture.status === "error") {
      await assert.rejects(format(fixture.input, options), error => error.message.includes(fixture.expected.trimEnd()));
      return;
    }
    const schema = loadSchema(schemaPath, { draft: options.tacitDraft });
    const dataAndComments = signature(fixture.input, schema, options.tacitDraft);
    const actual = await format(fixture.input, options);
    assert.deepEqual(signature(actual, schema, options.tacitDraft), dataAndComments);
    assert.equal(await format(actual, options), actual);
    if (fixture.status === "todo") {
      assert.deepEqual(signature(fixture.expected, schema, options.tacitDraft), dataAndComments);
      assert.notEqual(actual, fixture.expected, "Promote this fixture to pass");
    } else {
      assert.equal(actual, fixture.expected);
    }
  });
}
