import { complete } from "./completion.js";
import { Decoder, type DocumentLayout } from "./decoder.js";
import { Encoder } from "./encoder.js";
import { commentBoundaries, restoreComments } from "./format-comments.js";
import { JsonNumber, parseJsonForDisplay, stringifyJsonForDisplay } from "./json.js";
import { Resolver } from "./schema.js";
import { validate, validationCoverage, type ValidationIssue } from "./validate.js";
import {
  FormatConfig, decode, encode, format, parseJson, schemaReference, stringifyJson,
  type FormatOptions, type Json, type JsonObject, type SchemaOptions,
} from "./codec.js";

export class PlaygroundSchemaError extends Error {}

export interface ConformanceCaseOptions {
  compact?: boolean;
  positional?: boolean;
  tables?: boolean;
  comments?: boolean;
  markers?: boolean;
  inlineLists?: boolean;
  inlineMaps?: boolean;
  listWidth?: number;
  printWidth?: number;
  schemaRef?: string;
  schemaFormat?: boolean;
  formatConfig?: string;
  registry?: string;
  draft?: string;
  strict?: boolean;
}

export interface LoadedConformanceCase {
  name: string;
  slug: string;
  input: string;
  hasSchema: boolean;
  schema: string;
  value?: string;
  text?: string;
  hasDiagnostic: boolean;
  options: ConformanceCaseOptions;
}

export function conformanceSlug(name: string): string {
  return name.toLowerCase().replace(/[^\p{L}\p{M}\p{N}_ -]/gu, "").replaceAll(" ", "-");
}

export function loadConformanceCase(jsonText: string, anchor = ""): LoadedConformanceCase {
  const parsed = parseJsonForDisplay(jsonText);
  if (!Array.isArray(parsed) || !parsed.every(entry => entry instanceof Map)) {
    throw new Error("Conformance corpus must be a JSON array of objects");
  }
  const fixture = anchor === ""
    ? parsed[0]
    : parsed.find(entry => {
      const name = entry.get("name");
      return typeof name === "string" && conformanceSlug(name) === anchor;
    });
  if (!fixture) throw new Error(`Unknown conformance case "${anchor}"`);

  const name = fixture.get("name");
  if (typeof name !== "string") throw new Error("Conformance case is missing a string name");
  const rawInput = fixture.get("input") ?? fixture.get("text");
  if (typeof rawInput !== "string") throw new Error(`Conformance case "${name}" is missing text input`);

  const hasSchema = fixture.has("schema");
  const rawSchema = fixture.get("schema");
  const schema = !hasSchema
    ? ""
    : rawSchema === "meta-light"
      ? '"meta-light"'
      : stringifyJsonForDisplay(rawSchema!, 2);

  const options: ConformanceCaseOptions = {};
  const rawOptions = fixture.get("options");
  if (rawOptions instanceof Map) {
    for (const key of [
      "compact", "positional", "tables", "comments", "markers",
      "inlineLists", "inlineMaps", "schemaFormat", "strict",
    ] as const) {
      const value = rawOptions.get(key);
      if (typeof value === "boolean") options[key] = value;
    }
    const listWidth = rawOptions.get("listWidth");
    if (listWidth instanceof JsonNumber) options.listWidth = Number(listWidth.source);
    for (const key of ["schemaRef", "draft"] as const) {
      const value = rawOptions.get(key);
      if (typeof value === "string") options[key] = value;
    }
    if (rawOptions.has("formatConfig")) {
      options.formatConfig = stringifyJsonForDisplay(rawOptions.get("formatConfig")!, 2);
    }
    if (rawOptions.has("registry")) {
      options.registry = stringifyJsonForDisplay(rawOptions.get("registry")!, 2);
    }
  }

  return {
    name,
    slug: conformanceSlug(name),
    input: rawInput,
    hasSchema,
    schema,
    ...(fixture.has("value") && { value: stringifyJsonForDisplay(fixture.get("value")!, 2) + "\n" }),
    ...(typeof fixture.get("text") === "string" && { text: fixture.get("text") as string }),
    hasDiagnostic: fixture.has("diagnostic"),
    options,
  };
}

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  schemaSyntax?: "json" | "tacit";
  preset?: "default" | "readable" | "compact" | "compact-positional";
  compact?: boolean;
  positional?: boolean;
  tables?: boolean;
  comments?: boolean;
  markers?: boolean;
  inlineLists?: boolean;
  inlineMaps?: boolean;
  listWidth?: number;
  printWidth?: number;
  schemaRef?: string;
  schemaFormat?: boolean;
  formatConfig?: string;
  registry?: string;
  draft?: string;
  strict?: boolean;
  validate?: boolean;
}

