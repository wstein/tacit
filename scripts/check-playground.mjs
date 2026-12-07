import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const page = await readFile(new URL("../site/public/playground/index.html", import.meta.url), "utf8");
assert.match(page, /id="playground-input"/);
assert.match(page, /id="playground-schema"/);
assert.match(page, /src="[^"]+\/js\/playground\.mjs"/);

let onMessage;
let response;
let onWorkerReply;
globalThis.self = {
  addEventListener(event, callback) {
    assert.equal(event, "message");
    onMessage = callback;
  },
  postMessage(message) {
    response = message;
    onWorkerReply?.(message);
  },
};
await import("../site/public/js/playground-worker.mjs");
const common = { schema: '{"type":"object","properties":{"name":{"type":"string"}}}', preset: "default", tables: false };
onMessage({ data: { ...common, id: 1, mode: "decode", input: "name Anna Schmidt\n" } });
assert.deepEqual(response, { id: 1, result: '{\n  "name": "Anna Schmidt"\n}\n' });
onMessage({ data: { ...common, id: 101, mode: "decode", input: '{"name":"Anna Schmidt"}' } });
assert.equal(response.id, 101);
assert.match(response.error, /invalid bracketed Tacit/);
onMessage({ data: { ...common, id: 102, mode: "decode", input: "{name=Anna}" } });
assert.equal(response.id, 102);
assert.match(response.error, /use `\{name: Anna\}` or `\(name=Anna\)`/);
onMessage({ data: { ...common, id: 2, mode: "encode", input: "{" } });
assert.equal(response.id, 2);
assert.match(response.error, /JSON/);

onMessage({ data: {
  ...common, id: 3, mode: "format", preset: "readable",
  input: '# keep this comment\nname: Anna Schmidt\n',
} });
assert.deepEqual(response, { id: 3, result: "# keep this comment\nname Anna Schmidt\n" });

assert.match(page, /id="playground-schema-syntax"/);
const schema = await readFile(new URL("../examples/catalog/catalog.schema.tacit", import.meta.url), "utf8");
const input = await readFile(new URL("../examples/catalog/catalog.tacit", import.meta.url), "utf8");
const expected = await readFile(new URL("../examples/catalog/catalog.json", import.meta.url), "utf8");
onMessage({ data: { ...common, id: 4, mode: "decode", schemaSyntax: "tacit", schema, input } });
assert.equal(response.id, 4);
assert.equal(response.error, undefined);
assert.deepEqual(JSON.parse(response.result), JSON.parse(expected));

assert.match(page, /<option value="address-d7">/);
const readAddress = (suffix) => readFile(new URL("../site/public/examples/d7/address." + suffix, import.meta.url), "utf8");
const d7Input = await readAddress("tacit");
const d7Expected = await readAddress("json");
for (const schemaSyntax of ["tacit", "json"]) {
  const schema = await readAddress("schema." + schemaSyntax);
  onMessage({ data: {
    ...common, id: 103, mode: "decode", schemaSyntax, schema, input: d7Input, validate: true,
  } });
  assert.equal(response.error, undefined, schemaSyntax);
  assert.deepEqual(JSON.parse(response.result), JSON.parse(d7Expected), schemaSyntax);
  assert.deepEqual(response.validation.issues, [], schemaSyntax);
}

const personSchema = await readFile(new URL("../examples/person.schema.tacit", import.meta.url), "utf8");
const personJson = await readFile(new URL("../examples/person.intro.json", import.meta.url), "utf8");
for (const [file, preset] of [
  ["person.intro.tacit", "readable"],
  ["person.intro.compact.tacit", "compact"],
  ["person.intro.positional.tacit", "compact-positional"],
]) {
  const example = await readFile(new URL("../examples/" + file, import.meta.url), "utf8");
  const person = { ...common, schema: personSchema, schemaSyntax: "tacit", preset, input: example };
  onMessage({ data: { ...person, id: 5, mode: "decode" } });
  assert.deepEqual(JSON.parse(response.result), JSON.parse(personJson), file);
  onMessage({ data: { ...person, id: 6, mode: "format" } });
  assert.deepEqual(response, { id: 6, result: example }, file);
}

