import { Decoder } from "./decoder.js";
import { localPositionalFormat } from "./format-config.js";
import { restoreComments } from "./format-comments.js";
import { Encoder, type EncodeOptions } from "./encoder.js";
import { type Json } from "./json.js";
import { Resolver } from "./schema.js";
import { headerLine, scan, schemaHeaderPrefix } from "./lexer.js";
import { readHeader } from "./syntax.js";

export { JsonNumber, parseJson, stringifyJson, type Json, type JsonObject } from "./json.js";
export { FormatConfig, type FormatLayout } from "./format-config.js";
export { TacitError } from "./errors.js";
export { displayWidth } from "./encoder.js";

export interface SchemaOptions {
  registry?: Json[];
  draft?: string;
  /** Report unknown reserved Tacit schema annotations. */
  strict?: boolean;
}

export function decode(text: string, schema?: Json, options: SchemaOptions = {}): Json {
  return new Decoder(text, new Resolver(schema, options.registry, options.draft, undefined, options.strict)).decode();
}

export function encode(value: Json, schema?: Json, options: SchemaOptions & EncodeOptions = {}): string {
  const resolver = new Resolver(schema, options.registry, options.draft, options.schemaFormat ? localPositionalFormat : undefined, options.strict);
  return new Encoder(resolver, options).encode(value);
}

export interface FormatOptions extends SchemaOptions, EncodeOptions {
  /** Retain structural comments when normalizing layout. */
  preserveComments?: boolean;
  /** Called when comments cannot be safely placed and the original text is returned. */
  onCommentFallback?: () => void;
}

/** Normalize a Tacit document through its data model, retaining its schema header. */
export function format(text: string, schema?: Json, options: FormatOptions = {}): string {
  const resolver = new Resolver(schema, options.registry, options.draft, options.schemaFormat ? localPositionalFormat : undefined, options.strict);
  const decoder = new Decoder(text, resolver, options.preserveComments);
  const value = decoder.decode();
  const output = new Encoder(resolver, { ...options, schemaRef: options.schemaRef ?? schemaReference(text) }, {
    hasSourceComments: Boolean(decoder.layout?.comments.size),
  }).encode(value);
  if (!decoder.layout?.comments.size) return output;
  const restored = restoreComments(output, value, decoder.layout, resolver);
  if (restored !== undefined) return restored;
  options.onCommentFallback?.();
  return text;
}

export function schemaReference(text: string): string | undefined {
  const first = text.split("\n").find(line => !/^[ \t\r]*(?:#|$)/.test(line));
  const line = first !== undefined && schemaHeaderPrefix(first) ? headerLine(scan(first)) : undefined;
  return line && readHeader(line);
}
