import { readFileSync, readdirSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { decode, parseJson, schemaReference, type Json, type SchemaOptions } from "./index.js";

const read = (file: string) => readFileSync(file, "utf8");
export const metaLight = () => parseJson(read(fileURLToPath(new URL("../assets/meta_light.schema.json", import.meta.url))));

export function loadRegistry(directory: string): Json[] {
  return readdirSync(directory, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name.endsWith(".json"))
    .map(entry => join(entry.parentPath, entry.name)).sort().map(file => parseJson(read(file)));
}

export function loadReference(reference: string, document: string, options: SchemaOptions, seen = new Set<string>()): Json {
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

export function loadSchema(file: string, options: SchemaOptions, seen = new Set<string>()): Json {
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
