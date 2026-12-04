import grammar from "./tacit-grammar.mjs";
import { compilePatterns, tokenizeTacit } from "./tacit-highlight.mjs";

const modes = {
  format: { input: "Tacit input", output: "Formatted Tacit", reuse: "format" },
  decode: { input: "Tacit input", output: "JSON output", reuse: "encode" },
  encode: { input: "JSON input", output: "Tacit output", reuse: "decode" },
};
const examples = {
  person: { tacit: "person.b.tacit", json: "person.json", schema: "person.schema.json" },
  catalog: { tacit: "catalog/catalog.tacit", json: "catalog/catalog.json", schema: "catalog/catalog.schema.json" },
};
const rules = compilePatterns(grammar);
const element = name => document.getElementById("playground-" + name);
const input = element("input");
const schema = element("schema");
const mode = element("mode");
const compact = element("compact");
const tables = element("tables");
const output = element("output");
const status = element("status");
const copy = element("copy");
const reuse = element("reuse");
const load = element("load");
const example = element("example");
const worker = new Worker(new URL("./playground-worker.mjs", import.meta.url), { type: "module" });

let requestId = 0;
let timer;
let result;

function clearResult() {
  result = undefined;
  output.textContent = "";
  copy.disabled = true;
  reuse.disabled = true;
}

function schedule() {
  const id = ++requestId;
  clearTimeout(timer);
  clearResult();
  status.textContent = "";
  const selection = modes[mode.value];
  element("input-label").textContent = selection.input;
  element("output-label").textContent = selection.output;
  compact.disabled = mode.value === "decode";
  tables.disabled = mode.value === "decode";
  output.classList.toggle("language-tacit", mode.value !== "decode");
  timer = setTimeout(() => {
    worker.postMessage({
      id, mode: mode.value, input: input.value, schema: schema.value,
      compact: compact.checked, tables: tables.checked,
    });
  }, 180);
}

function showText(text) {
  if (mode.value === "decode") {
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

worker.addEventListener("message", ({ data }) => {
  if (data.id !== requestId) return;
  if (data.error !== undefined) {
    status.textContent = data.error;
    return;
  }
  result = data.result;
  showText(result);
  copy.disabled = false;
  reuse.disabled = false;
  status.textContent = "Result updated.";
});
worker.addEventListener("error", () => {
  clearResult();
  status.textContent = "The playground could not start. Reload the page to try again.";
});

for (const field of [input, schema, mode, compact, tables]) field.addEventListener("input", schedule);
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
