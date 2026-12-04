import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import {
  decode, encode, FormatConfig, parseJson, stringifyJson,
} from "../../../implementations/typescript/dist/codec.js";

const root = fileURLToPath(new URL("../../../", import.meta.url));
const read = path => readFileSync(path, "utf8");
const readable = new FormatConfig(parseJson(read(join(root, "examples/readable.format.json"))));
const styles = {
  readable: { formatConfig: readable },
  compact: { compact: true },
  positional: { compact: true, positional: true },
};
const brief = read(new URL("./STYLES.md", import.meta.url));
const primer = read(new URL("../PRIMER.md", import.meta.url));
const examples = {
  person: ["person.intro.json", "person.schema.json"],
  catalog: ["catalog/catalog.json", "catalog/catalog.schema.json"],
};
const [command, workspace, responses] = process.argv.slice(2);
if (!["prepare", "smoke", "score"].includes(command) || !workspace || (command === "score" && !responses)) {
  throw new Error("Usage: node pilot.mjs prepare|smoke|score WORKSPACE [RESPONSES]");
}

function comparable(value) {
  if (value instanceof Map) {
    return new Map([...value.keys()].sort().map(key => [key, comparable(value.get(key))]));
  }
  return Array.isArray(value) ? value.map(comparable) : value;
}

function equalData(a, b) {
  return stringifyJson(comparable(a)) === stringifyJson(comparable(b));
}

function prepare() {
  const cases = [];
  const prompts = join(workspace, "prompts");
  mkdirSync(prompts, { recursive: true });
  for (const [example, [dataFile, schemaFile]] of Object.entries(examples)) {
    const data = read(join(root, "examples", dataFile));
    const schema = read(join(root, "examples", schemaFile));
    for (const [style, options] of Object.entries(styles)) {
      for (const comments of [false, true]) {
        const tacit = encode(parseJson(data), parseJson(schema), { ...options, comments });
        const prefix = [example, style, comments ? "comments" : "plain"].join("-");
        for (const direction of ["read", "write"]) {
          const id = prefix + "-" + direction;
          cases.push({ id, example, style, comments, direction, data, schema, tacit });
          const task = direction === "read"
            ? "Convert the Tacit input to JSON. Return only JSON."
            : `Convert the JSON input to Tacit. Use the ${style} style and ${comments ? "include comments from schema titles and descriptions" : "omit comments"}. Return only Tacit.`;
          writeFileSync(join(prompts, id + ".md"), [
            primer, brief, task, "Schema\n\n```json\n" + schema.trimEnd() + "\n```",
            direction === "read"
              ? "Input\n\n```tacit\n" + tacit.trimEnd() + "\n```"
              : "Input\n\n```json\n" + data.trimEnd() + "\n```",
          ].join("\n\n") + "\n", { flag: "wx" });
        }
      }
    }
  }
  const revision = execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim();
  const dirty = Boolean(execFileSync("git", ["status", "--porcelain"], { cwd: root, encoding: "utf8" }).trim());
  writeFileSync(join(workspace, "manifest.json"), JSON.stringify({ revision, dirty, cases }, null, 2) + "\n", { flag: "wx" });
  return cases;
}

function readUsage(directory, cases) {
  let usage;
  try {
    usage = JSON.parse(read(join(directory, "usage.json")));
  } catch (error) {
    if (error.code === "ENOENT") return {};
    throw error;
  }
  if (!usage || typeof usage !== "object" || Array.isArray(usage)) throw new Error("usage.json must be an object");
  const ids = new Set(cases.map(({ id }) => id));
  for (const [id, counts] of Object.entries(usage)) {
    if (!ids.has(id) || !["inputTokens", "outputTokens"].every(key =>
      Number.isSafeInteger(counts?.[key]) && counts[key] >= 0)) {
      throw new Error(`Invalid token usage for ${id}`);
    }
  }
  return usage;
}

function summarizeTokens(results) {
  const groups = new Map();
  for (const result of results) {
    const { direction, style, comments } = result;
    const key = JSON.stringify([direction, style, comments]);
    if (!groups.has(key)) {
      groups.set(key, { direction, style, comments, cases: 0, measured: 0, correctMeasured: 0, inputTokens: 0, outputTokens: 0 });
    }
    const group = groups.get(key);
    group.cases++;
    if (!result.tokens) continue;
    group.measured++;
    group.inputTokens += result.tokens.inputTokens;
    group.outputTokens += result.tokens.outputTokens;
    if (result.outcome === "correct") group.correctMeasured++;
  }
  return [...groups.values()].map(group => ({
    ...group,
    tokensPerCorrect: group.correctMeasured
      ? (group.inputTokens + group.outputTokens) / group.correctMeasured : null,
  }));
}

function score(cases, answerFor, usage = {}) {
  return cases.map(({ id, example, style, comments, direction, schema, data, tacit }) => {
    const cell = {
      id, example, style, comments, direction,
      referenceBytes: { json: Buffer.byteLength(data), tacit: Buffer.byteLength(tacit) },
      tokens: usage[id],
    };
    let answer;
    try {
      answer = answerFor(id, direction, tacit, data);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
      return { ...cell, outcome: "missing" };
    }
    cell.responseBytes = Buffer.byteLength(answer);
    let decoded;
    try {
      decoded = direction === "read" ? parseJson(answer) : decode(answer, parseJson(schema));
    } catch (error) {
      return { ...cell, outcome: "parse_error", detail: error.message };
    }
    const result = { ...cell, outcome: equalData(decoded, parseJson(data)) ? "correct" : "wrong_data" };
    if (direction === "write") {
      result.exactStyleMatch = answer.replace(/\r\n/g, "\n").replace(/\n?$/, "\n") === tacit;
    }
    return result;
  });
}

if (command === "prepare") {
  console.log(`Prepared ${prepare().length} prompts.`);
} else {
  const { revision, dirty, cases } = JSON.parse(read(join(workspace, "manifest.json")));
  const smoke = command === "smoke";
  const results = score(cases, smoke ? (_id, direction, tacit, data) => direction === "read" ? data : tacit
    : id => read(join(responses, id + ".txt")), smoke ? {} : readUsage(responses, cases));
  const counts = {};
  for (const { outcome } of results) counts[outcome] = (counts[outcome] ?? 0) + 1;
  console.log(JSON.stringify({ revision, dirty, smoke, counts, tokenEfficiency: summarizeTokens(results), results }, null, 2));
  if (smoke && results.some(result => result.outcome !== "correct" || result.exactStyleMatch === false)) {
    process.exitCode = 1;
  }
}
