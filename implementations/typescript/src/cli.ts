#!/usr/bin/env node
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { parseArgs } from "node:util";
import { decode, encode, format, loadFormatConfig, parseJson, schemaReference, stringifyJson } from "./index.js";

import { bindProfileHeader, bindProfileSource, loadReference, loadRegistry, loadSchema } from "./schema-files.js";

const usage = `Usage:
  tacit encode SCHEMA [DATA.json] [--compact] [--tables|--no-tables] [--markers|--no-markers] [--inline-lists|--no-inline-lists] [--inline-maps|--no-inline-maps] [--list-width N] [--comments|--no-comments] [--header REF]
  tacit decode SCHEMA [DATA.tacit]
  tacit decode DATA.tacit   # resolve the schema from the document header
  tacit format SCHEMA [DATA.tacit] [--compact] [--tables|--no-tables] [--markers|--no-markers] [--inline-lists|--no-inline-lists] [--inline-maps|--no-inline-maps] [--list-width N] [--comments|--no-comments] [--header REF]
  tacit format DATA.tacit   # resolve the schema from the document header
  tacit encode|format ... [--format-config FILE] [--schema-format] [--positional|--no-positional]
  tacit COMMAND ... [--registry DIR] [--draft DRAFT] [--strict]`;

const read = (file?: string) => readFileSync(file && file !== "-" ? file : 0, "utf8");
function main(): void {
  const parsed = parseArgs({
    allowPositionals: true,
    tokens: true,
    options: {
      "help": { type: "boolean", short: "h" },
      "tables": { type: "boolean" },
      "no-tables": { type: "boolean" },
      "compact": { type: "boolean" },
      "format-config": { type: "string" },
      "schema-format": { type: "boolean" },
      "positional": { type: "boolean" },
      "no-positional": { type: "boolean" },
      "markers": { type: "boolean" },
      "no-markers": { type: "boolean" },
      "inline-lists": { type: "boolean" },
      "no-inline-lists": { type: "boolean" },
      "inline-maps": { type: "boolean" },
      "no-inline-maps": { type: "boolean" },
      "list-width": { type: "string" },
      "comments": { type: "boolean" },
      "no-comments": { type: "boolean" },
      "header": { type: "string" },
      "registry": { type: "string" },
      "draft": { type: "string" },
      "strict": { type: "boolean" },
    },
  });
  const [command, schema, data, ...rest] = parsed.positionals;
  const flags = parsed.values;
  if (flags.help) { process.stdout.write(usage + "\n"); return; }
  if (!schema || rest.length || (command !== "encode" && command !== "decode" && command !== "format")) throw new Error(usage);
  const options = { strict: flags.strict, draft: flags.draft, registry: flags.registry ? loadRegistry(flags.registry) : [] };
  if (flags["list-width"] !== undefined && !/^[0-9]+$/.test(flags["list-width"])) {
    throw new Error("list width must be a positive integer");
  }
  if (command === "decode" && (flags["format-config"] !== undefined || flags["schema-format"])) {
    throw new Error("--format-config and --schema-format apply to encode and format");
  }
  const toggle = (name: string) => {
    const flag = parsed.tokens.findLast(token =>
      token.kind === "option" && (token.name === name || token.name === `no-${name}`));
    return flag?.kind === "option" ? flag.name === name : undefined;
  };
  const rendering = {
    formatConfig: flags["format-config"] === undefined ? undefined : loadFormatConfig(flags["format-config"]),
    schemaFormat: flags["schema-format"], positional: toggle("positional"),
    ...options, compact: flags.compact, tables: toggle("tables"), markers: toggle("markers"), inlineLists: toggle("inline-lists"),
    inlineMaps: toggle("inline-maps"), listWidth: flags["list-width"] === undefined ? undefined : Number(flags["list-width"]),
    comments: toggle("comments"), schemaRef: flags.header,
  };
  if (command === "encode") {
    const selected = loadSchema(schema, options);
    bindProfileSource(schema, selected, options);
    rendering.registry = options.registry;
    process.stdout.write(encode(parseJson(read(data)), selected, rendering));
    return;
  }

  // A single Tacit path can be an input with a header or a schema with stdin.
  const possibleDocument = data === undefined && schema.endsWith(".tacit") ? read(schema) : undefined;
  const ref = possibleDocument === undefined ? undefined : schemaReference(possibleDocument);
  let stdin: string | undefined;
  if (command === "decode" && data === undefined && ref === undefined) {
    // When stdin supplies data, the positional argument remains the schema.
    stdin = process.stdin.isTTY ? "" : read();
    if (!stdin) {
      throw new Error("Provide a schema and Tacit input, or a Tacit document with a schema header. JSON input is not supported; convert with `tacit encode SCHEMA data.json`");
    }
  }
  const text = ref === undefined ? stdin ?? read(data) : possibleDocument!;
  const resolved = ref === undefined
    ? loadSchema(schema, options)
    : loadReference(ref, resolve(schema), options);
  if (ref === undefined) bindProfileSource(schema, resolved, options);
  else if (!/^[A-Za-z][A-Za-z0-9+.-]*:/.test(ref)) bindProfileSource(resolve(dirname(schema), ref), resolved, options);
  bindProfileHeader(schemaReference(text), resolve(ref !== undefined ? schema : data ?? schema), resolved, options);
  rendering.registry = options.registry;
  if (command === "format") process.stdout.write(format(text, resolved, {
    ...rendering,
    preserveComments: true,
    onCommentFallback: () => process.stderr.write("warning: comments prevented reformatting, output unchanged\n"),
  }));
  else process.stdout.write(stringifyJson(decode(text, resolved, options), 2) + "\n");
}

try { main(); }
catch (error) {
  process.stderr.write((error as Error).message + "\n");
  process.exitCode = 1;
}
