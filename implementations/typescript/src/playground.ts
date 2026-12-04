import { FormatConfig, decode, encode, format, parseJson, stringifyJson } from "./codec.js";

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  preset: "default" | "readable" | "compact";
  tables: boolean;
}

const readable = new FormatConfig(parseJson('{"profile":"compact","defaults":{"packing":"records","lineWidth":100}}'));

export function runPlayground(request: PlaygroundRequest): string {
  let schema;
  try {
    schema = parseJson(request.schema);
    if (!(schema instanceof Map) && typeof schema !== "boolean") {
      throw new Error("expected an object or boolean");
    }
  } catch (error) {
    throw new Error(`Schema: ${error instanceof Error ? error.message : String(error)}`);
  }

  const options = {
    compact: request.preset !== "default",
    formatConfig: request.preset === "readable" ? readable : undefined,
    tables: request.tables,
  };
  if (request.mode === "decode") return stringifyJson(decode(request.input, schema), 2) + "\n";
  if (request.mode === "encode") return encode(parseJson(request.input), schema, options);
  return format(request.input, schema, { ...options, preserveComments: true });
}
