import { complete } from "./completion.js";
import { Decoder, type DocumentLayout } from "./decoder.js";
import { Resolver } from "./schema.js";
import { validate, validationCoverage, type ValidationIssue } from "./validate.js";
import { FormatConfig, decode, encode, format, parseJson, stringifyJson, type Json } from "./codec.js";

export class PlaygroundSchemaError extends Error {}

export interface PlaygroundRequest {
  mode: "format" | "decode" | "encode";
  input: string;
  schema: string;
  schemaSyntax?: "json" | "tacit";
  preset: "default" | "readable" | "compact" | "compact-positional";
  positional?: boolean;
  tables: boolean;
  comments?: boolean;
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
      throw new PlaygroundSchemaError(`Schema: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  function inspect(request: PlaygroundRequest) {
    const schema = readSchema(request.schema, request.schemaSyntax ?? "json");
    const options = {
      compact: request.preset === "readable" ? undefined : request.preset !== "default",
      positional: request.positional ?? (request.preset === "compact-positional"),
      formatConfig: request.preset === "readable" ? readable : undefined,
      tables: request.tables,
      comments: request.comments,
    };
    const decoder = request.validate && request.mode !== "encode"
      ? new Decoder(request.input, new Resolver(schema), true) : undefined;
    const value = request.mode === "encode" ? parseJson(request.input)
      : decoder ? decoder.decode() : request.mode === "decode" ? decode(request.input, schema) : undefined;
    const validation = request.validate ? { issues: validate(value!, schema), unchecked: validationCoverage(schema) } : undefined;
    const result = request.mode === "decode" ? stringifyJson(value!, 2) + "\n"
      : request.mode === "encode" ? encode(value!, schema, options)
        : format(request.input, schema, { ...options, preserveComments: true });
    const diagnostics = validation && decoder?.layout && locateIssues(validation.issues, decoder.layout);
    return { result, ...(validation && { validation }), ...(diagnostics?.length && { diagnostics }) };
  }

  return Object.assign((request: PlaygroundRequest) => inspect(request).result, { inspect,
    complete(request: PlaygroundRequest, cursor: number) {
      return complete(request.input, cursor, readSchema(request.schema, request.schemaSyntax ?? "json"), {
        tables: request.tables, positional: request.positional ?? (request.preset === "compact-positional"),
      });
    },
  });
}
