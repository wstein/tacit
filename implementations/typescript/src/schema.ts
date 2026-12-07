import { outsidePortablePattern } from "./schema-pattern.js";
import { JsonNumber, stringifyJson, type Json, type JsonObject } from "./json.js";

import { schemaAnnotations, schemaForms, schemaTypes } from "./generated-syntax.js";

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

function pointerSegments(fragment: string): string[] {
  return fragment.slice(1).split("/").map(segment => segment.replace(/~1/g, "/").replace(/~0/g, "~"));
}

function pointerChild(node: Schema, key: string): Schema {
  return node instanceof Map ? node.get(key)
    : Array.isArray(node) && /^(0|[1-9][0-9]*)$/.test(key) ? node[Number(key)] : undefined;
}

export class Resolver {
  private readonly context = new WeakMap<JsonObject, { base: string; draft?: number; path: string[] }>();
  private readonly documents = new Map<string, Schema>();
  private readonly anchors = new Map<string, JsonObject>();
  private readonly effective = new WeakMap<JsonObject, Effective>();
  private readonly resolving = new WeakSet<JsonObject>();
  private readonly rootBase: string;
  private dynamicRootBase: string;
  private readonly overlays = new WeakMap<JsonObject, NonNullable<Effective["positional"]>>();
  private readonly profile: boolean;
  private readonly patterns = new Map<string, RegExp>();

  constructor(readonly root: Schema, registry: Json[] = [], draft?: string, private readonly localFormat?: LocalFormat, private readonly strict = false) {
    this.profile = root instanceof Map && root.has("x-tacit-profile");
    const fallback = draftOf(draft);
    if (draft && !fallback) throw new Error(`Unknown draft ${draft}`);
    const retrieval = registry.find(entry => Array.isArray(entry) && entry.length === 2 &&
      typeof entry[0] === "string" && entry[1] === root);
    const base = retrieval ? uri(anonymous, (retrieval as Json[])[0] as string).split("#")[0] : anonymous;
    this.documents.set(base, root);
    this.index(root, base, fallback);
    this.rootBase = root instanceof Map ? this.context.get(root)!.base : base;
    this.dynamicRootBase = this.rootBase;
    registry.forEach((entry, index) => {
      const [alias, doc] = Array.isArray(entry) && entry.length === 2 && typeof entry[0] === "string"
        ? [uri(this.rootBase, entry[0]).split("#")[0], entry[1]] : [undefined, entry];
      if (alias && typeof doc === "string") return; // Resolved against canonical resources below.
      this.index(doc, alias ?? uri(anonymous, `registry/${index}`), fallback);
      if (alias) {
        const base = doc instanceof Map ? this.context.get(doc)?.base : undefined;
        this.register(alias, (base && this.documents.get(base)) || doc);
      }
    });
    for (const entry of registry) {
      if (!Array.isArray(entry) || entry.length !== 2 || typeof entry[0] !== "string" || typeof entry[1] !== "string") continue;
      const canonical = this.documents.get(uri(this.rootBase, entry[1]).split("#")[0]);
      if (canonical !== undefined) this.register(uri(this.rootBase, entry[0]).split("#")[0], canonical);
    }
    const documents = [root, ...registry.map(entry => Array.isArray(entry) ? entry[1] : entry)];
    this.discoverPointerTargets(documents);
    if (this.profile && root instanceof Map) this.installProfile(root);
    const visited = new WeakSet<JsonObject>();
    for (const document of documents) this.checkReferences(document, visited);
  }

  assertProfileSelection(reference: string): void {
    const [address, fragment] = uri(this.rootBase, reference).split("#", 2);
    const selected = fragment ? undefined : this.documents.get(address);
    const selectedProfile = selected instanceof Map && selected.has("x-tacit-profile");
    if ((this.profile || selectedProfile) && this.root !== selected) {
      throw new SchemaError("/$schema", "header and supplied schema must select the same reading profile");
    }
  }

  private register(address: string, node: Schema): void {
    const existing = this.documents.get(address);
    if (this.profile && existing !== undefined && existing !== node &&
        stringifyJson(existing) !== stringifyJson(node!)) {
      throw new SchemaError("/allOf/0/$ref", "duplicate schema resource ID " + address);
    }
    if (!this.documents.has(address)) this.documents.set(address, node);
  }

