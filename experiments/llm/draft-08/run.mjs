import { mkdirSync, readFileSync, writeFileSync, readdirSync, renameSync } from "node:fs";
import { join } from "node:path";
import { createHash } from "node:crypto";

const [workspace, output, model, ...selected] = process.argv.slice(2);
const endpoint = process.env.TACIT_BENCHMARK_ENDPOINT;
if (!workspace || !output || !model || !endpoint) {
  throw new Error("Usage: set TACIT_BENCHMARK_ENDPOINT and run node run.mjs WORKSPACE OUTPUT MODEL [CASE_ID ...]");
}

const url = new URL(endpoint);
const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
if (url.username || url.password || url.search || url.hash ||
    (url.protocol !== "https:" && !(local && url.protocol === "http:"))) {
  throw new Error("Use an HTTPS completion endpoint, or HTTP on localhost for a test server.");
}
const apiKey = process.env.TACIT_BENCHMARK_API_KEY;
const promptDir = join(workspace, "prompts");
const available = new Set(readdirSync(promptDir).filter(file => file.endsWith(".md")).sort().map(file => file.slice(0, -3)));
const ids = [...new Set(selected.length ? selected : available)];
if (ids.length === 0 || ids.some(id => !available.has(id))) throw new Error("Unknown or empty prompt selection.");

const manifest = readFileSync(join(workspace, "manifest.json"), "utf8");
const { revision, dirty } = JSON.parse(manifest);
const settings = { model, endpoint: url.href, revision, dirty, temperature: 0 };
mkdirSync(output, { recursive: true });

function optionalJson(path) {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
}

function writeJson(path, data) {
  writeFileSync(path + ".tmp", JSON.stringify(data, null, 2) + "\n");
  renameSync(path + ".tmp", path);
}

const metadataPath = join(output, "run.json");
const savedSettings = optionalJson(metadataPath);
if (savedSettings && JSON.stringify(savedSettings) !== JSON.stringify(settings)) {
  throw new Error("Run settings changed. Use a fresh output directory for another model or revision.");
}
writeJson(metadataPath, settings);
const usagePath = join(output, "usage.json");
const usage = optionalJson(usagePath) ?? {};
for (const id of ids) {
  const prompt = readFileSync(join(promptDir, id + ".md"), "utf8");
  const promptHash = createHash("sha256").update(prompt).digest("hex");
  const resultPath = join(output, id + ".result.json");
  let result = optionalJson(resultPath);
  if (result && result.promptHash !== promptHash) throw new Error(`Prompt changed for ${id}. Use a fresh output directory.`);
  if (!result) {
    const response = await fetch(url, {
      method: "POST",
      redirect: "error",
      headers: { "content-type": "application/json", ...(apiKey ? { authorization: `Bearer ${apiKey}` } : {}) },
      body: JSON.stringify({ model, temperature: settings.temperature, messages: [{ role: "user", content: prompt }] }),
      signal: AbortSignal.timeout(120_000),
    });
    if (!response.ok) throw new Error(`Completion failed for ${id}: HTTP ${response.status}.`);
    const data = await response.json();
    const text = data.choices?.[0]?.message?.content;
    if (typeof text !== "string") throw new Error(`Missing response text for ${id}.`);
    const { prompt_tokens: inputTokens, completion_tokens: outputTokens } = data.usage ?? {};
    const tokens = [inputTokens, outputTokens].every(value => Number.isSafeInteger(value) && value >= 0)
      ? { inputTokens, outputTokens } : undefined;
    result = { promptHash, model: data.model ?? model, text, tokens };
    writeJson(resultPath, result);
  }

  writeFileSync(join(output, id + ".txt"), result.text);
  if (result.tokens) usage[id] = result.tokens;
  else delete usage[id];
  writeJson(usagePath, usage);
  console.log(`${id}: saved${result.tokens ? " with token usage" : ""}`);
}
