import grammar from "./tacit-grammar.mjs";
import { compilePatterns, tokenizeTacit } from "./tacit-highlight.mjs";

const modes = {
  format: { input: "Tacit input", output: "Formatted Tacit", reuse: "format" },
  decode: { input: "Tacit input", output: "JSON output", reuse: "encode" },
  encode: { input: "JSON input", output: "Tacit output", reuse: "decode" },
};
const personFiles = { json: "readme/person.json", schema: "readme/person.schema" };
const examples = {
  "person-readme": { ...personFiles, tacit: "readme/person.tacit" },
  "person-expanded": { ...personFiles, tacit: "readme/person.expanded.tacit", layout: "expanded" },
  "person-multiline": { ...personFiles, tacit: "readme/person.multiline.tacit" },
  "address-d7": { tacit: "d7/address.tacit", json: "d7/address.json", schema: "d7/address.schema" },
  catalog: { tacit: "catalog/catalog.tacit", json: "catalog/catalog.json", schema: "catalog/catalog.schema" },
};
const rules = compilePatterns(grammar);
const element = name => document.getElementById("playground-" + name);

const schema = element("schema");
const schemaPanel = element("schema-panel");
const schemaError = element("schema-error");
const schemaSyntax = element("schema-syntax");
let schemaDrafts = {
  tacit: schema.value,
  json: element("initial-json").content.querySelector("textarea").value,
};
let activeSchemaSyntax = schemaSyntax.value;
schema.value = schemaDrafts[activeSchemaSyntax];
const mode = element("mode");
const schemaLayout = element("schema-layout");
const layoutSelects = ["profile", "packing"].map(field => [field, element("layout-" + field)]);
const layoutRadios = ["positional", "tables", "comments", "inlineLists", "inlineMaps", "markers"]
  .map(field => [field, ["profile", "true", "false"].map(value => [value, element(`layout-${field}-${value}`)])]);
let externalOptions;
let layoutState;
let layoutEdit = 0;
const validate = element("validate");
const caseBanner = element("case-banner");
const caseLabel = element("case-label");
const caseName = element("case-name");
const caseLink = element("case-link");
const advancedPanel = element("advanced-panel");
const strict = element("strict");
const draft = element("draft");
const listWidth = element("list-width");
const printWidth = element("print-width");
const schemaRef = element("schema-ref");
const formatConfig = element("format-config");
const registry = element("registry");
const validationStatus = element("validation");
const uncheckedStatus = element("unchecked");
const output = element("output");
const status = element("status");
const stale = element("stale");
const copy = element("copy");
const copyStatus = element("copy-status");
const reuse = element("reuse");
const load = element("load");
const example = element("example");
const processingLimit = 5_000;
let worker;
let inFlight;
let deadline;
let requestId = 0;
let timer;
let result;
let verbatimInput;
let caseLoadId = 0;
let completionWorker;
let completionRequest;
let completionId = 0;

const fallbackInput = element("initial-input");
const inputHelp = element("input-help");
let input = fallbackInput;
let diagnostics = { ranges: [] };

function setDiagnostics(ranges = [], line) {
  diagnostics = { ranges, line };
  input.setDiagnostics?.(diagnostics);
}

function onInputChange() {
  verbatimInput = undefined;
  schedule();
}

fallbackInput.addEventListener("input", onInputChange);
fallbackInput.addEventListener("focus", async () => {
  try {
    const { createPlaygroundEditor } = await import("./playground-editor.mjs");
    const focused = document.activeElement === fallbackInput;
    const { selectionStart, selectionEnd, selectionDirection } = fallbackInput;
    const backward = selectionDirection === "backward";
    input = createPlaygroundEditor({
      parent: element("input"),
      value: fallbackInput.value,
      selection: { anchor: backward ? selectionEnd : selectionStart, head: backward ? selectionStart : selectionEnd },
      onChange: onInputChange,
      requestCompletions,
    });
    input.setDiagnostics(diagnostics);
    fallbackInput.remove();
    inputHelp.hidden = mode.value === "encode";
    if (focused) input.focus();
  } catch (error) {
    console.error("Could not load the Playground editor", error);
  }
}, { once: true });

function finishCompletion(items, stop = false) {
  const request = completionRequest;
  completionRequest = undefined;
  if (stop) {
    completionWorker?.terminate();
    completionWorker = undefined;
  }
  if (request) {
    clearTimeout(request.deadline);
    request.resolve(items);
  }
}