const multilinePerson = await readFile(new URL("../examples/readme/person.multiline.tacit", import.meta.url), "utf8");
const multilinePersonSchema = await readFile(new URL("../examples/readme/person.schema.tacit", import.meta.url), "utf8");
const multilinePersonJson = await readFile(new URL("../examples/readme/person.json", import.meta.url), "utf8");
onMessage({ data: {
  ...common, id: 106, mode: "decode", input: multilinePerson,
  schema: multilinePersonSchema, schemaSyntax: "tacit",
} });
assert.equal(response.error, undefined);
assert.deepEqual(JSON.parse(response.result), JSON.parse(multilinePersonJson));

assert.match(page, /id="playground-layout-comments-true"/);
onMessage({ data: {
  ...common, id: 7, mode: "format", comments: true,
  schema: '{"type":"object","title":"Person","properties":{"name":{"type":"string"}}}',
  input: "$schema person.schema.tacit\n# local note\nname Anna\n",
} });
assert.deepEqual(response, { id: 7, result: "$schema person.schema.tacit\n# Person\n# local note\nname Anna\n" });
assert.match(page, /id="playground-validate"/);
assert.doesNotMatch(page, /id="playground-suggest"/);
assert.match(page, /id="playground-input-help"/);
const enumSchema = '{"type":"object","properties":{"name":{"enum":["Anna Schmidt"]}}}';
onMessage({ data: { ...common, id: 8, schema: enumSchema, mode: "decode", input: "name Nobody", validate: true } });
assert.equal(response.validation.issues[0].path, "/name");
assert.match(response.validation.issues[0].message, /enum/);
assert.match(response.result, /Nobody/);
onMessage({ data: { ...common, id: 9, schema: enumSchema, mode: "decode", input: "name A", kind: "complete", cursor: 6 } });
assert.deepEqual(response, { id: 9, suggestions: [{ label: '"Anna Schmidt"', text: "Anna Schmidt", start: 5, end: 6 }] });

const typo = input.replace(/\bsize(?= {2,}color)/, "sze");
onMessage({ data: { ...common, id: 11, mode: "decode", schemaSyntax: "tacit", schema, input: typo, validate: true } });
const typoRanges = response.diagnostics.filter(({ message }) => /forbidden/.test(message));
assert.ok(typoRanges.length > 0);
for (const { from, to } of typoRanges) assert.equal(typo.slice(from, to), "sze");
onMessage({ data: { ...common, id: 12, mode: "decode", input: "\tname Anna" } });
assert.equal(response.line, 1);
assert.match(response.error, /Tab is not allowed here. Use a space./);

for (const value of ["profile", "true", "false"]) {
  assert.match(page, new RegExp(`id="playground-layout-positional-${value}"[^>]+type="radio"`));
}
assert.doesNotMatch(page, /id="playground-preset"/);
const positionalRequest = {
  ...common, id: 13, mode: "encode", preset: "readable", schema: personSchema, schemaSyntax: "tacit", input: personJson,
};
onMessage({ data: { ...positionalRequest, positional: true } });
assert.match(response.result, /^address 10115 Berlin$/m);
assert.match(response.result, /^name Anna Schmidt$/m);
onMessage({ data: { ...positionalRequest, positional: false } });
assert.match(response.result, /^address$/m);

onMessage({ data: { ...common, id: 14, mode: "decode", schema: "{", input: "name Anna" } });
assert.equal(response.schemaError, true);
assert.match(response.error, /^Schema:/);
assert.equal(response.line, undefined);