function locateIssues(issues: ValidationIssue[], layout: DocumentLayout) {
  return issues.flatMap(({ path, message }) => {
    if (message === "value is forbidden by the schema") {
      const slash = path.lastIndexOf("/");
      const key = path.slice(slash + 1).replace(/~1/g, "/").replace(/~0/g, "~");
      const column = layout.tableColumns.get(path.slice(0, slash))?.get(key);
      if (column) return [{ ...column, message }];
    }
    let anchor = layout.anchors.get(path);
    while (!anchor && path) {
      path = path.slice(0, path.lastIndexOf("/"));
      anchor = layout.anchors.get(path);
    }
    return anchor ? [{ from: anchor.start + anchor.indent, to: anchor.start + anchor.raw.length, message }] : [];
  });
}

export function createPlayground(readable: FormatConfig, lite: Json) {
  let cached: { text: string; syntax: "json" | "tacit"; schema: Json | undefined } | undefined;
  let cachedRegistry: { text: string; registry: Json[] } | undefined;
  let cachedFormatConfig: { text: string; config: FormatConfig } | undefined;

  function readSchema(text: string, syntax: "json" | "tacit"): Json | undefined {
    if (cached && cached.text === text && cached.syntax === syntax) return cached.schema;
    try {
      if (!text.trim()) {
        cached = { text, syntax, schema: undefined };
        return undefined;
      }
      let schema = syntax === "tacit" ? decode(text, lite) : parseJson(text);
      if (syntax === "json" && schema === null) {
        cached = { text, syntax, schema: undefined };
        return undefined;
      }
      if (syntax === "json" && schema === "meta-light") schema = lite;
      if (!(schema instanceof Map) && typeof schema !== "boolean") {
        throw new Error("expected an object or boolean");
      }
      cached = { text, syntax, schema };
      return schema;
    } catch (error) {
      throw new PlaygroundSchemaError(`Schema: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  function schemaLayout(text: string, syntax: "json" | "tacit") {
    const value = readSchema(text, syntax);
    if (!(value instanceof Map) || (syntax === "json" && text.trim() === '"meta-light"')) return;
    const annotation = value.get("x-tacit-format");
    if (annotation !== undefined && !(annotation instanceof Map)) return;
    const defaults = annotation?.get("defaults");
    if (defaults !== undefined && !(defaults instanceof Map)) return;
    return { profile: annotation?.get("profile"), defaults: Object.fromEntries(defaults ?? []) };
  }

  function editSchemaLayout(
    text: string, syntax: "json" | "tacit", field: string, value: string,
  ): string {
    if (!schemaLayout(text, syntax)) throw new PlaygroundSchemaError("Formatting requires an editable schema object.");
    const schema = new Map(readSchema(text, syntax) as JsonObject);
    const original = schema.get("x-tacit-format");
    const config: JsonObject = field === "expanded"
      ? new Map<string, Json>([["profile", "default"]])
      : new Map(original instanceof Map ? original : []);
    if (field === "profile") {
      if (value) config.set("profile", value);
      else config.delete("profile");
    } else if (field !== "expanded") {
      const current = config.get("defaults");
      const defaults: JsonObject = new Map(current instanceof Map ? current : []);
      if (value) defaults.set(field, value === "true" ? true : value === "false" ? false : value);
      else defaults.delete(field);
      if (defaults.size) config.set("defaults", defaults);
      else config.delete("defaults");
    }
    if (config.size) {
      new FormatConfig(config);
      schema.set("x-tacit-format", config);
    } else {
      schema.delete("x-tacit-format");
    }
    if (syntax === "json") return stringifyJson(schema, 2) + "\n";

    const resolver = new Resolver(lite);
    const source = new Decoder(text, resolver, true);
    source.decode();
    const layout = source.layout!;
    const output = new Encoder(resolver, { schemaRef: schemaReference(text) }, {
      hasSourceComments: layout.comments.size > 0,
      commentBoundaries: commentBoundaries(schema, layout),
    }).encode(schema);
    if (!layout.comments.size) return output;
    const restored = restoreComments(output, schema, layout, resolver);
    if (restored === undefined) {
      throw new PlaygroundSchemaError("Could not preserve schema comments. Edit the format annotation directly.");
    }
    return restored;
  }

  function readRegistry(text?: string): Json[] | undefined {
    if (!text?.trim()) return undefined;
    if (cachedRegistry?.text === text) return cachedRegistry.registry;
    try {
      const parsed = parseJson(text);
      if (!Array.isArray(parsed)) throw new Error("expected a JSON array");
      cachedRegistry = { text, registry: parsed };
      return parsed;
    } catch (error) {
      throw new PlaygroundSchemaError(`Schema registry: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  function readFormatConfig(text?: string): FormatConfig | undefined {
    if (!text?.trim()) return undefined;
    if (cachedFormatConfig?.text === text) return cachedFormatConfig.config;
    try {
      const config = new FormatConfig(parseJson(text));
      cachedFormatConfig = { text, config };
      return config;
    } catch (error) {
      throw new Error(`Format config: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  function inspect(request: PlaygroundRequest) {
    const schema = readSchema(request.schema, request.schemaSyntax ?? "json");
    const registry = readRegistry(request.registry);
    const customFormatConfig = readFormatConfig(request.formatConfig);
    const schemaOptions: SchemaOptions = {
      ...(registry !== undefined && { registry }),
      ...(request.draft !== undefined && { draft: request.draft }),
      ...(request.strict !== undefined && { strict: request.strict }),
    };
    const hasCustomConfig = Boolean(customFormatConfig || request.schemaFormat);
    const compact = request.compact !== undefined
      ? request.compact
      : request.preset === undefined || request.preset === "readable" || hasCustomConfig
        ? undefined
        : request.preset !== "default";
    const formatConfig = customFormatConfig ??
      (request.preset === "readable" && !request.schemaFormat ? readable : undefined);
    const positional = request.positional ?? (request.preset === "compact-positional" ? true : undefined);
    const options: FormatOptions = {
      ...schemaOptions,
      ...(compact !== undefined && { compact }),
      ...(positional !== undefined && { positional }),
      ...(formatConfig !== undefined && { formatConfig }),
      ...(request.tables !== undefined && { tables: request.tables }),
      ...(request.comments !== undefined && { comments: request.comments }),
      ...(request.markers !== undefined && { markers: request.markers }),
      ...(request.inlineLists !== undefined && { inlineLists: request.inlineLists }),
      ...(request.inlineMaps !== undefined && { inlineMaps: request.inlineMaps }),
      ...(request.listWidth !== undefined && { listWidth: request.listWidth }),
      ...(request.printWidth !== undefined && { printWidth: request.printWidth }),
      ...(request.schemaRef !== undefined && { schemaRef: request.schemaRef }),
      ...(request.schemaFormat !== undefined && { schemaFormat: request.schemaFormat }),
    };
    const decoder = request.validate && request.mode !== "encode"
      ? new Decoder(request.input, new Resolver(schema, schemaOptions.registry, schemaOptions.draft, undefined, schemaOptions.strict), true)
      : undefined;
    const value = request.mode === "encode" ? parseJson(request.input)
      : decoder ? decoder.decode() : request.mode === "decode" ? decode(request.input, schema, schemaOptions) : undefined;
    const validationSchema = schema ?? new Map();
    const validation = request.validate
      ? { issues: validate(value!, validationSchema), unchecked: validationCoverage(validationSchema) }
      : undefined;
    const result = request.mode === "decode" ? stringifyJson(value!, 2) + "\n"
      : request.mode === "encode" ? encode(value!, schema, options)
        : format(request.input, schema, { ...options, preserveComments: true });
    const diagnostics = validation && decoder?.layout && locateIssues(validation.issues, decoder.layout);
    return { result, ...(validation && { validation }), ...(diagnostics?.length && { diagnostics }) };
  }

  return Object.assign((request: PlaygroundRequest) => inspect(request).result, { inspect, schemaLayout, editSchemaLayout,
    complete(request: PlaygroundRequest, cursor: number) {
      return complete(request.input, cursor, readSchema(request.schema, request.schemaSyntax ?? "json") ?? new Map(), {
        tables: request.tables, positional: request.positional ?? (request.preset === "compact-positional" ? true : undefined),
      });
    },
  });
}
