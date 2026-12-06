import { TacitError } from "./errors.js";
import { JsonNumber, numberPattern, parseJson, type Json } from "./json.js";
import { type Line } from "./lexer.js";
import { splitKey } from "./parser.js";
import { allows, container, emptyType, type Effective } from "./schema.js";

export const compact = (s: Effective) => allows(s, "object") && !allows(s, "string");

export function booleanValue(text: string, schema: Effective): boolean | undefined {
  if (!allows(schema, "boolean")) return;
  if (text === "true") return true;
  if (text === "false") return false;
  if (allows(schema, "string")) return;
  if (text === "yes" || text === "on") return true;
  if (text === "no" || text === "off") return false;
}

export const literal = (text: string, s: Effective) =>
  (text === "null" && allows(s, "null")) ||
  (booleanValue(text, s) !== undefined) ||
  (numberPattern.test(text) && allows(s, "integer"));

export const canWrapList = (item: Effective) => !allows(item, "string") && !container(item);

export const simpleListSchema = (s: Effective) =>
  allows(s, "array") && !allows(s, "object") && !allows(s, "string");

export function inlineScalar(text: string, s: Effective, line: number): Json {
  if (text.includes("\n")) throw new TacitError("value and indented block", line);
  if (text.startsWith('"')) {
    try { return parseJson(text); }
    catch (error) { throw new TacitError(`invalid quoted string: ${(error as Error).message}`, line); }
  }
  if (text === "null" && allows(s, "null")) return null;
  const boolean = booleanValue(text, s);
  if (boolean !== undefined) return boolean;
  if (numberPattern.test(text) && allows(s, "integer")) {
    const number = new JsonNumber(text);
    if (allows(s, "number") || number.integral) return number;
    if (!allows(s, "string")) throw new TacitError(`${text} is not a valid integer`, line, "type");
  }
  if (allows(s, "string")) return text;
  throw new TacitError(`${JSON.stringify(text)} is not a valid ${[...s.types ?? []].join("|")}`, line, "type");
}

export function empty(s: Effective, line: number): Json {
  switch (emptyType(s)) {
    case "object": return new Map();
    case "array": return [];
    case "string": return "";
    default: throw new TacitError("missing value", line);
  }
}

export function readHeader(line: Line): string {
  const token = splitKey(line)[1]!;
  return inlineScalar(token, { types: new Set(["string"]) }, line.number) as string;
}