  private installProfile(root: JsonObject): void {
    const annotation = root.get("x-tacit-profile");
    const allowed = new Set(["$schema", "$id", "id", "$comment", "title", "description", "allOf", "x-tacit-profile", "x-tacit-format"]);
    for (const key of root.keys()) {
      if (!allowed.has(key)) throw new SchemaError(pointer([key]), "a reading profile cannot add schema assertions");
    }
    const reading = annotation instanceof Map ? annotation.get("reading") : undefined;
    if (!(reading instanceof Map) || !(annotation instanceof Map) || annotation.size !== 1) {
      throw new SchemaError("/x-tacit-profile", "expected a reading overlay map");
    }
    const all = root.get("allOf");
    const branch = Array.isArray(all) && all.length === 1 ? all[0] : undefined;
    const reference = branch instanceof Map && branch.size === 1 ? branch.get("$ref") : undefined;
    if (typeof reference !== "string" || !reference || reference.split("#")[1]) {
      throw new SchemaError("/allOf", "expected one reference to a schema resource root");
    }
    const imported = this.target(reference, root, false);
    if (!(imported instanceof Map)) throw new SchemaError("/allOf/0/$ref", "imported schema resource is missing");
    if (imported.has("x-tacit-profile")) throw new SchemaError("/allOf/0/$ref", "cannot import a reading profile");
    const importedContext = this.context.get(imported)!;
    if (this.context.get(root)?.draft !== importedContext.draft) {
      throw new SchemaError("/allOf/0/$ref", "profile and imported schema must use the same draft");
    }
    this.dynamicRootBase = importedContext.base;
    const targets = this.profileTargets(imported, importedContext.path);
    for (const [path, overlay] of reading) {
      const location = pointer(["x-tacit-profile", "reading", path]);
      const target = targets.get(path);
      if (!target) throw new SchemaError(location, "overlay pointer must select a schema object");
      if (!(overlay instanceof Map) || overlay.size !== 1 || !overlay.has("x-tacit-positional")) {
        throw new SchemaError(location, "expected only x-tacit-positional");
      }
      const value = overlay.get("x-tacit-positional")!;
      const declaration = pointer([...this.context.get(target)!.path, "x-tacit-positional"]);
      if (target.has("x-tacit-positional") && stringifyJson(target.get("x-tacit-positional")!) !== stringifyJson(value)) {
        throw new SchemaError(location, "conflicting positional declaration at " + declaration);
      }
      this.overlays.set(target, { value, pointer: location + "/x-tacit-positional" });
    }
    for (const path of reading.keys()) this.positional(this.resolve(targets.get(path)));
  }

  private profileTargets(imported: JsonObject, importedPath: string[]): Map<string, JsonObject> {
    const targets = new Map<string, JsonObject>();
    const visit = (node: Schema, path: string[]) => {
      if (!(node instanceof Map)) return;
      const location = pointer(path);
      if (targets.has(location)) return;
      targets.set(location, node);
      for (const [child, segments] of schemaChildren(node)) visit(child, [...path, ...segments]);
      for (const keyword of ["$ref", "$dynamicRef"]) {
        const reference = node.get(keyword);
        if (typeof reference !== "string") continue;
        const target = this.profileReference(node, imported, importedPath, reference);
        if (target) visit(...target);
      }
    };
    visit(imported, []);
    return targets;
  }

