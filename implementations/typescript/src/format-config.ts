import { JsonNumber, type Json, type JsonObject } from "./json.js";
import { TacitError } from "./syntax.js";

// BEGIN GENERATED LAYOUTS
export type FormatLayout = "auto" | "inline" | "block" | "groups" | "table" | "nested-table" | "markers" | "rows" | "positional" | "named";
const layouts: readonly FormatLayout[] = ["auto","inline","block","groups","table","nested-table","markers","rows","positional","named"];
const positionalOptions = ["positional","positionalSeparator"];
const positionalSeparators = ["auto","space","comma"] as const;
const positionalSeparatorDefault = "space";
// END GENERATED LAYOUTS
type Container = Json[] | JsonObject;


function object(value: Json | undefined, field: string, keys?: string[]): JsonObject {
  if (!(value instanceof Map)) throw new TacitError(`format config: ${field} must be an object`);
  for (const key of value.keys()) {
    if (keys && !keys.includes(key)) throw new TacitError(`format config: unknown ${field} key ${JSON.stringify(key)}`);
  }
  return value;
}

function choice<T extends string>(record: JsonObject, key: string, choices: readonly T[], fallback: T): T {
  if (!record.has(key)) return fallback;
  const value = record.get(key);
  if (typeof value !== "string" || !choices.includes(value as T)) {
    throw new TacitError(`format config: ${key} must be one of ${choices.join(", ")}`);
  }
  return value as T;
}

function booleanOption(value: JsonObject, key: string): boolean | undefined {
  if (!value.has(key)) return;
  const setting = value.get(key);
  if (typeof setting !== "boolean") throw new TacitError(`format config: ${key} must be a boolean`);
  return setting;
}



export function localPositionalFormat(value: Json) {
  // Report errors after the encoder knows which data value uses the schema.
  try {
    const local = object(value, "nested x-tacit-format", [...positionalOptions, "defaults"]);
    const settings = local.has("defaults")
      ? object(local.get("defaults"), "nested x-tacit-format defaults", positionalOptions)
      : local;
    if (local.has("defaults") && positionalOptions.some(key => local.has(key))) {
      throw new TacitError("format config: nested x-tacit-format must use either direct settings or defaults");
    }
    return {
      positionalOutput: booleanOption(settings, "positional"),
      positionalSeparator: settings.has("positionalSeparator")
        ? choice(settings, "positionalSeparator", positionalSeparators, positionalSeparatorDefault)
        : undefined,
    };
  } catch (error) {
    if (!(error instanceof TacitError)) throw error;
    return { localFormatError: error.message };
  }
}

export class FormatConfig {
  // BEGIN GENERATED OPTIONS TYPES
  readonly profile: "default" | "compact";
  readonly assignmentSeparator: "auto" | "equals";
  readonly packing: "all" | "records";
  readonly lineWidth?: number;
  readonly booleanStyle: "true-false" | "yes-no" | "on-off";
  readonly inlineLists?: boolean;
  readonly inlineMaps?: boolean;
  readonly listSeparator: "auto" | "space" | "comma";
  readonly markers: boolean;
  readonly tables: boolean;
  readonly comments: boolean;
  readonly positional: boolean;
  readonly positionalSeparator: "auto" | "space" | "comma";
  readonly inlineContainers: "block" | "bracketed";
  readonly inlineMapSeparator: "equals" | "space";
  readonly schemaKeywordPacking: "block" | "inline";
  readonly keyColon: "omit" | "prefer" | "maps";
  readonly emptyCollections: "explicit" | "implicit-when-safe";
  // END GENERATED OPTIONS TYPES
  private readonly paths = new Map<string[], FormatLayout>();

  private readonly config: JsonObject;

  static fromSchema(schema: Json | undefined, override?: FormatConfig): FormatConfig | undefined {
    if (!(schema instanceof Map) || !schema.has("x-tacit-format")) return override;
    const base = new FormatConfig(schema.get("x-tacit-format")!);
    if (!override) return base;
    const combined = new Map([...base.config, ...override.config]);
    for (const section of ["defaults", "paths"]) {
      const first = base.config.get(section);
      const second = override.config.get(section);
      if (first instanceof Map && second instanceof Map) combined.set(section, new Map([...first, ...second]));
    }
    return new FormatConfig(combined);
  }

