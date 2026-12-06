import grammar from "./tacit-grammar.mjs";
import { compilePatterns, tokenizeTacit } from "./tacit-highlight.mjs";

const modes = {
  format: { input: "Tacit input", output: "Formatted Tacit", reuse: "format" },
  decode: { input: "Tacit input", output: "JSON output", reuse: "encode" },
  encode: { input: "JSON input", output: "Tacit output", reuse: "decode" },
};
const examples = {
  person: { tacit: "person.intro.tacit", json: "person.intro.json", schema: "person.schema", preset: "readable" },
  "person-compact": { tacit: "person.intro.compact.tacit", json: "person.intro.json", schema: "person.schema", preset: "compact" },
  "person-full": { tacit: "person.a.tacit", json: "person.json", schema: "person.schema" },
  "person-positional": { tacit: "person.intro.positional.tacit", json: "person.intro.json", schema: "person.schema", preset: "compact", positional: true },
  "person-multiline": { tacit: "readme/person.multiline.tacit", json: "readme/person.json", schema: "readme/person.schema", preset: "readable" },
  "person-table": { tacit: "person.b.tacit", json: "person.json", schema: "person.schema" },
  "address-d7": { tacit: "d7/address.tacit", json: "d7/address.json", schema: "d7/address.schema", preset: "readable", positional: true },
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
const packFields = element("pack-fields");
const packRoot = element("pack-root");
const positional = element("positional");
const formattingPreset = () => !packFields.checked ? "default" : packRoot.checked ? "compact" : "readable";
const positionalHelp = element("positional-help");
const tables = element("tables");
const comments = element("comments");
const commentsHelp = element("comments-help");
const validate = element("validate");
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

fallbackInput.addEventListener("input", schedule);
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
      onChange: schedule,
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
      id, kind: "complete", cursor: context.pos, input: context.state.doc.toString(),
      schema: schema.value, schemaSyntax: activeSchemaSyntax, preset: formattingPreset(), positional: positional.checked, tables: tables.checked,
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
  packFields.disabled = mode.value === "decode";
  packRoot.disabled = packFields.disabled || !packFields.checked;
  positional.disabled = mode.value === "decode";
  positionalHelp.hidden = !positional.checked || positional.disabled;
  tables.disabled = mode.value === "decode";
  comments.disabled = mode.value === "decode";
  commentsHelp.hidden = comments.checked || comments.disabled;
  timer = setTimeout(() => {
    if (inFlight) stopWorker();
    if (!worker) worker = createWorker();
    inFlight = { id, mode: mode.value };
    deadline = setTimeout(() => failWorker("Processing took too long."), processingLimit);
    worker.postMessage({
      ...inFlight, input: input.value, schema: schema.value, schemaSyntax: activeSchemaSyntax,
      preset: formattingPreset(), positional: positional.checked, tables: tables.checked, comments: comments.checked, validate: validate.checked,
    });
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

for (const field of [schema, mode, packFields, packRoot, positional, tables, comments, validate]) field.addEventListener("input", updateContext);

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
load.addEventListener("click", async () => {
  const current = requestId;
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
    const [data, tacit, json] = await Promise.all([
      read(selectedExample[format]), read(selectedExample.schema + ".tacit"), read(selectedExample.schema + ".json"),
    ]);
    if (current !== requestId) return;
    input.value = data;
    if (selectedExample.preset) {
      packFields.checked = true;
      packRoot.checked = selectedExample.preset === "compact";
      positional.checked = selectedExample.positional ?? false;
    }
    schemaDrafts = { tacit, json };
    schema.value = schemaDrafts[activeSchemaSyntax];
    updateContext();
    status.textContent = "Example loaded.";
  } catch {
    if (current === requestId) status.textContent = "Could not load the example.";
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
  input.value = result;
  mode.value = modes[mode.value].reuse;
  updateContext();
  input.focus();
});

schedule();
