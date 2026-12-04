import { FormatConfig, decode, encode, format, parseJson, stringifyJson, type Json } from "./codec.js";

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  schemaSyntax?: "json" | "tacit";
  preset: "default" | "readable" | "compact" | "compact-positional";
  tables: boolean;
  comments?: boolean;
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

  return (request: PlaygroundRequest): string => {
    const schema = readSchema(request.schema, request.schemaSyntax ?? "json");
    const options = {
      compact: request.preset === "readable" ? undefined : request.preset !== "default",
      positional: request.preset === "compact-positional",
      formatConfig: request.preset === "readable" ? readable : undefined,
      tables: request.tables,
      comments: request.comments,
    };
    if (request.mode === "decode") return stringifyJson(decode(request.input, schema), 2) + "\n";
    if (request.mode === "encode") return encode(parseJson(request.input), schema, options);
    return format(request.input, schema, { ...options, preserveComments: true });
  };
}
