import grammar from "./tacit-grammar.mjs";
import { compilePatterns, tokenizeTacit } from "./tacit-highlight.mjs";

const modes = {
  format: { input: "Tacit input", output: "Formatted Tacit", reuse: "format" },
  decode: { input: "Tacit input", output: "JSON output", reuse: "encode" },
  encode: { input: "JSON input", output: "Tacit output", reuse: "decode" },
};
const examples = {
  person: { tacit: "person.a.tacit", json: "person.json", schema: "person.schema.json" },
  "person-positional": { tacit: "person.b.tacit", json: "person.json", schema: "person.schema.json" },
  catalog: { tacit: "catalog/catalog.tacit", json: "catalog/catalog.json", schema: "catalog/catalog.schema.json" },
};
const rules = compilePatterns(grammar);
const element = name => document.getElementById("playground-" + name);
const input = element("input");
const schema = element("schema");
const mode = element("mode");
const preset = element("preset");
const tables = element("tables");
const output = element("output");
const status = element("status");
const stale = element("stale");
const copy = element("copy");
const reuse = element("reuse");
const load = element("load");
const example = element("example");
const processingLimit = 5_000;
let worker;
let inFlight;
let queued;
let deadline;
let requestId = 0;
let timer;
let result;

function startNext() {
  if (!queued || inFlight) return;
  if (!worker) worker = createWorker();
  inFlight = queued;
  queued = undefined;
  deadline = setTimeout(() => resetWorker("Processing took too long."), processingLimit);
  worker.postMessage(inFlight);
}

function resetWorker(message) {
  const failed = inFlight;
  clearTimeout(deadline);
  worker?.terminate();
  worker = undefined;
  inFlight = undefined;
  if (failed?.id === requestId) status.textContent = message;
  startNext();
}

function createWorker() {
  const instance = new Worker(new URL("./playground-worker.mjs", import.meta.url), { type: "module" });
  instance.addEventListener("message", ({ data }) => {
    if (worker !== instance || data.id !== inFlight?.id) return;
    clearTimeout(deadline);
    const completed = inFlight;
    inFlight = undefined;
    if (data.id === requestId) {
      if (data.error !== undefined) status.textContent = data.error;
      else {
        result = data.result;
        element("output-label").textContent = modes[completed.mode].output;
        output.classList.toggle("language-tacit", completed.mode !== "decode");
        showText(result, completed.mode);
        stale.hidden = true;
        copy.disabled = false;
        reuse.disabled = false;
      }
    }
    startNext();
  });
  instance.addEventListener("error", () => {
    if (worker === instance) resetWorker("The playground worker could not process the input. Try again.");
  });
  return instance;
}

function schedule() {
  const id = ++requestId;
  clearTimeout(timer);
  queued = undefined;
  stale.hidden = result === undefined;
  copy.disabled = true;
  reuse.disabled = true;
  status.textContent = "";
  element("input-label").textContent = modes[mode.value].input;
  if (result === undefined) element("output-label").textContent = modes[mode.value].output;
  preset.disabled = mode.value === "decode";
  tables.disabled = mode.value === "decode";
  timer = setTimeout(() => {
    queued = {
      id, mode: mode.value, input: input.value, schema: schema.value,
      preset: preset.value, tables: tables.checked,
    };
    startNext();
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

for (const field of [input, schema, mode, preset, tables]) field.addEventListener("input", schedule);
load.addEventListener("click", async () => {
  const current = requestId;
  const preset = examples[example.value];
  const format = mode.value === "encode" ? "json" : "tacit";
  load.disabled = true;
  status.textContent = "Loading example…";
  try {
    const read = async file => {
      const response = await fetch(new URL("../examples/" + file, import.meta.url));
      if (!response.ok) throw new Error("Could not load the example.");
      return response.text();
    };
    const [data, definition] = await Promise.all([read(preset[format]), read(preset.schema)]);
    if (current !== requestId) return;
    input.value = data;
    schema.value = definition;
    schedule();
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
    status.textContent = "Copied.";
  } catch {
    status.textContent = "Could not copy automatically. Select the result to copy it.";
  }
});
reuse.addEventListener("click", () => {
  if (result === undefined) return;
  input.value = result;
  mode.value = modes[mode.value].reuse;
  schedule();
  input.focus();
});

schedule();
