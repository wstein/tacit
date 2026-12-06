import { JsonNumber, type Json, type JsonObject } from "./json.js";

import { schemaForms, schemaTypes } from "./generated-syntax.js";

type Kind = (typeof schemaTypes)[number];
type Schema = Json | undefined;
type LocalFormat = (value: Json) => Pick<Effective, "positionalOutput" | "positionalSeparator" | "localFormatError">;
export interface Effective {
  types?: Set<Kind>;
  properties?: Map<string, Json>;
  patternProperties?: Map<string, Json>;
  additionalProperties?: JsonObject;
  items?: JsonObject;
  prefixItems?: boolean;
  title?: string;
  description?: string;
  positional?: { value: Json; pointer: string };
  positionalOutput?: boolean;
  localFormatError?: string;
  positionalSeparator?: "space" | "auto" | "comma";
  schemaSyntax?: (typeof schemaForms)[number];
}
const kinds: readonly Kind[] = schemaTypes;
export const schemaTypeName = (value: Json): value is Kind => kinds.includes(value as Kind);
export const allows = (s: Effective, kind: Kind) =>
  !s.types || s.types.has(kind) || (kind === "integer" && s.types.has("number"));
export const only = (s: Effective, kind: Kind) => s.types?.size === 1 && s.types.has(kind);
export const container = (s: Effective) => allows(s, "object") || allows(s, "array");
export const emptyType = (s: Effective) => (["object", "array", "string"] as const).find(t => allows(s, t));

function kindOf(value: Json): Kind {
  if (value === null) return "null";
  if (value instanceof Map) return "object";
  if (Array.isArray(value)) return "array";
  if (value instanceof JsonNumber) return value.integral ? "integer" : "number";
  return typeof value as "boolean" | "string";
}

function declared(node: JsonObject): Set<Kind> | undefined {
  const type = node.get("type");
  if (type !== undefined) {
    const entries = Array.isArray(type) ? type : [type];
    if (!entries.length || entries.some(v => !kinds.includes(v as Kind))) return;
    return new Set(entries as Kind[]);
  }
  const values = node.has("const") ? [node.get("const")!] : node.get("enum");
  if (Array.isArray(values) && values.length) return new Set(values.map(kindOf));
}

function intersection(sets: Set<Kind>[]): Set<Kind> | undefined {
  if (!sets.length) return;
  const result = new Set(kinds.filter(kind => sets.every(types => allows({ types }, kind))));
  if (result.has("number") && !sets.every(types => types.has("integer"))) result.delete("integer");
  return result.size ? result : undefined;
}

function combine(left: Json, right: Json): JsonObject {
  return new Map([["allOf", [left, right]]]);
}

function merge(parts: Effective[]): Effective {
  const types = intersection(parts.flatMap(part => part.types ? [part.types] : []));
  const result: Effective = { types };
  for (const part of parts) {
    for (const key of ["properties", "patternProperties"] as const) {
      if (!part[key]) continue;
      const fields = result[key] ??= new Map();
      for (const [name, schema] of part[key]!) {
        fields.set(name, fields.has(name) ? combine(fields.get(name)!, schema) : schema);
      }
    }
    for (const key of ["items", "additionalProperties"] as const) {
      const schema = part[key];
      if (schema) result[key] = result[key] ? combine(result[key]!, schema) : schema;
    }
    result.prefixItems ||= part.prefixItems;
    result.title ??= part.title;
    result.description ??= part.description;
    result.positional ??= part.positional;
    result.positionalOutput ??= part.positionalOutput;
    result.localFormatError ??= part.localFormatError;
    result.positionalSeparator ??= part.positionalSeparator;
    result.schemaSyntax ??= part.schemaSyntax;
  }
  return result;
}

