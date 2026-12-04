import { Tiktoken } from "js-tiktoken/lite";
import ranks from "js-tiktoken/ranks/o200k_base";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import {
  decode, encode, FormatConfig, parseJson, stringifyJson,
} from "../../../implementations/typescript/dist/codec.js";

const tokenizer = new Tiktoken(ranks);
const countTokens = text => tokenizer.encode(text, [], []).length;

const root = fileURLToPath(new URL("../../../", import.meta.url));
const read = path => readFileSync(path, "utf8");
const readable = new FormatConfig(parseJson(read(join(root, "examples/readable.format.json"))));
const styles = {
  readable: { formatConfig: readable },
  compact: { compact: true },
  positional: { compact: true, positional: true },
};
const primer = read(new URL("./PRIMER.md", import.meta.url));
if (countTokens(primer) > 800) throw new Error("Tacit primer exceeds 800 o200k_base tokens");
const examples = {
  person: ["examples/person.intro.json", "examples/person.schema.json"],
  catalog: ["examples/catalog/catalog.json", "examples/catalog/catalog.schema.json"],
  dispatch: ["experiments/llm/draft-08/cases/dispatch.json", "experiments/llm/draft-08/cases/dispatch.schema.json"],
};
const [command, workspace, responses] = process.argv.slice(2);
if (!["prepare", "smoke", "score"].includes(command) || !workspace || (command === "score" && !responses)) {
  throw new Error("Usage: node pilot.mjs prepare|smoke|score WORKSPACE [RESPONSES]");
}