  private profileReference(source: JsonObject, imported: JsonObject, importedPath: string[],
                           reference: string): [JsonObject, string[]] | undefined {
    const [address, encoded = ""] = uri(this.context.get(source)!.base, reference).split("#", 2);
    let fragment: string;
    try { fragment = decodeURIComponent(encoded); }
    catch { return; }
    if (!fragment.startsWith("/")) return;
    const document = this.documents.get(address);
    if (!(document instanceof Map)) return;
    const documentContext = this.context.get(document)!;
    const segments = pointerSegments(fragment);
    const path = [...documentContext.path, ...segments];
    if (importedPath.some((key, index) => path[index] !== key)) return;
    const relative = path.slice(importedPath.length);

    let target: Schema = document;
    let context = documentContext;
    for (const key of segments) {
      target = pointerChild(target, key);
      if (target instanceof Map) context = this.context.get(target) ?? context;
    }
    if (!(target instanceof Map) || relative.reduce<Schema>(pointerChild, imported) !== target) return;
    this.index(target, context.base, context.draft, path);
    return [target, relative];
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
          this.register(base, node);
        }
      }
      for (const key of ["$anchor", "$dynamicAnchor"]) {
        const name = node.get(key);
        if (typeof name === "string") this.anchors.set(base + "#" + name, node);
      }
    }
    this.context.set(node, { base, draft, path });
    const patterns = node.get("patternProperties");
    if (patterns instanceof Map) {
      for (const pattern of patterns.keys()) {
        if (this.patterns.has(pattern)) continue;
        const location = pointer([...path, "patternProperties", pattern]);
        let expression: RegExp;
        try { expression = new RegExp(pattern, "u"); }
        catch { throw new SchemaError(location, `invalid patternProperties expression ${JSON.stringify(pattern)}`); }
        const unsupported = this.strict ? outsidePortablePattern(pattern) : undefined;
        if (unsupported) throw new SchemaError(location, `unsupported patternProperties expression ${JSON.stringify(pattern)}: ${unsupported}`);
        this.patterns.set(pattern, expression);
      }
    }
    for (const [child, segments] of schemaChildren(node)) {
      this.index(child, base, draft, [...path, ...segments]);
    }
  }

  private checkAnnotations(node: JsonObject, path: string[]): void {
    for (const [key, value] of node) {
      if (key.startsWith("x-tacit-") && !schemaAnnotations.some(annotation => annotation === key)) {
        throw new SchemaError(pointer([...path, key]), "unknown Tacit annotation");
      }
      if (key === "x-tacit-schema-syntax" && !schemaForms.includes(value as (typeof schemaForms)[number])) {
        throw new SchemaError(pointer([...path, key]), "expected a recognized Tacit schema shorthand");
      }
    }
  }

  private discoverPointerTargets(documents: Schema[]): void {
    const roots = new Set(documents);
    while (true) {
      const visited = new WeakSet<JsonObject>();
      const pointers: { source: JsonObject; reference: string; depth: number; defer: boolean }[] = [];
      const collect = (node: Schema) => {
        if (!(node instanceof Map) || visited.has(node)) return;
        visited.add(node);
        for (const keyword of ["$ref", "$dynamicRef"]) {
          const reference = node.get(keyword);
          if (typeof reference !== "string") continue;
          const destination = this.pointerTarget(reference, node);
          if (destination?.node instanceof Map && !this.context.has(destination.node)) {
            pointers.push({ source: node, reference, depth: destination.path.length, defer: destination.unknownAncestor });
          }
        }
        for (const [child] of schemaChildren(node)) collect(child);
      };
      for (const document of roots) collect(document);
      if (!pointers.length) return;
      pointers.sort((left, right) => left.depth - right.depth);
      // An indirect reference can still establish the scope of an ancestor.
      // First discover targets independent of unknown resource boundaries.
      const independent = pointers.filter(candidate => !candidate.defer);
      for (const { source, reference } of independent.length ? independent : pointers.slice(0, 1)) {
        const target = this.target(reference, source, false);
        if (target instanceof Map) roots.add(target);
      }
    }
  }

  private pointerTarget(reference: string, from: JsonObject): {
    node: Schema; base: string; draft?: number; path: string[]; unknownAncestor: boolean;
  } | undefined {
    const [document, encoded = ""] = uri(this.context.get(from)?.base ?? this.rootBase, reference).split("#", 2);
    let fragment: string;
    try { fragment = decodeURIComponent(encoded); }
    catch { return; }
    if (!fragment.startsWith("/")) return;
    let node = this.documents.get(document);
    const resource = node instanceof Map ? this.context.get(node) : undefined;
    const segments = pointerSegments(fragment);
    let context = resource;
    let unknownAncestor = false;
    for (const [index, key] of segments.entries()) {
      const child = pointerChild(node, key);
      node = child;
      if (!(child instanceof Map)) continue;
      const known = this.context.get(child);
      if (known) {
        context = known;
        unknownAncestor = false;
      } else if (index + 1 < segments.length &&
          ["$id", "id", "$schema"].some(keyword => typeof child.get(keyword) === "string")) {
        unknownAncestor = true;
      }
    }
    return { node, base: context?.base ?? document, draft: context?.draft, path: [...(resource?.path ?? []), ...segments], unknownAncestor };
  }

  private checkReferences(node: Schema, visited: WeakSet<JsonObject>): void {
    if (!(node instanceof Map) || visited.has(node)) return;
    visited.add(node);
    const path = this.context.get(node)?.path ?? [];
    for (const keyword of ["$ref", "$dynamicRef"] as const) {
      const reference = node.get(keyword);
      if (typeof reference !== "string") continue;
      const target = this.target(reference, node, keyword === "$dynamicRef");
      if (this.strict && reference.startsWith("#") && !(target instanceof Map) && typeof target !== "boolean") {
        throw new SchemaError(pointer([...path, keyword]), `unresolved local schema reference ${JSON.stringify(reference)}`);
      }
      this.checkReferences(target, visited);
    }
    for (const [child] of schemaChildren(node)) this.checkReferences(child, visited);
  }

  private target(reference: string, from: JsonObject, dynamic: boolean): Schema {
    const base = this.context.get(from)?.base ?? this.rootBase;
    const [document, encoded = ""] = uri(base, reference).split("#", 2);
    let fragment: string;
    try { fragment = decodeURIComponent(encoded); }
    catch { return; }
    let node = this.documents.get(document);
    if (!fragment) return node;
    if (fragment.startsWith("/")) {
      const destination = this.pointerTarget(reference, from)!;
      // A pointer can establish a schema-bearing location outside the keyword walk.
      this.index(destination.node, destination.base, destination.draft, destination.path);
      return destination.node;
    }
    node = this.anchors.get(document + "#" + fragment);
    if (dynamic && node instanceof Map && node.get("$dynamicAnchor") === fragment) {
      const outer = this.anchors.get(this.dynamicRootBase + "#" + fragment);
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
    if (typeof ref === "string" && draft !== undefined && draft <= 7) {
      return this.mergePositions([follow(ref, false), { positional: this.overlays.get(node) }]);
    }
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
      const path = this.context.get(node)?.path ?? [];
      own.positional = {
        value: node.get("x-tacit-positional")!,
        pointer: pointer([...path, "x-tacit-positional"]),
      };
    }
    own.positional = this.overlays.get(node) ?? own.positional;
    if (node !== this.root && this.localFormat && node.has("x-tacit-format")) {
      Object.assign(own, this.localFormat(node.get("x-tacit-format")!));
    }
    const parts = [own];
    for (const key of ["anyOf", "oneOf"] as const) {
      const branches = node.get(key);
      if (!Array.isArray(branches) || !branches.length) continue;
      const variants = branches.map(branch => this.resolve(branch));
      const common = union(variants);
      if (this.profile) {
        const objects = variants.filter(branch => allows(branch, "object"));
        const positions = this.mergePositions(objects).positional;
        if (objects.length === 1 && positions) parts.push({ positional: positions });
      }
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
    return this.mergePositions(parts);
  }

  private mergePositions(parts: Effective[]): Effective {
    if (this.profile) {
      const positions = parts.flatMap(part => part.positional ? [part.positional] : []);
      const first = positions[0];
      const conflict = positions.find(position => stringifyJson(position.value) !== stringifyJson(first.value));
      if (conflict) throw new SchemaError(conflict.pointer, "conflicting positional declaration at " + first.pointer);
    }
    return merge(parts);
  }

  property(s: Effective, key: string): Effective {
    if (s.properties?.has(key)) return this.resolve(s.properties.get(key));
    for (const [pattern, schema] of s.patternProperties ?? []) {
      if (this.patterns.get(pattern)!.test(key)) return this.resolve(schema);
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
