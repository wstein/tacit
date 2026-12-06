import { TacitError } from "./errors.js";
import { JsonNumber, stringifyJson, type Json } from "./json.js";
import { bracketedContainer, controlCharacter, edgeWhitespace, invalidPhysicalControl, marker, protectedWhitespace } from "./lexer.js";
import { assignmentPairs } from "./parser.js";
import { allows, container, type Effective } from "./schema.js";
import { literal } from "./typer.js";

export const pad = (indent: number) => " ".repeat(indent);
export const scalar = (value: Json) => !(value instanceof Map || Array.isArray(value));
const renderedControl = new RegExp(invalidPhysicalControl.source, "gu");

export function keyToken(key: string): string {
  return !key || protectedWhitespace.test(key) || controlCharacter.test(key) || key.startsWith('"') || key.startsWith("#") || bracketedContainer(key) ||
    key === "-" || key.includes("=") || (key.length > 1 && key.endsWith(":")) ? JSON.stringify(key) : key;
}

export function escapeDocumentControls(text: string): string {
  return text.replace(renderedControl, char => "\\u" + char.charCodeAt(0).toString(16).padStart(4, "0"));
}

export interface ScalarSpelling {
  compactCells?: boolean;
  /** Optional spellings for false and true, in that order. */
  booleanAliases?: readonly [string, string];
}

export function blockString(text: string): string[] | undefined {
  const lines = text.split("\n");
  if (lines.length < 2 || edgeWhitespace(text) || /^ *#/.test(lines.at(-1)!)) return;
  if (lines.some(line => /[ \t]$|^ *\t/.test(line) || invalidPhysicalControl.test(line))) return;
  return lines;
}

/** Render one scalar token under its effective schema. Layout supplies spelling preferences. */
export function scalarToken(value: Json, s: Effective, cell = false, options: ScalarSpelling = {}): string {
  if (typeof value === "string") {
    const quote = !allows(s, "string") || !value || edgeWhitespace(value) || value.startsWith('"') || value.startsWith("=") ||
      marker(value) || controlCharacter.test(value) ||
      (cell && (value.includes(options.compactCells ? " " : "  ") || /(?:^|[ =])[\[{(]/.test(value))) ||
      (value.startsWith("#") || value.includes(" #")) || literal(value, s) || (bracketedContainer(value) && container(s)) ||
      (allows(s, "object") && assignmentPairs(value, 2));
    return quote ? JSON.stringify(value) : value;
  }
  const kind = value === null ? "null" : value instanceof JsonNumber
    ? value.integral ? "integer" : "number"
    : "boolean";
  if (!scalar(value) || !allows(s, kind)) throw new TacitError(`value ${stringifyJson(value)} does not match schema type`);
  if (typeof value === "boolean" && options.booleanAliases && !allows(s, "string")) {
    return options.booleanAliases[value ? 1 : 0];
  }
  return stringifyJson(value);
}
