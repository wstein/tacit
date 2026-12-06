import { readFileSync, readdirSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { decode, parseJson, schemaReference, stringifyJson, TacitError, type Json, type SchemaOptions } from "./index.js";

const metaSchemaUrl = /^https?:\/\/json-schema\.org\/(?:draft-0[3467]\/schema|draft\/(?:2019-09|2020-12)\/schema)#?$/;
const read = (file: string) => readFileSync(file, "utf8");
const normalizeId = (id: string) => id.replace(/#$/, "");
const registryId = (schema: Json): string | undefined => {
  const id = schema instanceof Map ? schema.get("$id") ?? schema.get("id") : undefined;
  return typeof id === "string" && id ? normalizeId(id) : undefined;
};

const registryHint = "URLs are not fetched. Use --registry or a local path.";

class MissingRegistrySchema extends Error {
  readonly detail: string;

  constructor(reference: string) {
    const detail = `Schema ${reference} is absent from the registry`;
    super(`${detail}. ${registryHint}`);
    this.detail = detail;
  }
}

function bootstrapSelf(source: string, ref: string, lite: Json): Json | undefined {
  try {
    const candidate = decode(source, lite);
    if (registryId(candidate) === normalizeId(ref)) return candidate;
  } catch (error) {
    // The source may require its own meta-schema to decode.
    if (!(error instanceof TacitError)) throw error;
  }
}

export const metaLight = () => parseJson(read(fileURLToPath(new URL("../assets/meta_light.schema.json", import.meta.url))));

export function loadRegistry(directory: string): Json[] {
  const files = readdirSync(directory, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile() && /\.(json|tacit)$/.test(entry.name))
    .map(entry => join(entry.parentPath, entry.name)).sort();
  const registry: Json[] = [];
  const ids = new Map<string, { index: number; file: string }>();
  const add = (file: string, schema: Json) => {
    const id = registryId(schema);
    if (id !== undefined) {
      const previous = ids.get(id);
      if (previous) {
        if (stringifyJson(registry[previous.index]) !== stringifyJson(schema)) {
          throw new Error(`Conflicting registry schema ${id} in ${previous.file} and ${file}`);
        }
        registry[previous.index] = schema;
        return;
      }
      ids.set(id, { index: registry.length, file });
    }
    registry.push(schema);
  };
  for (const file of files.filter(file => file.endsWith(".json"))) add(file, parseJson(read(file)));
  const lite = metaLight();
  let pending = files.filter(file => file.endsWith(".tacit")).map(file => {
    const source = read(file);
    return { file, source, ref: schemaReference(source) };
  });
  while (pending.length) {
    const deferred: typeof pending = [];
    const missing: string[] = [];
    for (const entry of pending) {
      const { file, source, ref } = entry;
      try {
        // Use the lite schema to bootstrap official self-describing resources.
        const schema = ref === undefined || metaSchemaUrl.test(ref)
          ? lite : loadReference(ref, file, { registry });
        add(file, decode(source, schema, { registry }));
      } catch (error) {
        if (!(error instanceof MissingRegistrySchema)) throw error;
        const candidate = ref === undefined ? undefined : bootstrapSelf(source, ref, lite);
        if (candidate !== undefined) {
          add(file, candidate);
          continue;
        }
        deferred.push(entry);
        missing.push(`${relative(directory, file)}: ${error.detail}`);
      }
    }
    if (deferred.length === pending.length) {
      throw new Error(`Unresolved registry schema headers:\n${missing.join("\n")}\n${registryHint}`);
    }
    pending = deferred;
  }
  return registry;
}

export function loadReference(reference: string, document: string, options: SchemaOptions, seen = new Set<string>()): Json {
  if (reference.startsWith("file:")) return loadSchema(fileURLToPath(reference), options, seen);
  if (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(reference)) {
    for (const entry of options.registry ?? []) {
      if (Array.isArray(entry) && entry.length === 2 && typeof entry[0] === "string") {
        if (normalizeId(entry[0]) === normalizeId(reference) && typeof entry[1] === "string") {
          const canonical = options.registry?.find(resource => registryId(resource) === normalizeId(entry[1] as string));
          if (canonical !== undefined) return canonical;
        } else if (normalizeId(entry[0]) === normalizeId(reference) || registryId(entry[1]) === normalizeId(reference)) return entry[1];
      } else if (registryId(entry) === normalizeId(reference)) return entry;
    }
    if (metaSchemaUrl.test(reference)) return metaLight();
    throw new MissingRegistrySchema(reference);
  }
  return loadSchema(resolve(dirname(document), reference), options, seen);
}

const isProfile = (schema: Json): boolean => schema instanceof Map && schema.has("x-tacit-profile");

/** Resolve a profile header in the document's retrieval context. */
export function bindProfileSource(file: string, schema: Json, options: SchemaOptions): void {
  if (isProfile(schema)) options.registry = [[pathToFileURL(resolve(file)).href, schema], ...(options.registry ?? [])];
}

export function bindProfileHeader(reference: string | undefined, document: string, schema: Json, options: SchemaOptions): void {
  if (reference === undefined) return;
  let selected: Json;
  try { selected = loadReference(reference, document, options); }
  catch {
    // The decoder diagnoses unresolved profile selections. Ordinary explicit schemas retain precedence.
    return;
  }
  if (isProfile(schema) || isProfile(selected)) {
    const source = reference.startsWith("file:") ? pathToFileURL(fileURLToPath(reference)).href :
      /^[A-Za-z][A-Za-z0-9+.-]*:/.test(reference) ? reference : pathToFileURL(resolve(dirname(document), reference)).href;
    const sameSource = options.registry?.some(entry => Array.isArray(entry) && entry[0] === source && entry[1] === schema);
    const sameId = registryId(selected) && registryId(selected) === registryId(schema) && stringifyJson(selected) === stringifyJson(schema);
    const resource = selected === schema || sameSource || sameId ? schema : selected;
    options.registry = [...(options.registry ?? []), [reference, resource]];
  }
}

export function loadSchema(file: string, options: SchemaOptions, seen = new Set<string>()): Json {
  const path = resolve(file);
  if (seen.has(path)) throw new Error(`Circular schema header at ${relative(process.cwd(), path)}`);
  const source = read(path);
  if (!path.endsWith(".tacit")) return parseJson(source);
  seen.add(path);
  try {
    const ref = schemaReference(source);
    const schema = ref === undefined ? (options.registry?.find(doc => registryId(doc) === "https://json-schema.org/draft/2020-12/schema") ?? metaLight()) : loadReference(ref, path, options, seen);
    return decode(source, schema, options);
  } finally { seen.delete(path); }
}