for (const id of [
  "playground-case-banner", "playground-case-label", "playground-advanced-panel", "playground-strict",
  "playground-schema-layout", "playground-draft", "playground-layout-inlineLists-profile",
  "playground-layout-inlineMaps-profile", "playground-layout-markers-profile", "playground-list-width",
  "playground-print-width", "playground-schema-ref", "playground-format-config", "playground-registry",
]) {
  assert.match(page, new RegExp(`id="${id}"`));
}

const rowDiagJson = await readFile(
  new URL("../site/public/conformance/draft-0.10/zz-row-and-child-block-diagnostics.json", import.meta.url),
  "utf8",
);
onMessage({ data: { id: 15, kind: "load-case", json: rowDiagJson, slug: "report-an-over-indented-matrix-row-on-the-offending-line" } });
assert.equal(response.loadedCase.name, "Report an over-indented matrix row on the offending line");
assert.equal(response.loadedCase.hasDiagnostic, true);
onMessage({ data: {
  id: 16, mode: "decode", schemaSyntax: "json",
  schema: response.loadedCase.schema, input: response.loadedCase.input, ...response.loadedCase.options,
} });
assert.equal(response.line, 3);
assert.match(response.error, /expected indent 2, got 4/);

onMessage({ data: { id: 17, kind: "load-case", json: rowDiagJson, slug: "report-a-child-block-under-an-integer-on-the-key-line" } });
onMessage({ data: {
  id: 18, mode: "decode", schemaSyntax: "json",
  schema: response.loadedCase.schema, input: response.loadedCase.input, ...response.loadedCase.options,
} });
assert.equal(response.line, 1);
assert.match(response.error, /block not allowed/);

const coreJson = await readFile(new URL("../site/public/conformance/cases/core.json", import.meta.url), "utf8");
onMessage({ data: { id: 19, kind: "load-case", json: coreJson, slug: "strict-mode-rejects-unknown-tacit-annotations" } });
onMessage({ data: {
  id: 20, mode: "decode", schemaSyntax: "json",
  schema: response.loadedCase.schema, input: response.loadedCase.input, ...response.loadedCase.options,
} });
assert.equal(response.schemaError, true);
assert.equal(response.schemaPointer, "/properties/name/x-tacit-postional");

onMessage({ data: { id: 21, kind: "load-case", json: coreJson, slug: "map-colons-do-not-enable-schema-keyword-packing" } });
const metaLightCase = response.loadedCase;
assert.equal(metaLightCase.schema, '"meta-light"');
onMessage({ data: {
  id: 22, mode: "encode", schemaSyntax: "json",
  schema: metaLightCase.schema, input: metaLightCase.value, ...metaLightCase.options,
} });
assert.equal(response.error, undefined);
assert.equal(response.result, metaLightCase.text);

const strictRefJson = await readFile(
  new URL("../site/public/conformance/draft-0.10/strict-local-references.json", import.meta.url),
  "utf8",
);
onMessage({ data: { id: 23, kind: "load-case", json: strictRefJson, slug: "strict-mode-resolves-anchors-from-explicit-targets-reached-through-aliases" } });
onMessage({ data: {
  id: 24, mode: "decode", schemaSyntax: "json",
  schema: response.loadedCase.schema, input: response.loadedCase.input, ...response.loadedCase.options,
} });
assert.equal(response.error, undefined);
assert.deepEqual(JSON.parse(response.result), { p: "42" });

const unicodeSpaceJson = await readFile(
  new URL("../site/public/conformance/draft-0.10/unicode-space.json", import.meta.url),
  "utf8",
);
onMessage({ data: { id: 25, kind: "load-case", json: unicodeSpaceJson, slug: "u180e-stays-unquoted-data-at-either-edge-of-a-bracketed-word" } });
const unicodeSpaceCase = response.loadedCase;
onMessage({ data: {
  id: 26, mode: "encode", schemaSyntax: "json",
  schema: unicodeSpaceCase.schema, input: unicodeSpaceCase.value, ...unicodeSpaceCase.options,
} });
assert.equal(response.error, undefined);
assert.equal(response.result, unicodeSpaceCase.text);