function union(parts: Effective[]): Effective {
  const objects = parts.filter(part => allows(part, "object"));
  const arrays = parts.filter(part => allows(part, "array"));
  return {
    types: parts.every(part => part.types) ? new Set(parts.flatMap(part => [...part.types!])) : undefined,
    properties: objects.length === 1 ? objects[0].properties : undefined,
    patternProperties: objects.length === 1 ? objects[0].patternProperties : undefined,
    additionalProperties: objects.length === 1 ? objects[0].additionalProperties : undefined,
    items: arrays.length === 1 ? arrays[0].items : undefined,
    prefixItems: arrays.length === 1 ? arrays[0].prefixItems : undefined,
  };
}

function draftOf(value: Schema): number | undefined {
  if (typeof value !== "string") return;
  const legacy = /draft-0?([3467])\b/.exec(value);
  if (legacy) return Number(legacy[1]);
  if (value.includes("2019-09")) return 2019;
  if (value.includes("2020-12")) return 2020;
}

const anonymous = "tacit-internal://schema/";
function uri(base: string, reference: string): string {
  try { return new URL(reference, base).href; }
  catch { return reference; }
}

const childSchemas = [
  "properties", "patternProperties", "additionalProperties", "items", "prefixItems", "allOf", "anyOf", "oneOf",
  "$defs", "definitions", "dependentSchemas", "dependencies", "not", "if", "then", "else", "contains",
  "propertyNames", "unevaluatedItems", "unevaluatedProperties", "additionalItems", "contentSchema",
];
const dictionaries = new Set(["properties", "patternProperties", "$defs", "definitions", "dependentSchemas", "dependencies"]);

function* schemaChildren(node: JsonObject): Generator<[Schema, string[]]> {
  for (const key of childSchemas) {
    const child = node.get(key);
    if (child instanceof Map && dictionaries.has(key)) {
      for (const [name, schema] of child) yield [schema, [key, name]];
    } else if (Array.isArray(child)) {
      for (const [index, schema] of child.entries()) yield [schema, [key, String(index)]];
    } else yield [child, [key]];
  }
}

export class SchemaError extends Error {
  readonly kind = "schema";

  constructor(readonly schemaPointer: string, detail: string) {
    super(`schema ${schemaPointer}: ${detail}`);
  }
}

