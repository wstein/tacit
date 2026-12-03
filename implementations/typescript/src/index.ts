import { Decoder } from "./decoder.js";
import { Encoder, type EncodeOptions } from "./encoder.js";
import { type Json } from "./json.js";
import { Resolver } from "./schema.js";
import { headerLine, readHeader, scan } from "./syntax.js";

export { JsonNumber, parseJson, stringifyJson, type Json, type JsonObject } from "./json.js";
export { TacitError } from "./syntax.js";
export { displayWidth } from "./encoder.js";

export interface SchemaOptions {
  registry?: Json[];
  draft?: string;
}

export function decode(text: string, schema?: Json, options: SchemaOptions = {}): Json {
  return new Decoder(text, new Resolver(schema, options.registry, options.draft)).decode();
}

export function encode(value: Json, schema?: Json, options: SchemaOptions & EncodeOptions = {}): string {
  return new Encoder(new Resolver(schema, options.registry, options.draft), options).encode(value);
}

/** Normalize a Tacit document through its data model, retaining its schema header. */
export function format(text: string, schema?: Json, options: SchemaOptions & EncodeOptions = {}): string {
  const value = decode(text, schema, options);
  return encode(value, schema, { ...options, schemaRef: options.schemaRef ?? schemaReference(text) });
}

export function schemaReference(text: string): string | undefined {
  const line = headerLine(scan(text));
  return line && readHeader(line);
}
