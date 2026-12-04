import { FormatConfig, decode, encode, format, parseJson, stringifyJson, type Json } from "./codec.js";

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  schemaSyntax?: "json" | "tacit";
  preset: "default" | "readable" | "compact";
  tables: boolean;
}

export function runPlayground(request: PlaygroundRequest, readable: FormatConfig, lite: Json): string {
  let schema;
  try {
    schema = request.schemaSyntax === "tacit" ? decode(request.schema, lite) : parseJson(request.schema);
    if (!(schema instanceof Map) && typeof schema !== "boolean") {
      throw new Error("expected an object or boolean");
    }
  } catch (error) {
    throw new Error(`Schema: ${error instanceof Error ? error.message : String(error)}`);
  }

  const options = {
    compact: request.preset === "readable" ? undefined : request.preset === "compact",
    formatConfig: request.preset === "readable" ? readable : undefined,
    tables: request.tables,
  };
  if (request.mode === "decode") return stringifyJson(decode(request.input, schema), 2) + "\n";
  if (request.mode === "encode") return encode(parseJson(request.input), schema, options);
  return format(request.input, schema, { ...options, preserveComments: true });
}
