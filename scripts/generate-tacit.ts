import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { elixir, portable, python, ruby, rust, typescript, type Artifact, type Model, type Renderer } from "./lib/tacit-generation-targets.ts";

import { unicodeWidth, unicodeWidthData } from "./lib/tacit-generation-unicode.ts";
import { fixtures } from "./lib/tacit-generation-fixtures.ts";
import { moonbit } from "./lib/tacit-generation-moonbit.ts";
import { java } from "./lib/tacit-generation-java.ts";

const [mode, ...args] = process.argv.slice(2);
if (!["--write", "--check"].includes(mode) || (args.length && (args.length !== 2 || args[0] !== "--target"))) {
  throw new Error("Usage: node scripts/generate-tacit.ts (--write | --check) [--target renderer.ts]");
}

const root = new URL("../", import.meta.url);
const read = (path: string) => readFileSync(new URL(path, root), "utf8");
const syntax = JSON.parse(read("spec/syntax-data.json")) as Model["syntax"];
const annotations = JSON.parse(read("spec/tacit-annotations.json"));
annotations["x-tacit-schema-syntax"].enum = syntax.schemaForms;
const model: Model = {
  metaLightTemplate: read("spec/meta-light-template.json").trimEnd(),
  annotations,
  format: JSON.parse(read("spec/format-options.json")),
  syntax,
  decisions: JSON.parse(read("conformance/formatter-decisions.json")),
  grammar: read("spec/grammar/tacit.peggy").trimEnd(),
  unicodeWidth: unicodeWidthData(new URL("data/unicode/17.0.0/", root)),
};
const renderers: Renderer[] = args.length
  ? [(await import(pathToFileURL(resolve(args[1])).href)).default]
  : [portable, fixtures, typescript, ruby, elixir, moonbit, python, java, rust, unicodeWidth];

function replaceRegion(source: string, artifact: Artifact) {
  const lines = source.split("\n");
  const start = lines.findIndex(line => line.includes(`BEGIN GENERATED ${artifact.region}`));
  const end = lines.findIndex(line => line.includes(`END GENERATED ${artifact.region}`));
  if (start < 0 || end <= start) throw new Error(`Missing generated region ${artifact.region} in ${artifact.path}`);
  return [...lines.slice(0, start + 1), artifact.text, ...lines.slice(end)].join("\n");
}

const outputs = new Map<string, string>();
for (const artifact of renderers.flatMap(render => render(model))) {
  const source = artifact.region ? outputs.get(artifact.path) ?? read(artifact.path) : "";
  outputs.set(artifact.path, artifact.region ? replaceRegion(source, artifact) : artifact.text + "\n");
}

const stale: string[] = [];
for (const [path, content] of outputs) {
  if (mode === "--write") {
    const file = new URL(path, root);
    mkdirSync(dirname(fileURLToPath(file)), { recursive: true });
    writeFileSync(file, content);
  } else {
    try {
      if (read(path) !== content) stale.push(path);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
      stale.push(path);
    }
  }
}
if (stale.length) throw new Error(`Stale generated files: ${stale.join(", ")}. Run with --write.`);