function buildRequest() {
  return {
    ...(externalOptions ?? { schemaFormat: true }),
    mode: mode.value,
    input: verbatimInput ?? input.value,
    schema: schema.value,
    schemaSyntax: activeSchemaSyntax,
    validate: validate.checked,
    ...(!externalOptions && { showSchemaLayout: true }),
    ...(strict.checked && { strict: true }),
    ...(draft.value && { draft: draft.value }),
    ...(externalOptions && listWidth.value.trim() !== "" && { listWidth: Number(listWidth.value) }),
    ...(externalOptions && printWidth.value.trim() !== "" && { printWidth: Number(printWidth.value) }),
    ...(externalOptions && schemaRef.value !== "" && { schemaRef: schemaRef.value }),
    ...(externalOptions && formatConfig.value.trim() && { formatConfig: formatConfig.value }),
    ...(registry.value.trim() && { registry: registry.value }),
  };
}

function requestCompletions(context) {
  if (mode.value === "encode" || context.aborted) return [];
  if (completionRequest) finishCompletion([]);
  if (!completionWorker) {
    const instance = new Worker(new URL("./playground-worker.mjs", import.meta.url), { type: "module" });
    completionWorker = instance;
    instance.addEventListener("message", ({ data }) => {
      if (completionWorker === instance && data.id === completionRequest?.id) {
        finishCompletion(data.suggestions ?? []);
      }
    });
    instance.addEventListener("error", () => {
      if (completionWorker === instance) finishCompletion([], true);
    });
  }
  const id = ++completionId;
  return new Promise(resolve => {
    completionRequest = { id, resolve, deadline: setTimeout(() => finishCompletion([], true), processingLimit) };
    context.addEventListener("abort", () => {
      if (completionRequest?.id === id) finishCompletion([]);
    }, { onDocChange: true });
    completionWorker.postMessage({
      ...buildRequest(),
      id, kind: "complete", cursor: context.pos, input: context.state.doc.toString(),
    });
  });
}

function updateContext() {
  finishCompletion([]);
  input.closeCompletion?.();
  inputHelp.hidden = input === fallbackInput || mode.value === "encode";
  schedule();
}

function stopWorker() {
  clearTimeout(deadline);
  worker?.terminate();
  worker = undefined;
  inFlight = undefined;
}

function failWorker(message) {
  const failed = inFlight;
  stopWorker();
  if (failed?.id === requestId) {
    copyStatus.textContent = message;
    copyStatus.classList.add("playground-error");
  }
}

function createWorker() {
  const instance = new Worker(new URL("./playground-worker.mjs", import.meta.url), { type: "module" });
  instance.addEventListener("message", ({ data }) => {
    if (worker !== instance || data.id !== inFlight?.id) return;
    clearTimeout(deadline);
    const completed = inFlight;
    inFlight = undefined;
    if (data.id === requestId) {
      layoutState = data.schemaLayout;
      renderSchemaLayout();
      setDiagnostics(data.diagnostics, data.line);
      if (data.schemaError) {
        schemaPanel.open = true;
        schemaError.textContent = data.error;
        schema.setAttribute("aria-invalid", "true");
      } else if (data.error !== undefined) {
        status.textContent = data.error;
        status.classList.add("playground-error");
      } else {
        if (data.validation) {
          const { issues, unchecked } = data.validation;
          const summary = issues.length ? issues.map(issue => `${issue.path || "/"}: ${issue.message}`).join("\n")
            : unchecked.length ? "No issues found in the rules checked." : "Valid (supported assertions).";
          validationStatus.textContent = summary;
          validationStatus.classList.toggle("playground-error", issues.length > 0);
          uncheckedStatus.textContent = unchecked.length ? `Not checked: ${unchecked.join(", ")}` : "";
        }
        result = data.result;
        element("output-label").textContent = modes[completed.mode].output;
        output.classList.toggle("language-tacit", completed.mode !== "decode");
        showText(result, completed.mode);
        stale.hidden = true;
        copy.disabled = false;
        reuse.disabled = false;
      }
    }
  });
  instance.addEventListener("error", () => {
    if (worker === instance) failWorker("The playground worker could not process the input. Try again.");
  });
  return instance;
}

