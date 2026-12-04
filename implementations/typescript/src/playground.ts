import { complete } from "./completion.js";
import { validate, validationCoverage } from "./validate.js";
import { FormatConfig, decode, encode, format, parseJson, stringifyJson, type Json } from "./codec.js";

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  schemaSyntax?: "json" | "tacit";
  preset: "default" | "readable" | "compact" | "compact-positional";
  tables: boolean;
  comments?: boolean;
  validate?: boolean;
}

export function createPlayground(readable: FormatConfig, lite: Json) {
  let cached: { text: string; syntax: "json" | "tacit"; schema: Json } | undefined;

  function readSchema(text: string, syntax: "json" | "tacit"): Json {
    if (cached?.text === text && cached.syntax === syntax) return cached.schema;
    try {
      const schema = syntax === "tacit" ? decode(text, lite) : parseJson(text);
      if (!(schema instanceof Map) && typeof schema !== "boolean") {
        throw new Error("expected an object or boolean");
      }
      cached = { text, syntax, schema };
      return schema;
    } catch (error) {
      throw new Error(`Schema: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  function inspect(request: PlaygroundRequest) {
    const schema = readSchema(request.schema, request.schemaSyntax ?? "json");
    const options = {
      compact: request.preset === "readable" ? undefined : request.preset !== "default",
      positional: request.preset === "compact-positional",
      formatConfig: request.preset === "readable" ? readable : undefined,
      tables: request.tables,
      comments: request.comments,
    };
    const value = request.mode === "encode" ? parseJson(request.input)
      : request.mode === "decode" || request.validate ? decode(request.input, schema) : undefined;
    const validation = request.validate ? { issues: validate(value!, schema), unchecked: validationCoverage(schema) } : undefined;
    const result = request.mode === "decode" ? stringifyJson(value!, 2) + "\n"
      : request.mode === "encode" ? encode(value!, schema, options)
        : format(request.input, schema, { ...options, preserveComments: true });
    return { result, ...(validation && { validation }) };
  }

  return Object.assign((request: PlaygroundRequest) => inspect(request).result, { inspect,
    complete(request: PlaygroundRequest, cursor: number) {
      return complete(request.input, cursor, readSchema(request.schema, request.schemaSyntax ?? "json"), {
        tables: request.tables, positional: request.preset === "compact-positional",
      });
    },
  });
}