async function runBuiltFixture(fixtureId) {
  const fixture = JSON.parse(await readFile(new URL("../site/public/fixtures/" + fixtureId + ".json", import.meta.url), "utf8"));
  onMessage({
    data: {
      id: 200,
      mode: "format",
      schemaSyntax: "json",
      schema: fixture.schema,
      input: fixture.input,
      ...fixture.options,
    },
  });
  return response;
}

const sidecarResult = await runBuiltFixture("options/format-sidecar");
assert.equal(sidecarResult.error, undefined);
assert.match(sidecarResult.result, /items \[\]/);
assert.match(sidecarResult.result, /sku\s+qty/);

const printWidthResult = await runBuiltFixture("options/print-width");
assert.equal(printWidthResult.error, undefined);
assert.equal(printWidthResult.result, "nums\n  11 22 33\n  44 55 66\n");

const wideMapResult = await runBuiltFixture("options/wide-map");
assert.equal(wideMapResult.error, undefined);
assert.equal(wideMapResult.result, "meta\n  source import\n  version 3\n");

const wideTableResult = await runBuiltFixture("options/wide-table");
assert.equal(wideTableResult.error, undefined);
assert.match(wideTableResult.result, /sku short\n  qty 1/);

const wrappedCommentResult = await runBuiltFixture("comments/wrapped-list-boundary");
assert.equal(wrappedCommentResult.error, undefined);
assert.equal(wrappedCommentResult.result, "nums\n  1 2\n  # Group two\n  3 4\n");

const arrayMarkersResult = await runBuiltFixture("arrays/groups-tables-markers");
assert.equal(arrayMarkersResult.error, undefined);
assert.match(arrayMarkersResult.result, /items/);

const dupErrorResult = await runBuiltFixture("errors/duplicate-continuation");
assert.match(dupErrorResult.error, /line 2: duplicate key "city"/);

const defaultJsonSchema = await readFile(new URL("../site/public/examples/readme/person.schema.json", import.meta.url), "utf8");
const defaultTacitSchema = await readFile(new URL("../site/public/examples/readme/person.schema.tacit", import.meta.url), "utf8");
const defaultTacitInput = await readFile(new URL("../site/public/examples/readme/person.tacit", import.meta.url), "utf8");
const defaultPerson = JSON.parse(await readFile(new URL("../site/public/examples/readme/person.json", import.meta.url), "utf8"));
assert.match(page, /<option value="decode" selected>/);
assert.match(page, /<option value="person-readme" selected>Person \(compact\)<\/option>/);
const exampleOptions = /<select id="playground-example">([\s\S]*?)<\/select>/.exec(page)[1];
assert.deepEqual(
  Array.from(exampleOptions.matchAll(/<option value="([^"]+)"/g), match => match[1]),
  ["person-readme", "person-expanded", "person-multiline", "address-d7", "catalog"],
);
assert.ok(page.includes(defaultTacitInput));
assert.ok(page.includes(defaultTacitSchema));

