import { createHash } from "node:crypto";
import { readFileSync, readdirSync, unlinkSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { decode, parseJson, stringifyJson, TacitError } from "../implementations/typescript/dist/codec.js";

import { SchemaError } from "../implementations/typescript/dist/schema.js";
import { metaLight } from "../implementations/typescript/dist/schema-files.js";

const root = new URL("../", import.meta.url);
const [port, ...args] = process.argv.slice(2);
const corpusMode = args.includes("--corpus");
const requestedSeeds = args.filter(arg => arg !== "--corpus");
const seeds = requestedSeeds.length ? requestedSeeds : ["1", "2"];
const commands = {
  ruby: [process.env.RUBY ?? "ruby", ["implementations/ruby/test/conformance.rb", "--name", "/^test_reader_fuzz_/"], root],
  python: ["python", ["-m", "pytest", "-q", "tests/test_conformance.py", "-k", "reader and fuzz"], new URL("implementations/python/", root)],
  elixir: ["mix", ["test", "test/conformance_test.exs"], new URL("implementations/elixir/", root)],
  java: ["mvn", ["-B", "-Dtest=ConformanceTest", "test"], new URL("implementations/java/", root)],
  moonbit: ["python3", ["implementations/moonbit/check_core.py", "--match", "reader fuzz", ...(process.env.TACIT_MOON_COMPILER ? ["--compiler", process.env.TACIT_MOON_COMPILER] : [])], root],
  rust: ["cargo", ["test", "--locked", "shared_core_corpus", "--", "--nocapture"], new URL("implementations/rust/", root)],
};
if (!Object.hasOwn(commands, port) || seeds.some(seed => !/^[1-9][0-9]*$/.test(seed) || Number(seed) > 0xffffffff) ||
    new Set(seeds).size !== seeds.length) {
  throw new Error("Usage: node conformance/check-reader-fuzz.mjs PORT [--corpus] [SEED ...] (positive uint32 seeds)");
}

const allowlist = JSON.parse(readFileSync(new URL("./reader-fuzz-allowlist.json", import.meta.url), "utf8"));
const exceptions = new Map();
for (const exception of allowlist) {
  const { port, name, sha256, issue } = exception;
  const key = JSON.stringify([port, name]);
  if (!Object.hasOwn(commands, port) || typeof name !== "string" ||
      !/^[a-f0-9]{64}$/.test(sha256) || !/^https:\/\/github\.com\/wstein\/tacit\/issues\/[1-9][0-9]*$/.test(issue) ||
      exceptions.has(key)) {
    throw new Error(`Invalid reader fuzz exception: ${JSON.stringify(exception)}`);
  }
  exceptions.set(key, exception);
}

const scalar = { properties: { bio: { type: "string" } } };
const grouped = { properties: { rows: { type: "array", items: { type: "object" } } } };
const scalarList = { properties: { tags: { type: "array", items: { type: "string" } } } };

const corpus = corpusMode ? ["cases", "draft-0.10"].flatMap(section => {
  const directory = new URL(`./${section}/`, import.meta.url);
  return readdirSync(directory).sort()
    .filter(name => name.endsWith(".json") && !name.startsWith("reader-fuzz-seed-") && !name.startsWith("formatter-fuzz-"))
    .flatMap(file => parseJson(readFileSync(new URL(file, directory), "utf8"))
      .map((fixture, index) => ({ fixture, id: `${section}/${file}:${index + 1}` })));
}) : [];

function expectedFixture(name, schema, input, options = new Map()) {
  const fixture = new Map([["name", name], ["schema", schema], ["input", input], ["readerOnly", true]]);
  if (options.size) fixture.set("options", options);
  try {
    fixture.set("value", decode(input, schema === "meta-light" ? metaLight() : schema, Object.fromEntries(options)));
  } catch (error) {
    if (error instanceof SchemaError) {
      fixture.set("diagnostic", new Map([["kind", "schema"], ["schemaPointer", error.schemaPointer]]));
    } else {
      if (!(error instanceof TacitError) || !Number.isInteger(error.line)) throw error;
      fixture.set("diagnostic", parseJson(JSON.stringify({ kind: error.kind, line: error.line, column: error.column })));
    }
  }
  return fixture;
}

function seededPick(seed) {
  let state = Number(seed);
  return limit => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return Math.floor(state / 0x100000000 * limit);
  };
}

const syntaxEdits = ['"', "#", ", ", "=", "[", "]", "{", "}", "(", ")", "- ", "\u00a0", "\n  "];

function editSyntax(input, pick) {
  const characters = [...input];
  if (characters.length && pick(2)) {
    const start = pick(characters.length);
    characters.splice(start, 1 + pick(3));
  } else {
    characters.splice(pick(characters.length + 1), 0, syntaxEdits[pick(syntaxEdits.length)]);
  }
  return characters.join("");
}