function schedule() {
  const id = ++requestId;
  clearTimeout(timer);
  stale.hidden = result === undefined;
  copy.disabled = true;
  reuse.disabled = true;
  status.textContent = "";
  copyStatus.textContent = "";
  copyStatus.classList.remove("playground-error");
  schemaError.textContent = "";
  schema.removeAttribute("aria-invalid");
  validationStatus.textContent = "";
  uncheckedStatus.textContent = "";
  status.classList.remove("playground-error");
  validationStatus.classList.remove("playground-error");
  setDiagnostics();
  element("input-label").textContent = modes[mode.value].input;
  if (result === undefined) element("output-label").textContent = modes[mode.value].output;
  schemaLayout.disabled = true;
  for (const field of [listWidth, printWidth, schemaRef, formatConfig]) {
    field.disabled = !externalOptions;
  }
  const request = buildRequest();
  timer = setTimeout(() => {
    if (inFlight) stopWorker();
    if (!worker) worker = createWorker();
    inFlight = { id, mode: request.mode };
    deadline = setTimeout(() => failWorker("Processing took too long."), processingLimit);
    worker.postMessage({ id, ...request });
  }, 180);
}

function showText(text, completedMode) {
  if (completedMode === "decode") {
    output.textContent = text;
    return;
  }
  const fragment = document.createDocumentFragment();
  for (const token of tokenizeTacit(text, rules)) {
    if (!token.style) {
      fragment.append(token.text);
      continue;
    }
    const span = document.createElement("span");
    span.className = "tacit-" + token.style;
    span.textContent = token.text;
    fragment.append(span);
  }
  output.replaceChildren(fragment);
}

function renderSchemaLayout() {
  schemaLayout.disabled = !layoutState || Boolean(externalOptions) || mode.value === "decode";
  for (const [field, select] of layoutSelects) {
    select.value = String((field === "profile" ? layoutState?.profile : layoutState?.defaults[field]) ?? "");
  }
  for (const [field, radios] of layoutRadios) {
    const value = String(layoutState?.defaults[field] ?? "profile");
    for (const [choice, radio] of radios) radio.checked = value === choice;
  }
}

async function changeSchemaLayout(field, value) {
  const revision = ++layoutEdit;
  const before = schema.value;
  const syntax = activeSchemaSyntax;
  schemaLayout.disabled = true;
  const current = requestId;
  try {
    const updated = await editSchemaInWorker(before, syntax, field, value);
    if (revision !== layoutEdit || current !== requestId || before !== schema.value || syntax !== activeSchemaSyntax) return;
    schema.value = updated;
    schemaDrafts[syntax] = updated;
    updateContext();
  } catch (error) {
    if (revision !== layoutEdit || current !== requestId) return;
    renderSchemaLayout();
    schemaPanel.open = true;
    schemaError.textContent = error.message;
  }
}

for (const [field, select] of layoutSelects) {
  select.addEventListener("change", () => changeSchemaLayout(field, select.value));
}
for (const [field, radios] of layoutRadios) {
  for (const [value, radio] of radios) {
    radio.addEventListener("change", () => {
      if (radio.checked) return changeSchemaLayout(field, value === "profile" ? "" : value);
    });
  }
}
for (const field of [
  schema, mode, validate, strict, draft, listWidth, printWidth, schemaRef, formatConfig, registry,
]) field.addEventListener("input", updateContext);

function selectSchemaDraft() {
  schemaDrafts[activeSchemaSyntax] = schema.value;
  activeSchemaSyntax = schemaSyntax.value;
  schema.value = schemaDrafts[activeSchemaSyntax];
  updateContext();
}