  constructor(value: Json) {
    const config = object(value, "root", ["profile", "defaults", "paths"]);
    this.config = config;
    // BEGIN GENERATED OPTION READERS
    this.profile = choice(config, "profile", ["default","compact"], "default");
    const defaults = config.has("defaults")
      ? object(config.get("defaults"), "defaults", ["assignmentSeparator","packing","lineWidth","booleanStyle","inlineLists","inlineMaps","listSeparator","markers","tables","comments","positional","positionalSeparator","inlineContainers","inlineMapSeparator","schemaKeywordPacking","keyColon","emptyCollections"])
      : new Map<string, Json>();
    this.assignmentSeparator = choice(defaults, "assignmentSeparator", ["auto","equals"], "auto");
    this.packing = choice(defaults, "packing", ["all","records"], "all");
    if (defaults.has("lineWidth")) {
      const value = defaults.get("lineWidth");
      const width = value instanceof JsonNumber && /^[1-9]\d*$/.test(value.source) ? Number(value.source) : NaN;
      if (!Number.isSafeInteger(width) || width < 1 || width > 9007199254740991) throw new TacitError("format config: lineWidth must be a positive integer");
      this.lineWidth = width;
    }
    this.booleanStyle = choice(defaults, "booleanStyle", ["true-false","yes-no","on-off"], "true-false");
    this.inlineLists = booleanOption(defaults, "inlineLists");
    this.inlineMaps = booleanOption(defaults, "inlineMaps");
    this.listSeparator = choice(defaults, "listSeparator", ["auto","space","comma"], "auto");
    this.markers = booleanOption(defaults, "markers") ?? false;
    this.tables = booleanOption(defaults, "tables") ?? false;
    this.comments = booleanOption(defaults, "comments") ?? false;
    this.positional = booleanOption(defaults, "positional") ?? false;
    this.positionalSeparator = choice(defaults, "positionalSeparator", ["auto","space","comma"], "space");
    this.inlineContainers = choice(defaults, "inlineContainers", ["block","bracketed"], "block");
    this.inlineMapSeparator = choice(defaults, "inlineMapSeparator", ["equals","space"], "equals");
    this.schemaKeywordPacking = choice(defaults, "schemaKeywordPacking", ["block","inline"], "block");
    this.keyColon = choice(defaults, "keyColon", ["omit","prefer","maps"], "omit");
    this.emptyCollections = choice(defaults, "emptyCollections", ["explicit","implicit-when-safe"], "explicit");
    // END GENERATED OPTION READERS
    if (!config.has("paths")) return;
    for (const [pointer, layout] of object(config.get("paths"), "paths")) {
      if ((pointer !== "" && !pointer.startsWith("/")) || /~(?![01])/.test(pointer)) {
        throw new TacitError(`format config: invalid JSON Pointer ${JSON.stringify(pointer)}`);
      }
      if (typeof layout !== "string" || !layouts.includes(layout as FormatLayout)) {
        throw new TacitError(`format config: invalid layout at ${JSON.stringify(pointer)}`);
      }
      const segments = pointer === "" ? [] : pointer.slice(1).split("/")
        .map(segment => segment.replace(/~1/g, "/").replace(/~0/g, "~"));
      this.paths.set(segments, layout as FormatLayout);
    }
  }

  layoutsFor(value: Json): WeakMap<Container, FormatLayout> {
    const result = new WeakMap<Container, FormatLayout>();
    for (const [segments, layout] of this.paths) {
      let node: Json | undefined = value;
      for (const segment of segments) {
        node = node instanceof Map ? node.get(segment)
          : Array.isArray(node) && /^(?:0|[1-9][0-9]*)$/.test(segment) ? node[Number(segment)]
          : undefined;
      }
      if (node instanceof Map || (Array.isArray(node) && layout !== "positional" && layout !== "named")) {
        result.set(node, layout);
      }
    }
    return result;
  }
}