function pointer(path: string[]): string {
  return path.map(segment => "/" + segment.replace(/~/g, "~0").replace(/\//g, "~1")).join("");
}

export class Resolver {
  private readonly context = new WeakMap<JsonObject, { base: string; draft?: number; path: string[] }>();
  private readonly referencePaths = new WeakMap<JsonObject, string[]>();
  private readonly documents = new Map<string, Schema>();
  private readonly anchors = new Map<string, JsonObject>();
  private readonly effective = new WeakMap<JsonObject, Effective>();
  private readonly resolving = new WeakSet<JsonObject>();
  private readonly rootBase: string;

  constructor(readonly root: Schema, registry: Json[] = [], draft?: string, private readonly localFormat?: LocalFormat, private readonly strict = false) {
    const fallback = draftOf(draft);
    if (draft && !fallback) throw new Error(`Unknown draft ${draft}`);
    this.documents.set(anonymous, root);
    this.index(root, anonymous, fallback);
    this.rootBase = root instanceof Map ? this.context.get(root)!.base : anonymous;
    registry.forEach((doc, index) => this.index(doc, uri(anonymous, `registry/${index}`), fallback));
  }

  private index(node: Schema, base: string, draft?: number, path: string[] = []): void {
    if (!(node instanceof Map) || this.context.has(node)) return;
    if (this.strict) this.checkAnnotations(node, path);
    draft = draftOf(node.get("$schema")) ?? draft;
    const legacy = draft !== undefined && draft <= 7;
    if (!(legacy && typeof node.get("$ref") === "string")) {
      const id = node.get(draft !== undefined && draft <= 4 ? "id" : "$id");
      if (typeof id === "string") {
        if (legacy && id.startsWith("#")) this.anchors.set(base + id, node);
        else {
          base = uri(base, id).split("#")[0];
          if (!this.documents.has(base)) this.documents.set(base, node);
        }
      }
      for (const key of ["$anchor", "$dynamicAnchor"]) {
        const name = node.get(key);
        if (typeof name === "string") this.anchors.set(base + "#" + name, node);
      }
    }
    this.context.set(node, { base, draft, path });
    for (const [child, segments] of schemaChildren(node)) {
      this.index(child, base, draft, [...path, ...segments]);
    }
  }

  private indexReferencePaths(node: Schema, path: string[]): void {
    if (!(node instanceof Map) || this.context.has(node) || this.referencePaths.has(node)) return;
    if (this.strict) this.checkAnnotations(node, path);
    this.referencePaths.set(node, path);
    try {
      for (const [child, segments] of schemaChildren(node)) {
        this.indexReferencePaths(child, [...path, ...segments]);
      }
    } catch (error) {
      this.referencePaths.delete(node);
      throw error;
    }
  }

  private checkAnnotations(node: JsonObject, path: string[]): void {
    for (const [key, value] of node) {
      if (key.startsWith("x-tacit-") && !["x-tacit-positional", "x-tacit-schema-syntax", "x-tacit-format"].includes(key)) {
        throw new SchemaError(pointer([...path, key]), "unknown Tacit annotation");
      }
      if (key === "x-tacit-schema-syntax" && !schemaForms.includes(value as (typeof schemaForms)[number])) {
        throw new SchemaError(pointer([...path, key]), "expected a recognized Tacit schema shorthand");
      }
    }
  }

  private target(reference: string, from: JsonObject, dynamic: boolean): Schema {
    const { base } = this.context.get(from) ?? { base: this.rootBase };
    const [document, encoded = ""] = uri(base, reference).split("#", 2);
    let fragment: string;
    try { fragment = decodeURIComponent(encoded); }
    catch { return; }
    let node = this.documents.get(document);
    if (!fragment) return node;
    if (fragment.startsWith("/")) {
      const resourcePath = node instanceof Map ? this.context.get(node)?.path ?? [] : [];
      const segments = fragment.slice(1).split("/").map(segment => segment.replace(/~1/g, "/").replace(/~0/g, "~"));
      for (const key of segments) {
        node = node instanceof Map ? node.get(key) : Array.isArray(node) && /^(0|[1-9][0-9]*)$/.test(key) ? node[Number(key)] : undefined;
      }
      // An explicit pointer may traverse containers outside the schema keyword index.
      this.indexReferencePaths(node, [...resourcePath, ...segments]);
      return node;
    }
    node = this.anchors.get(document + "#" + fragment);
    if (dynamic && node instanceof Map && node.get("$dynamicAnchor") === fragment) {
      const outer = this.anchors.get(this.rootBase + "#" + fragment);
      if (outer?.get("$dynamicAnchor") === fragment) return outer;
    }
    return node;
  }

  resolve(node: Schema): Effective {
    try { return this.resolveStrict(node); }
    catch (error) {
      if (error instanceof UnresolvedSchema) return {};
      throw error;
    }
  }

  private resolveStrict(node: Schema): Effective {
    if (!(node instanceof Map)) return {};
    const cached = this.effective.get(node);
    if (cached) return cached;
    if (this.resolving.has(node)) throw new UnresolvedSchema();
    this.resolving.add(node);
    try {
      const result = this.evaluate(node);
      this.effective.set(node, result);
      return result;
    } finally { this.resolving.delete(node); }
  }

  private evaluate(node: JsonObject): Effective {
    const draft = this.context.get(node)?.draft;
    const ref = node.get("$ref");
    const dynamic = node.get("$dynamicRef");
    const follow = (reference: string, isDynamic: boolean) => {
      const target = this.target(reference, node, isDynamic);
      if (target === undefined) throw new UnresolvedSchema();
      return this.resolveStrict(target);
    };
    if (typeof ref === "string" && draft !== undefined && draft <= 7) return follow(ref, false);
    if (typeof ref === "string" && draft === undefined && node.has("$id")) return {};

    const own: Effective = { types: declared(node), prefixItems: node.has("prefixItems") };
    for (const key of ["properties", "patternProperties", "items", "additionalProperties"] as const) {
      const value = node.get(key);
      if (value instanceof Map) own[key] = value;
    }
    for (const key of ["title", "description"] as const) {
      const value = node.get(key);
      if (typeof value === "string") own[key] = value;
    }
    const syntax = node.get("x-tacit-schema-syntax");
    if (schemaForms.includes(syntax as (typeof schemaForms)[number])) own.schemaSyntax = syntax as (typeof schemaForms)[number];
    if (node.has("x-tacit-positional")) {
      const path = this.context.get(node)?.path ?? this.referencePaths.get(node) ?? [];
      own.positional = {
        value: node.get("x-tacit-positional")!,
        pointer: pointer([...path, "x-tacit-positional"]),
      };
    }
    if (node !== this.root && this.localFormat && node.has("x-tacit-format")) {
      Object.assign(own, this.localFormat(node.get("x-tacit-format")!));
    }
    const parts = [own];
    for (const key of ["anyOf", "oneOf"] as const) {
      const branches = node.get(key);
      if (!Array.isArray(branches) || !branches.length) continue;
      const common = union(branches.map(branch => this.resolve(branch)));
      parts.push({ types: common.types });
      own.properties ??= common.properties;
      own.patternProperties ??= common.patternProperties;
      own.additionalProperties ??= common.additionalProperties;
      own.items ??= common.items;
      own.prefixItems ||= common.prefixItems;
    }
    if (typeof ref === "string") parts.push(follow(ref, false));
    if (typeof dynamic === "string") parts.push(follow(dynamic, true));
    const all = node.get("allOf");
    if (Array.isArray(all)) parts.push(...all.map(branch => this.resolveStrict(branch)));
    return merge(parts);
  }

  property(s: Effective, key: string): Effective {
    if (s.properties?.has(key)) return this.resolve(s.properties.get(key));
    for (const [pattern, schema] of s.patternProperties ?? []) {
      let expression: RegExp;
      try { expression = new RegExp(pattern, "u"); }
      catch { continue; }
      if (expression.test(key)) return this.resolve(schema);
    }
    return this.resolve(s.additionalProperties);
  }

  /** Check only the effective types used to decode, not JSON Schema assertions. */
  typeMismatch(value: Json, schema: Effective, path = ""): { value: Json; schema: Effective; path: string } | undefined {
    if (!allows(schema, kindOf(value))) return { value, schema, path };
    if (value instanceof Map) {
      for (const [key, child] of value) {
        const mismatch = this.typeMismatch(child, this.property(schema, key), path + "/" + key.replace(/~/g, "~0").replace(/\//g, "~1"));
        if (mismatch) return mismatch;
      }
    } else if (Array.isArray(value)) {
      const item = this.item(schema);
      for (const [index, child] of value.entries()) {
        const mismatch = this.typeMismatch(child, item, path + "/" + index);
        if (mismatch) return mismatch;
      }
    }
  }

  positional(s: Effective): string[] | undefined {
    if (!s.positional) return;
    const { value, pointer } = s.positional;
    const fail = (detail: string): never => { throw new SchemaError(pointer, detail); };
    if (!Array.isArray(value) || value.length < 2 || !value.every(key => typeof key === "string")) {
      return fail("expected an array of at least two property names");
    }
    if (new Set(value).size !== value.length) fail("property names must be distinct");
    if (!only(s, "object")) fail("effective schema must allow only object");
    for (const key of value) {
      if (!s.properties?.has(key)) fail(`unknown property ${JSON.stringify(key)}`);
      if (container(this.property(s, key))) fail(`property ${JSON.stringify(key)} must disallow containers`);
    }
    return value;
  }

  item(s: Effective): Effective { return this.resolve(s.prefixItems ? undefined : s.items); }
  schemaKeyIsData(): boolean { return this.resolve(this.root).properties?.has("$schema") ?? false; }
}

class UnresolvedSchema extends Error {}