async function loadBuiltPlaygroundPage(urlSuffix, tag) {
  const elements = new Map();
  const makeElement = (id) => {
    const listeners = new Map();
    const el = {
      id,
      value: "",
      checked: false,
      disabled: false,
      hidden: false,
      open: false,
      href: "",
      _text: "",
      get textContent() { return this._text; },
      set textContent(v) { this._text = String(v ?? ""); },
      children: [],
      classList: { add() {}, remove() {}, toggle() {} },
      setAttribute() {},
      removeAttribute() {},
      addEventListener(type, handler) {
        const handlers = listeners.get(type) ?? [];
        handlers.push(handler);
        listeners.set(type, handlers);
      },
      async trigger(type) {
        for (const handler of listeners.get(type) ?? []) await handler();
      },
      focus() {},
      append(...nodes) {
        for (const node of nodes) this._text += typeof node === "string" ? node : node.textContent;
      },
      replaceChildren(...nodes) {
        this._text = "";
        this.append(...nodes);
      },
    };
    return el;
  };
  const get = (id) => {
    if (!elements.has(id)) elements.set(id, makeElement(id));
    return elements.get(id);
  };
  get("playground-schema-syntax").value = "tacit";
  get("playground-schema").value = defaultTacitSchema;
  get("playground-initial-input").value = defaultTacitInput;
  get("playground-mode").value = "decode";
  get("playground-example").value = "person-readme";
  get("playground-validate").checked = true;
  get("playground-case-banner").hidden = true;
  get("playground-stale").hidden = true;
  get("playground-copy").disabled = true;
  get("playground-reuse").disabled = true;
  get("playground-initial-json").content = {
    querySelector: () => ({ value: defaultJsonSchema }),
  };

  let onOutputReady;
  const outputReady = new Promise((resolve, reject) => {
    const fail = setTimeout(() => reject(new Error(
      `Timed out waiting for ${tag} output (status=${JSON.stringify(get("playground-status").textContent)}, schemaError=${JSON.stringify(get("playground-schema-error").textContent)})`,
    )), 2_000);
    onOutputReady = () => {
      clearTimeout(fail);
      resolve();
    };
  });
  const origReplace = get("playground-output").replaceChildren.bind(get("playground-output"));
  get("playground-output").replaceChildren = (...nodes) => {
    origReplace(...nodes);
    if (get("playground-output").textContent) onOutputReady();
  };
  const outputEl = get("playground-output");
  let outputTextDesc = Object.getOwnPropertyDescriptor(outputEl, "textContent");
  Object.defineProperty(outputEl, "textContent", {
    get: () => outputTextDesc.get.call(outputEl),
    set: (v) => {
      outputTextDesc.set.call(outputEl, v);
      if (v) onOutputReady();
    },
  });

  globalThis.document = {
    activeElement: null,
    getElementById: (id) => get(id),
    createDocumentFragment: () => makeElement("#fragment"),
    createElement: (tagName) => makeElement(tagName),
  };
  globalThis.window = { addEventListener() {} };
  globalThis.location = new URL("https://example.test/playground/" + urlSuffix);
  globalThis.history = { replaceState() {} };
  globalThis.fetch = async (url) => {
    const target = url instanceof URL ? url : new URL(url);
    const fileUrl = target.protocol === "file:" ? target : new URL("../site/public" + target.pathname, import.meta.url);
    const body = await readFile(fileUrl, "utf8");
    return {
      ok: true,
      status: 200,
      text: async () => body,
      json: async () => JSON.parse(body),
    };
  };
  globalThis.Worker = class {
    constructor() {
      this.listeners = { message: [], error: [] };
      this.terminated = false;
    }
    addEventListener(type, cb) {
      this.listeners[type]?.push(cb);
    }
    terminate() {
      this.terminated = true;
    }
    postMessage(data) {
      let reply;
      onWorkerReply = (msg) => { reply = msg; };
      try {
        onMessage({ data });
      } finally {
        onWorkerReply = undefined;
      }
      queueMicrotask(() => {
        if (this.terminated) return;
        for (const cb of this.listeners.message) cb({ data: reply });
      });
    }
  };

  await import(`../site/public/js/playground.mjs?e2e=${tag}`);
  await outputReady;
  return elements;
}

const defaultElements = await loadBuiltPlaygroundPage("", "default-person");
assert.equal(defaultElements.get("playground-output-label").textContent, "JSON output");
assert.equal(defaultElements.get("playground-schema-error").textContent, "");
assert.deepEqual(JSON.parse(defaultElements.get("playground-output").textContent), defaultPerson);

onMessage({ data: {
  ...common, id: 1000, mode: "decode", input: defaultTacitInput, schema: defaultJsonSchema,
} });
assert.equal(response.error, undefined);
assert.deepEqual(JSON.parse(response.result), defaultPerson);