function generate(seed) {
  const pick = seededPick(seed);
  const pickEdit = seededPick(Number(seed) ^ 0x9e3779b9);
  const out = [];
  for (let index = 0; index < 8; index++) {
    const indent = " ".repeat(2 + pick(3));
    const extra = " ".repeat(1 + pick(3));
    const word = ["Berlin", "é", "東京都", "😀", "new york"][pick(5)];
    const number = 1 + pick(99);
    const examples = [
      ["text-block", scalar, `bio\n\n${indent}# note\n${indent}${word}${extra}\n${indent}${extra}${number}\n`],
      ["quoted-key", {}, `"${number}", ${word}\n`],
      ["marked-scalar", {}, `a\n${indent}- ${extra}${word}\n${indent}${extra}y ${number}\n`],
      ["marked-padding", {}, `- ${extra}${word}\n- ${extra}= "[x"\n- ${extra}"  x"\n`],
      ["list-dedent", scalarList, `tags\n${indent}${extra}one\n${indent}two\n`],
      ["partial-quote", scalarList, `tags a, b"${number}\n`],
      ["record-comment", grouped, `rows\n${indent}id ${number}\n${indent}# note\n${indent}name ${word}\n`],
      ["table-comment", grouped, `rows\n${indent}id  name\n${indent}${number}  x\n${indent}# note\n${indent}0  y\n`],
    ];
    for (const [label, rawSchema, input] of examples) {
      const name = `reader fuzz S${seed}-${index} ${label}`;
      const schema = parseJson(JSON.stringify(rawSchema));
      out.push(expectedFixture(name, schema, input));
    }
  }
  for (const { fixture, id } of corpus) {
    const input = fixture.get("input") ?? fixture.get("text");
    if (typeof input !== "string") continue;
    const schema = fixture.get("schema") ?? null;
    const options = new Map([...(fixture.get("options") ?? [])].filter(([key]) =>
      key === "strict" || key === "registry" || key === "draft"));
    const lines = input.split("\n");
    const line = pick(lines.length);
    const row = lines[line];
    const padding = " ".repeat(1 + pick(3));
    // Sometimes widen an interior separator, which can change the selected
    // form (for example a grouped row can become a table heading).
    const separators = [...row.matchAll(/(?<=\S) (?=\S)/g)];
    const boundary = separators.length && pick(16) === 0 ? separators[pick(separators.length)].index : undefined;
    const modified = boundary === undefined
      ? row.replace(/(?=\r?$)/, padding)
      : row.slice(0, boundary) + padding + row.slice(boundary);
    const padded = lines.map((text, index) => index === line ? modified : text).join("\n");
    const separator = pick(2) ? "# reader mutation" : "";
    const inserted = [...lines.slice(0, line), separator, ...lines.slice(line)].join("\n");
    const ending = input.includes("\n") ? input.replace(/\r?\n/g, input.includes("\r\n") ? "\n" : "\r\n") : input + "\n";
    const variants = new Map([[padded, "padding"], [inserted, "trivia"], [ending, "line-ending"]]);
    const edited = editSyntax(input, pickEdit);
    if (!variants.has(edited)) variants.set(edited, "syntax-edit");
    variants.delete(input);
    for (const [source, mutation] of variants) {
      out.push(expectedFixture(`reader fuzz S${seed}-corpus ${id} ${mutation}`, schema, source, options));
    }
  }
  return out;
}

const failedBatches = [];
for (const seed of seeds) {
  const cases = generate(seed).filter(fixture => {
    const name = fixture.get("name");
    const exception = exceptions.get(JSON.stringify([port, name]));
    if (!exception) return true;
    const hash = createHash("sha256").update(stringifyJson(fixture)).digest("hex");
    if (hash !== exception.sha256) throw new Error(`Stale reader fuzz exception for ${port}: ${name} (now ${hash})`);
    exceptions.delete(JSON.stringify([port, name]));
    console.log(`Allowlisted ${port}: ${name} (${hash}) ${exception.issue}`);
    return false;
  });
  const batchSize = port === "moonbit" && corpusMode ? 400 : Math.max(1, cases.length);
  for (let offset = 0; offset < cases.length; offset += batchSize) {
    const batch = cases.slice(offset, offset + batchSize);
    const path = new URL(`./draft-0.10/reader-fuzz-seed-${seed}.json`, import.meta.url);
    writeFileSync(path, "[\n" + batch.map(fixture => stringifyJson(fixture)).join(",\n") + "\n]\n", { flag: "wx" });
    try {
      console.log(`Comparing ${port} with TypeScript for reader seed ${seed} (${batch.length} inputs)`);
      const [command, args, cwd] = commands[port];
      const result = spawnSync(command, args, { cwd, stdio: "inherit" });
      if (result.error) throw result.error;
      if (result.status !== 0) {
        console.error(`Reproduction for seed ${seed} (SHA-256, fixture):\n` + batch.map(fixture => {
          const json = stringifyJson(fixture);
          return `${createHash("sha256").update(json).digest("hex")} ${json}`;
        }).join("\n"));
        failedBatches.push(`seed ${seed}, batch offset ${offset}, status ${result.status ?? result.signal}`);
      }
    } finally {
      unlinkSync(path);
    }
  }
}
if (failedBatches.length) {
  throw new Error(`${port} reader comparison failed: ${failedBatches.join("; ")}`);
}
for (const exception of exceptions.values()) {
  if (exception.port === port && (corpusMode || !exception.name.includes("-corpus ")) && seeds.some(seed => exception.name.startsWith(`reader fuzz S${seed}-`))) {
    throw new Error(`Unused reader fuzz exception for ${port}: ${exception.name}`);
  }
}
