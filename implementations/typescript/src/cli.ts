#!/usr/bin/env node
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { decode, encode, parseJson, schemaReference, stringifyJson, type Json, type SchemaOptions } from "./index.js";

const usage = `Usage:
  tacit encode SCHEMA [DATA.json] [--tables] [--inline-lists] [--inline-maps] [--comments] [--header REF]
  tacit decode SCHEMA [DATA.tacit]
  tacit decode DATA.tacit   # resolve the schema from the document header
  tacit COMMAND ... [--registry DIR] [--draft DRAFT]`;

const read = (file?: string) => readFileSync(file && file !== "-" ? file : 0, "utf8");
const metaLight = () => parseJson(read(fileURLToPath(new URL("../assets/meta_light.schema.json", import.meta.url))));

function registry(directory: string): Json[] {
  return readdirSync(directory, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name.endsWith(".json"))
    .map(entry => join(entry.parentPath, entry.name)).sort().map(file => parseJson(read(file)));
}

function loadReference(reference: string, document: string, options: SchemaOptions, seen: Set<string>): Json {
  if (reference.startsWith("file:")) return loadSchema(fileURLToPath(reference), options, seen);
  if (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(reference)) {
    const found = options.registry?.find(schema => schema instanceof Map &&
      (schema.get("$id") === reference || schema.get("id") === reference));
    if (found !== undefined) return found;
    if (/^https?:\/\/json-schema\.org\/(?:draft-0[3467]\/schema|draft\/(?:2019-09|2020-12)\/schema)#?$/.test(reference)) return metaLight();
    throw new Error(`Schema ${reference} is absent from the registry`);
  }
  return loadSchema(resolve(dirname(document), reference), options, seen);
}

function loadSchema(file: string, options: SchemaOptions, seen = new Set<string>()): Json {
  const path = resolve(file);
  if (seen.has(path)) throw new Error(`Circular schema header at ${relative(process.cwd(), path)}`);
  const source = read(path);
  if (!path.endsWith(".tacit")) return parseJson(source);
  seen.add(path);
  try {
    const ref = schemaReference(source);
    const schema = ref === undefined ? (options.registry?.find(doc => doc instanceof Map && doc.get("$id") === "https://json-schema.org/draft/2020-12/schema") ?? metaLight()) : loadReference(ref, path, options, seen);
    return decode(source, schema, options);
  } finally { seen.delete(path); }
}

function main(): void {
  const parsed = parseArgs({
    allowPositionals: true,
    options: {
      "help": { type: "boolean", short: "h" },
      "tables": { type: "boolean" },
      "inline-lists": { type: "boolean" },
      "inline-maps": { type: "boolean" },
      "comments": { type: "boolean" },
      "header": { type: "string" },
      "registry": { type: "string" },
      "draft": { type: "string" },
    },
  });
  const [command, schema, data, ...rest] = parsed.positionals;
  const flags = parsed.values;
  if (flags.help) { process.stdout.write(usage + "\n"); return; }
  if (!schema || rest.length || (command !== "encode" && command !== "decode")) throw new Error(usage);
  const options = { draft: flags.draft, registry: flags.registry ? registry(flags.registry) : [] };
  if (command === "encode") {
    process.stdout.write(encode(parseJson(read(data)), loadSchema(schema, options), {
      ...options, tables: flags.tables, inlineLists: flags["inline-lists"],
      inlineMaps: flags["inline-maps"], comments: flags.comments, schemaRef: flags.header,
    }));
  } else {
    const fromHeader = data === undefined && schema.endsWith(".tacit");
    const text = read(fromHeader ? schema : data);
    const ref = fromHeader ? schemaReference(text) : undefined;
    // A single Tacit path can be an input with a header or a schema with stdin.
    const decoded = ref === undefined
      ? decode(fromHeader ? read() : text, loadSchema(schema, options), options)
      : decode(text, loadReference(ref, resolve(schema), options, new Set()), options);
    process.stdout.write(stringifyJson(decoded, 2) + "\n");
  }
}

try { main(); }
catch (error) {
  process.stderr.write((error as Error).message + "\n");
  process.exitCode = 1;
}