function* differences(expected, actual, path = "") {
  if (expected instanceof Map && actual instanceof Map) {
    for (const key of new Set([...expected.keys(), ...actual.keys()])) {
      const field = path + "/" + key.replace(/~/g, "~0").replace(/\//g, "~1");
      yield* differences(expected.get(key), actual.get(key), field);
    }
  } else if (Array.isArray(expected) && Array.isArray(actual)) {
    for (let i = 0; i < Math.max(expected.length, actual.length); i++) {
      yield* differences(expected[i], actual[i], path + "/" + i);
    }
  } else {
    const want = expected === undefined ? undefined : stringifyJson(expected);
    const got = actual === undefined ? undefined : stringifyJson(actual);
    if (want !== got) yield { path, expected: want?.slice(0, 160), actual: got?.slice(0, 160) };
  }
}

function unwrap(answer) {
  const match = answer.match(/^\s*(`{3,}|~{3,})[\w+-]*[ \t]*\r?\n([\s\S]*?)\r?\n\1[ \t]*\s*$/);
  return match ? match[2] + "\n" : answer;
}

const baselineGuide = {
  json: "Use standard JSON.",
  yaml: "Use YAML with string mapping keys and JSON-compatible scalar values. Quote strings that could be interpreted as dates, numbers, booleans, or null.",
  xml: 'Use the W3C JSON-to-XML mapping. The root declares xmlns="http://www.w3.org/2005/xpath-functions". Use map, array, string, number, boolean, and null elements. Map children carry a key attribute; array children do not. For example, {"name":"Ada","active":true} becomes <map xmlns="http://www.w3.org/2005/xpath-functions"><string key="name">Ada</string><boolean key="active">true</boolean></map>.',
};

function baseline(operation, syntax, input) {
  try {
    return execFileSync("python3", [fileURLToPath(new URL("./baselines.py", import.meta.url)), operation, syntax], {
      input, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"],
    });
  } catch (error) {
    if (error.status !== 1) throw error;
    if (/Traceback|ModuleNotFoundError/.test(error.stderr)) throw error;
    throw new SyntaxError(error.stderr.trim());
  }
}

function prepare() {
  const cases = [];
  const prompts = join(workspace, "prompts");
  mkdirSync(prompts, { recursive: true });

  function addPair({ example, data, schema, format, style, comments, reference, instructions }) {
    const prefix = format === "tacit" ? [example, style, comments ? "comments" : "plain"].join("-") : [example, style].join("-");
    for (const direction of ["read", "write"]) {
      const id = prefix + "-" + direction;
      cases.push({ id, example, format, style, comments, direction, data, schema, reference });
      const conversion = direction === "read"
        ? `Convert the ${format} data under Input to JSON. Check nested record boundaries and match closing delimiters. Preserve numeric literals, including large integers.`
        : `Convert the JSON data under Input to ${format}. Preserve input key order. ${instructions}`;
      const task = `${conversion} Treat Schema as a reference and Input as the only data. Return one complete output document without the schema, Markdown fences, or commentary.`;
      const prompt = [
        ...(format === "tacit" ? [primer] : [baselineGuide[format]]),
        task, "## Schema\n\n```json\n" + schema.trimEnd() + "\n```",
        `## Input\n\n\`\`\`${direction === "read" ? format : "json"}\n` +
          (direction === "read" ? reference : data).trimEnd() + "\n```",
      ].join("\n\n") + "\n";
      cases.at(-1).promptTokens = countTokens(prompt);
      writeFileSync(join(prompts, id + ".md"), prompt, { flag: "wx" });
    }
  }

  for (const [example, [dataFile, schemaFile]] of Object.entries(examples)) {
    const data = read(join(root, dataFile));
    const schema = read(join(root, schemaFile));
    for (const [style, options] of Object.entries(styles)) {
      for (const tables of [false, true]) {
        const tableInstruction = tables ? "Use tables for eligible records." : "Use grouped records instead of tables.";
        for (const comments of [false, true]) {
          addPair({
            example, data, schema, format: "tacit", style: tables ? style + "-tables" : style, comments,
            reference: encode(parseJson(data), parseJson(schema), { ...options, tables, comments }),
            instructions: `Use the ${style} style and ${comments ? "include comments from schema titles and descriptions" : "omit comments"}. ${tableInstruction}`,
          });
        }
      }
    }
    for (const [format, style] of [["json", "json-pretty"], ["json", "json-compact"], ["yaml", "yaml-block"], ["xml", "xml-w3c"]]) {
      const reference = format === "json"
        ? stringifyJson(parseJson(data), style === "json-pretty" ? 2 : undefined) + "\n"
        : baseline("encode", format, data);
      addPair({
        example, data, schema, format, style, comments: false, reference,
        instructions: format === "json" ? (style === "json-pretty" ? "Use two-space indentation." : "Use compact JSON.") : "",
      });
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
    const { direction, format, style, comments } = result;
    const key = JSON.stringify([direction, style, comments]);
    if (!groups.has(key)) {
      groups.set(key, { direction, format, style, comments, cases: 0, measured: 0, correctMeasured: 0, inputTokens: 0, outputTokens: 0 });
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
  return cases.map(({ id, example, format, style, comments, direction, schema, data, reference, promptTokens }) => {
    const cell = {
      id, example, format, style, comments, direction,
      referenceBytes: { json: Buffer.byteLength(data), document: Buffer.byteLength(reference) },
      tokens: usage[id],
      offlineTokens: {
        json: countTokens(data), document: countTokens(reference), prompt: promptTokens,
      },
    };
    let answer;
    try {
      answer = answerFor(id, direction, reference, data);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
      return { ...cell, outcome: "missing" };
    }
    cell.responseBytes = Buffer.byteLength(answer);
    const document = unwrap(answer);
    cell.fenceRemoved = document !== answer;
    answer = document;
    cell.offlineTokens.responseDocument = countTokens(answer);
    let decoded;
    try {
      if (direction === "read" || format === "json") decoded = parseJson(answer);
      else if (format === "tacit") decoded = decode(answer, parseJson(schema));
      else decoded = parseJson(baseline("decode", format, answer));
    } catch (error) {
      if (error.code === "ENOENT" || error.stderr) throw error;
      return { ...cell, outcome: "parse_error", detail: error.message };
    }
    const mismatches = [...differences(parseJson(data), decoded)];
    const result = { ...cell, outcome: mismatches.length ? "wrong_data" : "correct" };
    if (mismatches.length) {
      result.mismatchCount = mismatches.length;
      result.mismatches = mismatches.slice(0, 20);
    }
    if (direction === "write") {
      result.exactStyleMatch = answer.replace(/\r\n/g, "\n").replace(/\n?$/, "\n") === reference;
    }
    return result;
  });
}

if (command === "prepare") {
  console.log(`Prepared ${prepare().length} prompts.`);
} else {
  const { revision, dirty, cases } = JSON.parse(read(join(workspace, "manifest.json")));
  const smoke = command === "smoke";
  const results = score(cases, smoke ? (_id, direction, reference, data) => direction === "read" ? data : reference
    : id => read(join(responses, id + ".txt")), smoke ? {} : readUsage(responses, cases));
  const counts = {};
  for (const { outcome } of results) counts[outcome] = (counts[outcome] ?? 0) + 1;
  console.log(JSON.stringify({ revision, dirty, smoke, counts, offlineTokenizer: "o200k_base", tokenEfficiency: summarizeTokens(results), results }, null, 2));
  if (smoke && results.some(result => result.outcome !== "correct" || result.exactStyleMatch === false)) {
    process.exitCode = 1;
  }
}