for (const variant of ["expanded", "multiline"]) {
  const input = await readFile(new URL(`../site/public/examples/readme/person.${variant}.tacit`, import.meta.url), "utf8");
  onMessage({ data: {
    ...common, id: 1001, mode: "decode", input, schema: defaultTacitSchema, schemaSyntax: "tacit",
  } });
  assert.equal(response.error, undefined);
  assert.deepEqual(JSON.parse(response.result), defaultPerson);
}

const getDefault = name => defaultElements.get("playground-" + name);
getDefault("mode").value = "format";
await getDefault("mode").trigger("input");
async function waitForFormat() {
  const end = Date.now() + 2_000;
  while (getDefault("copy").disabled && Date.now() < end) await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(getDefault("copy").disabled, false, getDefault("status").textContent + getDefault("schema-error").textContent);
  return getDefault("output").textContent;
}
async function loadPerson(example) {
  getDefault("example").value = example;
  await getDefault("load").trigger("click");
  return waitForFormat();
}
const expectedExpanded = await readFile(new URL("../examples/readme/person.expanded.tacit", import.meta.url), "utf8");
const compact = await loadPerson("person-readme");
assert.notEqual(compact, expectedExpanded);
assert.equal(await loadPerson("person-expanded"), expectedExpanded);
await loadPerson("person-multiline");
assert.equal(await loadPerson("person-expanded"), expectedExpanded);

const schemaDir = await mkdtemp(join(tmpdir(), "tacit-playground-"));
try {
  const schemaFile = join(schemaDir, "person.schema.tacit");
  const cli = fileURLToPath(new URL("../implementations/typescript/dist/cli.js", import.meta.url));
  await writeFile(schemaFile, getDefault("schema").value);
  const dataFile = join(schemaDir, "person.tacit");
  await writeFile(dataFile, getDefault("initial-input").value);
  assert.equal(execFileSync(process.execPath, [cli, "format", schemaFile, dataFile, "--schema-format"], {
    encoding: "utf8",
  }), expectedExpanded);
} finally {
  await rm(schemaDir, { recursive: true, force: true });
}

const positionalOn = getDefault("layout-positional-true");
positionalOn.checked = true;
await positionalOn.trigger("change");
assert.notEqual(await waitForFormat(), expectedExpanded);
assert.match(getDefault("schema").value, /positional true/);
const positionalProfile = getDefault("layout-positional-profile");
positionalProfile.checked = true;
await positionalProfile.trigger("change");
assert.equal(await waitForFormat(), expectedExpanded);

const caseElements = await loadBuiltPlaygroundPage(
  "?case=draft-0.10/profiles#reading-profile-writes-a-positional-address",
  "case",
);
assert.equal(caseElements.get("playground-case-banner").hidden, false);
assert.equal(caseElements.get("playground-case-label").textContent, "Conformance case:");
assert.equal(caseElements.get("playground-case-name").textContent, "reading profile writes a positional address");
assert.equal(caseElements.get("playground-mode").value, "decode");
assert.equal(caseElements.get("playground-initial-input").value, "address 10115 Berlin\n");
assert.equal(caseElements.get("playground-strict").checked, true);
assert.equal(caseElements.get("playground-schema-layout").disabled, true);
assert.equal(caseElements.get("playground-schema-error").textContent, "");
assert.equal(caseElements.get("playground-status").textContent, "");
assert.deepEqual(
  JSON.parse(caseElements.get("playground-output").textContent),
  { address: { zip: "10115", city: "Berlin" } },
);

const fixtureElements = await loadBuiltPlaygroundPage("?fixture=options/print-width", "fixture");
assert.equal(fixtureElements.get("playground-case-banner").hidden, false);
assert.equal(fixtureElements.get("playground-case-label").textContent, "Formatting fixture:");
assert.equal(fixtureElements.get("playground-mode").value, "format");
assert.equal(fixtureElements.get("playground-print-width").value, "12");
assert.equal(fixtureElements.get("playground-list-width").value, "12");
assert.equal(fixtureElements.get("playground-output").textContent, "nums\n  11 22 33\n  44 55 66\n");
