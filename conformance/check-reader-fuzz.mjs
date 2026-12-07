import { createHash } from "node:crypto";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { decode, parseJson, stringifyJson, TacitError } from "../implementations/typescript/dist/codec.js";

const root = new URL("../", import.meta.url);
const [port, ...requestedSeeds] = process.argv.slice(2);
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
  throw new Error("Usage: node conformance/check-reader-fuzz.mjs PORT [SEED ...] (positive uint32 seeds)");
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

function generate(seed) {
  let state = Number(seed);
  const pick = limit => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return Math.floor(state / 0x100000000 * limit);
  };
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
      const fixture = new Map([["name", name], ["schema", schema], ["input", input]]);
      try {
        fixture.set("value", decode(input, schema));
      } catch (error) {
        if (!(error instanceof TacitError) || !Number.isInteger(error.line)) throw error;
        const diagnostic = parseJson(JSON.stringify({ kind: error.kind, line: error.line, column: error.column }));
        fixture.set("diagnostic", diagnostic);
      }
      out.push(fixture);
    }
  }
  return out;
}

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
  const path = new URL(`./draft-0.10/reader-fuzz-seed-${seed}.json`, import.meta.url);
  writeFileSync(path, "[\n" + cases.map(fixture => stringifyJson(fixture)).join(",\n") + "\n]\n", { flag: "wx" });
  try {
    console.log(`Comparing ${port} with TypeScript for reader seed ${seed} (${cases.length} inputs)`);
    const [command, args, cwd] = commands[port];
    const result = spawnSync(command, args, { cwd, stdio: "inherit" });
    if (result.error) throw result.error;
    if (result.status !== 0) {
      console.error(`Reproduction for seed ${seed} (SHA-256, fixture):\n` + cases.map(fixture => {
        const json = stringifyJson(fixture);
        return `${createHash("sha256").update(json).digest("hex")} ${json}`;
      }).join("\n"));
      throw new Error(`${port} reader comparison failed (seed ${seed}, status ${result.status ?? result.signal})`);
    }
  } finally {
    unlinkSync(path);
  }
}
for (const exception of exceptions.values()) {
  if (exception.port === port && seeds.some(seed => exception.name.startsWith(`reader fuzz S${seed}-`))) {
    throw new Error(`Unused reader fuzz exception for ${port}: ${exception.name}`);
  }
}