schemaSyntax.addEventListener("input", selectSchemaDraft);
schema.addEventListener("paste", event => {
  if (activeSchemaSyntax !== "tacit") return;
  const text = event.clipboardData?.getData("text/plain");
  if (!text || !/^(?:\s*\{|\s*(?:true|false)\s*$)/.test(text)) return;

  try {
    JSON.parse(text);
  } catch {
    return;
  }
  event.preventDefault();
  schemaDrafts.json = text;
  schemaSyntax.value = "json";
  selectSchemaDraft();
  status.textContent = "Pasted schema. Switched to JSON.";
});

function resetAdvancedOptions() {
  externalOptions = undefined;
  strict.checked = false;
  draft.value = "";
  listWidth.value = "";
  printWidth.value = "";
  schemaRef.value = "";
  formatConfig.value = "";
  registry.value = "";
  advancedPanel.open = false;
  caseBanner.hidden = true;
  verbatimInput = undefined;
}

function applyExternalOptions(opts) {
  externalOptions = {
    compact: opts.compact, positional: opts.positional, tables: opts.tables, comments: opts.comments,
    schemaFormat: opts.schemaFormat, inlineLists: opts.inlineLists, inlineMaps: opts.inlineMaps, markers: opts.markers,
  };
  strict.checked = opts.strict ?? false;
  draft.value = opts.draft ?? "";
  listWidth.value = opts.listWidth === undefined ? "" : String(opts.listWidth);
  printWidth.value = opts.printWidth === undefined ? "" : String(opts.printWidth);
  schemaRef.value = opts.schemaRef ?? "";
  formatConfig.value = opts.formatConfig ?? "";
  registry.value = opts.registry ?? "";
  advancedPanel.open = Boolean(
    opts.strict || opts.schemaFormat || opts.draft ||
    opts.inlineLists !== undefined || opts.inlineMaps !== undefined || opts.markers !== undefined ||
    opts.listWidth !== undefined || opts.printWidth !== undefined ||
    opts.schemaRef !== undefined || opts.formatConfig || opts.registry,
  );
}

function applyExternalDocument({ documentMode, documentSchema, documentInput, options, label, name, linkText, linkHref }) {
  resetAdvancedOptions();
  result = undefined;
  output.textContent = "";
  stale.hidden = true;
  mode.value = documentMode;
  validate.checked = false;
  schemaSyntax.value = "json";
  activeSchemaSyntax = "json";
  schemaDrafts = { tacit: "", json: documentSchema };
  schema.value = documentSchema;
  input.value = documentInput;
  verbatimInput = documentInput;

  applyExternalOptions(options);
  caseLabel.textContent = label;
  caseName.textContent = name;
  caseLink.textContent = linkText;
  caseLink.href = linkHref;
  caseBanner.hidden = false;
  updateContext();
}

function applyLoadedCase(caseFile, loadedCase) {
  applyExternalDocument({
    documentMode: "decode",
    documentSchema: loadedCase.schema,
    documentInput: loadedCase.input,
    options: loadedCase.options,
    label: "Conformance case:",
    name: loadedCase.name,
    linkText: "View case documentation",
    linkHref: "../conformance/cases/" + caseFile + "/#" + encodeURIComponent(loadedCase.slug),
  });
}

function applyLoadedFixture(fixtureId, loadedFixture) {
  applyExternalDocument({
    documentMode: "format",
    documentSchema: loadedFixture.schema,
    documentInput: loadedFixture.input,
    options: loadedFixture.options ?? {},
    label: "Formatting fixture:",
    name: loadedFixture.title,
    linkText: "View fixture documentation",
    linkHref: "../fixtures/" + fixtureId + "/",
  });
}

function requestFromWorker(request) {
  return new Promise((resolve, reject) => {
    const loader = new Worker(new URL("./playground-worker.mjs", import.meta.url), { type: "module" });
    const timeout = setTimeout(() => {
      loader.terminate();
      reject(new Error("The Playground request timed out."));
    }, processingLimit);
    loader.addEventListener("message", ({ data }) => {
      if (data.id !== request.id) return;
      clearTimeout(timeout);
      loader.terminate();
      if (data.error !== undefined) reject(new Error(data.error));
      else resolve(data);
    });
    loader.addEventListener("error", () => {
      clearTimeout(timeout);
      loader.terminate();
      reject(new Error("Could not process the Playground request."));
    });
    loader.postMessage(request);
  });
}

function loadCaseInWorker(json, slug, id) {
  return requestFromWorker({ id, kind: "load-case", json, slug }).then(data => data.loadedCase);
}

function editSchemaInWorker(schema, schemaSyntax, layoutField, layoutValue) {
  return requestFromWorker({ id: 1, kind: "edit-layout", schema, schemaSyntax, layoutField, layoutValue })
    .then(data => data.schema);
}

async function loadConformanceFromUrl() {
  const params = new URLSearchParams(location.search);
  const caseFile = params.get("case");
  if (!caseFile) return false;
  if (!/^(?:cases|draft-0\.10)\/[A-Za-z0-9._-]+$/.test(caseFile) || caseFile.includes("..")) {
    status.textContent = "Invalid conformance case path.";
    status.classList.add("playground-error");
    return true;
  }
  const loadTicket = ++caseLoadId;
  let anchor = "";
  if (location.hash.length > 1) {
    try { anchor = decodeURIComponent(location.hash.slice(1)); }
    catch {
      status.textContent = "Invalid conformance case anchor.";
      status.classList.add("playground-error");
      return true;
    }
  } else {
    anchor = params.get("slug") ?? "";
  }
  status.textContent = "Loading conformance case…";
  status.classList.remove("playground-error");
  try {
    const response = await fetch(new URL("../conformance/" + caseFile + ".json", import.meta.url));
    if (!response.ok) throw new Error(`Could not fetch conformance case (${response.status}).`);
    const json = await response.text();
    const loadedCase = await loadCaseInWorker(json, anchor, loadTicket);
    if (loadTicket !== caseLoadId) return true;
    applyLoadedCase(caseFile, loadedCase);
  } catch (error) {
    if (loadTicket !== caseLoadId) return true;
    resetAdvancedOptions();
    status.textContent = error instanceof Error ? error.message : String(error);
    status.classList.add("playground-error");
  }
  return true;
}

async function loadFixtureFromUrl() {
  const params = new URLSearchParams(location.search);
  const fixtureId = params.get("fixture");
  if (!fixtureId) return false;
  if (!/^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/.test(fixtureId) || fixtureId.includes("..")) {
    status.textContent = "Invalid formatting fixture path.";
    status.classList.add("playground-error");
    return true;
  }
  const loadTicket = ++caseLoadId;
  status.textContent = "Loading formatting fixture…";
  status.classList.remove("playground-error");
  try {
    const response = await fetch(new URL("../fixtures/" + fixtureId + ".json", import.meta.url));
    if (!response.ok) throw new Error(`Could not fetch formatting fixture (${response.status}).`);
    const loadedFixture = await response.json();
    if (loadTicket !== caseLoadId) return true;
    applyLoadedFixture(fixtureId, loadedFixture);
  } catch (error) {
    if (loadTicket !== caseLoadId) return true;
    resetAdvancedOptions();
    status.textContent = error instanceof Error ? error.message : String(error);
    status.classList.add("playground-error");
  }
  return true;
}

load.addEventListener("click", async () => {
  const current = requestId;
  const loadTicket = ++caseLoadId;
  const selectedExample = examples[example.value];
  const format = mode.value === "encode" ? "json" : "tacit";
  load.disabled = true;
  status.textContent = "Loading example…";
  try {
    const read = async file => {
      const response = await fetch(new URL("../examples/" + file, import.meta.url));
      if (!response.ok) throw new Error("Could not load the example.");
      return response.text();
    };
    let [data, tacit, json] = await Promise.all([
      read(selectedExample[format]), read(selectedExample.schema + ".tacit"), read(selectedExample.schema + ".json"),
    ]);
    if (selectedExample.layout) {
      [tacit, json] = await Promise.all([
        editSchemaInWorker(tacit, "tacit", selectedExample.layout, ""),
        editSchemaInWorker(json, "json", selectedExample.layout, ""),
      ]);
    }
    if (current !== requestId || loadTicket !== caseLoadId) return;
    resetAdvancedOptions();
    const currentParams = new URLSearchParams(location.search);
    if (currentParams.has("case") || currentParams.has("fixture")) {
      const url = new URL(location.href);
      url.searchParams.delete("case");
      url.searchParams.delete("slug");
      url.searchParams.delete("fixture");
      url.hash = "";
      history.replaceState(null, "", url);
    }
    input.value = data;
    schemaDrafts = { tacit, json };
    schema.value = schemaDrafts[activeSchemaSyntax];
    updateContext();
    status.textContent = "Example loaded.";
  } catch {
    if (current === requestId && loadTicket === caseLoadId) status.textContent = "Could not load the example.";
  } finally {
    load.disabled = false;
  }
});

copy.addEventListener("click", async () => {
  if (result === undefined) return;
  try {
    await navigator.clipboard.writeText(result);
    copyStatus.textContent = "Copied.";
  } catch {
    copyStatus.textContent = "Could not copy automatically. Select the result to copy it.";
  }
});
reuse.addEventListener("click", () => {
  if (result === undefined) return;
  verbatimInput = undefined;
  input.value = result;
  mode.value = modes[mode.value].reuse;
  updateContext();
  input.focus();
});

const initialParams = new URLSearchParams(location.search);
if (initialParams.get("case")) loadConformanceFromUrl();
else if (initialParams.get("fixture")) loadFixtureFromUrl();
else schedule();

window.addEventListener("hashchange", () => {
  if (new URLSearchParams(location.search).get("case")) loadConformanceFromUrl();
});
